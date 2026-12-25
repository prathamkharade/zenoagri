package money

import (
	"context"
	"encoding/json"
	"math"

	"github.com/gofiber/fiber/v3"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"app/internal/approvals"
	"app/internal/platform/db"
	"app/internal/platform/history"
	"app/internal/platform/httpx"
	"app/internal/platform/listquery"
	"app/internal/platform/perm"
)

// Sales of harvest lots to a buyer (party) or a walk-in. Creating a sale takes each line's
// quantity off its lot at once (no overselling while it waits); a discount over a
// `sale_discount` rule keeps the sale `pending` until approved, and a rejected or cancelled
// sale puts the quantities back. Incoming payments allocated to a sale raise `paid`; a sale
// paid in full becomes `paid`. Receivables = confirmed sales not fully paid, per buyer.

type saleLineIn struct {
	LotID uuid.UUID `json:"lot_id"`
	Qty   float64   `json:"qty"`
	Price float64   `json:"price"`
}

type saleIn struct {
	ID         opt[uuid.UUID] `json:"id"`
	PartyID    opt[uuid.UUID] `json:"party_id"`
	Date       opt[string]    `json:"date"`
	Discount   opt[float64]   `json:"discount"`
	InvoiceNo  opt[string]    `json:"invoice_no"`
	Notes      opt[string]    `json:"notes"`
	DeviceTime opt[string]    `json:"device_time"`
	Lines      []saleLineIn   `json:"lines"`
	// Freight charged on the sale (M10c-B5). The transporter and vehicle live on trips since M13-B4.
	Freight   opt[float64] `json:"freight"`
	FreightBy opt[string]  `json:"freight_by"`
}

const saleSel = `to_jsonb(t) - 'org_id' || jsonb_build_object('party_name', (SELECT name FROM parties WHERE id=t.party_id),
	'approval_id', (SELECT ap.id FROM approvals ap WHERE ap.entity_type='sales' AND ap.entity_id=t.id AND ap.status='pending'),
	'lines', coalesce((SELECT jsonb_agg(to_jsonb(sl) - 'org_id' || jsonb_build_object('lot_code', l.code, 'unit', l.unit,
		'grade_code', (SELECT code FROM lookup_values WHERE id=l.grade), 'crop_name', (SELECT name FROM catalog_items WHERE id=l.crop_id)) ORDER BY sl.id)
		FROM sale_lines sl JOIN lots l ON l.id=sl.lot_id WHERE sl.sale_id=t.id), '[]'),
	'transporter_name', (SELECT name FROM parties WHERE id=t.transporter_id),
	'trips', coalesce((SELECT jsonb_agg(jsonb_build_object('id', tr.id, 'code', tr.code, 'status', tr.status, 'cold_excursion', tr.cold_excursion)
		ORDER BY tr.planned_at) FROM trips tr WHERE tr.org_id=t.org_id AND tr.deleted_at IS NULL AND (tr.legacy_sale_id=t.id OR EXISTS (
		SELECT 1 FROM trip_loads tl JOIN sale_lines x ON x.id=tl.ref_id WHERE tl.trip_id=tr.id AND tl.ref_type='sale_line' AND x.sale_id=t.id))), '[]'),
	'returns', coalesce((SELECT jsonb_agg(to_jsonb(r) - 'org_id' ORDER BY r.created_at) FROM sale_returns r WHERE r.sale_id=t.id), '[]'),
	'open_complaints', (SELECT count(*) FROM sale_complaints k WHERE k.sale_id=t.id AND k.status='open' AND k.deleted_at IS NULL))`
const saleFrom = ` FROM sales t`

var saleSpec = listquery.Spec{
	FuzzyColumn: "concat_ws(' ', (SELECT name FROM parties WHERE id=t.party_id), t.invoice_no, t.notes)",
	Filters: map[string]listquery.Field{"party_id": {Column: "t.party_id", Type: listquery.UUID}, "status": {Column: "t.status", Type: listquery.Text},
		"date": {Column: "t.date", Type: listquery.Time}},
	Sorts:       map[string]listquery.Field{"date": {Column: "t.date", Type: listquery.Time}, "updated_at": {Column: "t.updated_at", Type: listquery.Time}},
	DefaultSort: "-date", IDColumn: "t.id",
}

// salePost hides amounts (and line prices) without see_money.
func salePost(c fiber.Ctx) func(json.RawMessage) (json.RawMessage, error) {
	if perm.FromCtx(c).SeeMoney {
		return nil
	}
	return func(j json.RawMessage) (json.RawMessage, error) {
		var row map[string]any
		if err := json.Unmarshal(j, &row); err != nil {
			return nil, err
		}
		for _, k := range []string{"subtotal", "discount", "total", "paid", "returned", "freight"} {
			delete(row, k)
		}
		if rs, ok := row["returns"].([]any); ok {
			for _, r := range rs {
				if rm, ok := r.(map[string]any); ok {
					delete(rm, "credit")
				}
			}
		}
		if lines, ok := row["lines"].([]any); ok {
			for _, l := range lines {
				if lm, ok := l.(map[string]any); ok {
					delete(lm, "price")
					delete(lm, "amount")
				}
			}
		}
		return json.Marshal(row)
	}
}

func (m *Module) fetchSale(c fiber.Ctx, q db.Querier, id uuid.UUID) (json.RawMessage, error) {
	return fetch(c, q, saleSel, saleFrom, "t.deleted_at IS NULL", id, salePost(c))
}

func (m *Module) listSales(c fiber.Ctx) error {
	cond, args := assignedOnly(c, "t.org_id = $1 AND t.deleted_at IS NULL", nil)
	return m.page(c, saleSpec, saleSel, saleFrom, cond, salePost(c), args...)
}

func (m *Module) getSale(c fiber.Ctx) error {
	id, err := idParam(c, "id")
	if err != nil {
		return err
	}
	j, err := m.fetchSale(c, m.d.DB, id)
	if err != nil {
		return err
	}
	return sendJSON(c, 200, j)
}

func (m *Module) createSale(c fiber.Ctx) error {
	var in saleIn
	if err := c.Bind().Body(&in); err != nil {
		return bad()
	}
	a := perm.FromCtx(c)
	if !a.SeeMoney {
		return httpx.Err(403, "forbidden", "You cannot record money")
	}
	f, v := map[string]string{}, map[string]any{}
	if err := dateField(c, m.d.DB, in.Date, true, "date", f, v); err != nil {
		return err
	}
	if in.PartyID.Set && !in.PartyID.Null {
		if ok, err := inOrg(c, m.d.DB, "parties", in.PartyID.V); err != nil {
			return err
		} else if !ok {
			f["party_id"] = "invalid"
		}
		v["party_id"] = in.PartyID.V
	}
	discount := 0.0
	if in.Discount.Set && !in.Discount.Null {
		if in.Discount.V < 0 || math.IsInf(in.Discount.V, 0) {
			f["discount"] = "invalid"
		}
		discount = math.Round(in.Discount.V*100) / 100
	}
	text(in.InvoiceNo, "invoice_no", 60, f, v)
	text(in.Notes, "notes", 2000, f, v)
	deviceTime(in.DeviceTime, v)
	// transporter_id / vehicle_no moved onto trips (M13-B4): the sale columns are read-only and ignored here
	posNum(in.Freight, "freight", f, v)
	if in.FreightBy.Set && !in.FreightBy.Null {
		if in.FreightBy.V != "farm" && in.FreightBy.V != "buyer" {
			f["freight_by"] = "invalid"
		}
		v["freight_by"] = in.FreightBy.V
	}
	if len(in.Lines) == 0 {
		f["lines"] = "required"
	}
	if len(in.Lines) > 100 {
		f["lines"] = "too_long"
	}
	subtotal := 0.0
	for i, l := range in.Lines {
		if l.Qty <= 0 || l.Price < 0 || math.IsInf(l.Qty, 0) || math.IsInf(l.Price, 0) || l.Price > 1e9 {
			f["lines."+itoa(i)] = "invalid"
		}
		subtotal += math.Round(l.Qty*l.Price*100) / 100
	}
	if discount > subtotal+0.005 {
		f["discount"] = "over_subtotal"
	}
	if len(f) > 0 {
		return validation(f)
	}
	v["subtotal"], v["discount"], v["total"] = subtotal, discount, math.Round((subtotal-discount)*100)/100
	return m.tx(c, 201, func(tx pgx.Tx) (json.RawMessage, error) {
		id, err := insertRow(c, tx, "sales", in.ID, v)
		if err != nil {
			return nil, err
		}
		if err := addSaleLines(c, tx, id, in.Lines, v["date"].(string)); err != nil {
			return nil, err
		}
		if err := askDiscount(c, tx, id, discount); err != nil {
			return nil, err
		}
		return m.fetchSale(c, tx, id)
	})
}

// addSaleLines writes a sale's lines and takes their quantities off the lots (and their stock items).
func addSaleLines(c fiber.Ctx, tx pgx.Tx, id uuid.UUID, lines []saleLineIn, date string) error {
	org, by := httpx.OrgID(c), httpx.UserID(c)
	for i, l := range lines {
		sc, sargs := lotScope(c, 3)
		ok, err := exists(c, tx, `SELECT 1 FROM lots t WHERE t.id=$1 AND t.org_id=$2 AND t.deleted_at IS NULL`+sc, append([]any{l.LotID, org}, sargs...)...)
		if err != nil {
			return err
		}
		if !ok {
			return validation(map[string]string{"lines." + itoa(i) + ".lot_id": "invalid"})
		}
		var lineID uuid.UUID
		if err := tx.QueryRow(c, `INSERT INTO sale_lines(org_id, sale_id, lot_id, qty, price) VALUES ($1,$2,$3,$4,$5) RETURNING id`,
			org, id, l.LotID, l.Qty, l.Price).Scan(&lineID); err != nil {
			return err
		}
		if err := takeFromLot(c, tx, l.LotID, l.Qty, "sale", by); err != nil {
			return validation(map[string]string{"lines." + itoa(i) + ".qty": "over_left"})
		}
		if _, err := tx.Exec(c, `INSERT INTO lot_moves(org_id, lot_id, kind, qty, date, ref_id, created_by) VALUES ($1,$2,'sale',$3,$4,$5,$6)`,
			org, l.LotID, l.Qty, date, lineID, by); err != nil {
			return err
		}
		if err := lotStock(c, tx, org, by, l.LotID, l.Qty, "sale_out", "sales", id, date); err != nil {
			return err
		}
	}
	return nil
}

// askDiscount holds a sale as pending while a discount rule waits for a decision.
func askDiscount(c fiber.Ctx, tx pgx.Tx, id uuid.UUID, discount float64) error {
	if discount <= 0 {
		return nil
	}
	pending, err := approvals.Request(c, tx, perm.FromCtx(c), approvals.Req{Kind: "sale_discount", EntityType: "sales", EntityID: id, Amount: discount, Summary: "Sale discount"})
	if err != nil || !pending {
		return err
	}
	_, err = tx.Exec(c, `UPDATE sales SET status='pending' WHERE id=$1`, id)
	return err
}

type salePatch struct {
	saleIn
	Version int `json:"version"`
}

// updateSale corrects a sale. Date, invoice number and notes can always change; the buyer, lines, prices and discount
// only while nothing is paid, returned or loaded on a trip. New lines go through the same checks as a new sale.
func (m *Module) updateSale(c fiber.Ctx) error {
	id, err := idParam(c, "id")
	if err != nil {
		return err
	}
	var in salePatch
	if err := c.Bind().Body(&in); err != nil {
		return bad()
	}
	if !perm.FromCtx(c).SeeMoney {
		return httpx.Err(403, "forbidden", "You cannot record money")
	}
	if in.Version == 0 {
		return validation(map[string]string{"version": "required"})
	}
	if _, err := m.fetchSale(c, m.d.DB, id); err != nil {
		return err
	}
	f, v := map[string]string{}, map[string]any{}
	if err := dateField(c, m.d.DB, in.Date, false, "date", f, v); err != nil {
		return err
	}
	if in.PartyID.Set {
		if !in.PartyID.Null {
			if ok, err := inOrg(c, m.d.DB, "parties", in.PartyID.V); err != nil {
				return err
			} else if !ok {
				f["party_id"] = "invalid"
			}
		}
		v["party_id"] = in.PartyID.val()
	}
	text(in.InvoiceNo, "invoice_no", 60, f, v)
	text(in.Notes, "notes", 2000, f, v)
	if in.Discount.Set && (in.Discount.Null || in.Discount.V < 0 || math.IsInf(in.Discount.V, 0)) {
		f["discount"] = "invalid"
	}
	if in.Lines != nil && len(in.Lines) == 0 {
		f["lines"] = "required"
	}
	if len(in.Lines) > 100 {
		f["lines"] = "too_long"
	}
	for i, l := range in.Lines {
		if l.Qty <= 0 || l.Price < 0 || math.IsInf(l.Qty, 0) || math.IsInf(l.Price, 0) || l.Price > 1e9 {
			f["lines."+itoa(i)] = "invalid"
		}
	}
	if len(f) > 0 {
		return validation(f)
	}
	org, by := httpx.OrgID(c), httpx.UserID(c)
	return send409(c, m.tx(c, 200, func(tx pgx.Tx) (json.RawMessage, error) {
		var status, date string
		cur, err := lock(c, tx, "sales", id, &status)
		if err != nil {
			return nil, err
		}
		if status == "cancelled" || status == "rejected" {
			return nil, httpx.Err(409, "sale_closed", "A cancelled sale cannot be changed")
		}
		var paid, subtotal, discount float64
		var party *uuid.UUID
		var used bool
		if err := tx.QueryRow(c, `SELECT s.paid::float8, s.subtotal::float8, s.discount::float8, s.party_id, s.date::text,
			EXISTS(SELECT 1 FROM sale_returns r WHERE r.sale_id=s.id)
			OR EXISTS(SELECT 1 FROM trip_loads tl JOIN trips t ON t.id=tl.trip_id JOIN sale_lines sl ON sl.id=tl.ref_id
				WHERE tl.ref_type='sale_line' AND sl.sale_id=s.id AND t.deleted_at IS NULL)
			OR EXISTS(SELECT 1 FROM sale_lines sl JOIN lots l ON l.id=sl.lot_id WHERE sl.sale_id=s.id AND l.product='animals')
			FROM sales s WHERE s.id=$1`, id).Scan(&paid, &subtotal, &discount, &party, &date, &used); err != nil {
			return nil, err
		}
		newParty := in.PartyID.Set && (in.PartyID.Null != (party == nil) || (party != nil && *party != in.PartyID.V))
		money := in.Lines != nil || (in.Discount.Set && math.Abs(in.Discount.V-discount) > 0.004)
		if (newParty || money) && paid > 0 {
			return nil, httpx.Err(409, "sale_paid", "This sale has a payment. Delete the payment first, then change the buyer, amounts or lots.")
		}
		if in.Lines != nil && used {
			return nil, httpx.Err(409, "sale_locked", "This sale has returns, a trip or animals. Its lots and prices cannot be changed; cancel it instead.")
		}
		if d, ok := v["date"].(string); ok {
			date = d
		}
		if in.Lines != nil {
			subtotal = 0
			for _, l := range in.Lines {
				subtotal += math.Round(l.Qty*l.Price*100) / 100
			}
		}
		if in.Discount.Set {
			discount = math.Round(in.Discount.V*100) / 100
		}
		if money {
			if discount > subtotal+0.005 {
				return nil, validation(map[string]string{"discount": "over_subtotal"})
			}
			v["subtotal"], v["discount"], v["total"] = subtotal, discount, math.Round((subtotal-discount)*100)/100
			v["status"] = "confirmed"
		}
		fetchFn := func(q db.Querier, id uuid.UUID) (json.RawMessage, error) { return m.fetchSale(c, q, id) }
		if err := updateRow(c, tx, "sales", id, in.Version, cur, v, fetchFn); err != nil {
			return nil, err
		}
		if in.Lines != nil {
			if err := returnLots(c, tx, org, id, by); err != nil {
				return nil, err
			}
			if _, err := tx.Exec(c, `DELETE FROM sale_lines WHERE sale_id=$1 AND org_id=$2`, id, org); err != nil {
				return nil, err
			}
			if err := addSaleLines(c, tx, id, in.Lines, date); err != nil {
				return nil, err
			}
		}
		if money {
			if err := approvals.Cancel(c, tx, "sales", id); err != nil {
				return nil, err
			}
			if err := askDiscount(c, tx, id, discount); err != nil {
				return nil, err
			}
		}
		return m.fetchSale(c, tx, id)
	}))
}

// deleteSale takes a sale off the lists: a cancelled or rejected one as it is, an unpaid one after its quantities
// went back to the lots.
func (m *Module) deleteSale(c fiber.Ctx) error {
	id, err := idParam(c, "id")
	if err != nil {
		return err
	}
	if _, err := m.fetchSale(c, m.d.DB, id); err != nil {
		return err
	}
	return m.softDelete(c, "sales", func(tx pgx.Tx, id uuid.UUID) error {
		var status string
		var used bool
		if err := tx.QueryRow(c, `SELECT status, paid > 0 OR EXISTS(SELECT 1 FROM sale_returns WHERE sale_id=$1) FROM sales WHERE id=$1`, id).Scan(&status, &used); err != nil {
			return err
		}
		if status == "cancelled" || status == "rejected" {
			return nil
		}
		if used || (status != "pending" && status != "confirmed") {
			return httpx.Err(409, "sale_paid", "This sale has a payment or a return. Delete those first.")
		}
		if _, err := tx.Exec(c, `UPDATE sales SET status='cancelled' WHERE id=$1`, id); err != nil {
			return err
		}
		return returnSale(c, tx, httpx.OrgID(c), id, httpx.UserID(c))
	})
}

// returnSale puts a sale's quantities back on its lots (cancel / reject).
func returnSale(ctx context.Context, tx pgx.Tx, org, id, by uuid.UUID) error {
	if err := returnLots(ctx, tx, org, id, by); err != nil {
		return err
	}
	for _, fn := range saleReturned {
		if err := fn(ctx, tx, org, id, by); err != nil {
			return err
		}
	}
	return nil
}

func returnLots(ctx context.Context, tx pgx.Tx, org, id, by uuid.UUID) error {
	rows, err := tx.Query(ctx, `SELECT sl.id, sl.lot_id, sl.qty::float8 FROM sale_lines sl WHERE sl.sale_id=$1 AND sl.org_id=$2`, id, org)
	if err != nil {
		return err
	}
	type line struct {
		ID, Lot uuid.UUID
		Qty     float64
	}
	lines, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (line, error) {
		var x line
		return x, r.Scan(&x.ID, &x.Lot, &x.Qty)
	})
	if err != nil {
		return err
	}
	for _, l := range lines {
		if err := takeFromLot(ctx, tx, l.Lot, -l.Qty, "sale", by); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `INSERT INTO lot_moves(org_id, lot_id, kind, qty, date, ref_id, created_by)
			VALUES ($1,$2,'sale_return',$3,org_today($1),$4,$5)`, org, l.Lot, l.Qty, l.ID, by); err != nil {
			return err
		}
		if err := lotStock(ctx, tx, org, by, l.Lot, l.Qty, "return", "sales", id, ""); err != nil {
			return err
		}
	}
	return nil
}

// decideSale: approved → confirmed; rejected → quantities go back to the lots.
func decideSale(ctx context.Context, tx pgx.Tx, org, id, by uuid.UUID, approved bool) error {
	st := "rejected"
	if approved {
		st = "confirmed"
	}
	tag, err := tx.Exec(ctx, `UPDATE sales SET status=$3, version=version+1, updated_by=$4 WHERE id=$1 AND org_id=$2 AND status='pending'`, id, org, st, by)
	if err != nil || tag.RowsAffected() == 0 || approved {
		return err
	}
	return returnSale(ctx, tx, org, id, by)
}

// cancelSale: a pending or confirmed sale with nothing paid yet.
func (m *Module) cancelSale(c fiber.Ctx) error {
	id, err := idParam(c, "id")
	if err != nil {
		return err
	}
	org, by := httpx.OrgID(c), httpx.UserID(c)
	return m.tx(c, 200, func(tx pgx.Tx) (json.RawMessage, error) {
		var status string
		var paid float64
		if _, err := lock(c, tx, "sales", id, &status); err != nil {
			return nil, err
		}
		if err := tx.QueryRow(c, `SELECT paid::float8 FROM sales WHERE id=$1`, id).Scan(&paid); err != nil {
			return nil, err
		}
		if (status != "pending" && status != "confirmed") || paid > 0 {
			return nil, httpx.Err(409, "not_cancellable", "Only an unpaid sale can be cancelled; delete its payments first")
		}
		if _, err := tx.Exec(c, `UPDATE sales SET status='cancelled', version=version+1, updated_by=$2 WHERE id=$1`, id, by); err != nil {
			return nil, err
		}
		if err := approvals.Cancel(c, tx, "sales", id); err != nil {
			return nil, err
		}
		if err := returnSale(c, tx, org, id, by); err != nil {
			return nil, err
		}
		if err := history.Record(c, tx, history.Entry{OrgID: org, Entity: "sales", EntityID: id, Op: "update", By: by, Diff: map[string]any{"status": "cancelled"}}); err != nil {
			return nil, err
		}
		return m.fetchSale(c, tx, id)
	})
}

// receivables: what each buyer owes (confirmed sales not fully paid).
func (m *Module) receivables(c fiber.Ctx) error {
	if !perm.FromCtx(c).SeeMoney {
		return httpx.Err(403, "forbidden", "You cannot see amounts")
	}
	rows, err := m.d.DB.Query(c, `SELECT s.party_id, coalesce(pa.name, ''), sum(s.total-s.paid)::float8, count(*)::int, min(s.date)::text
		FROM sales s LEFT JOIN parties pa ON pa.id=s.party_id
		WHERE s.org_id=$1 AND s.deleted_at IS NULL AND s.status='confirmed' AND s.paid < s.total
		GROUP BY s.party_id, pa.name ORDER BY 3 DESC LIMIT 500`, httpx.OrgID(c))
	if err != nil {
		return err
	}
	type row struct {
		PartyID   *uuid.UUID `json:"party_id"`
		PartyName string     `json:"party_name"`
		Owed      float64    `json:"owed"`
		Sales     int        `json:"sales"`
		Oldest    string     `json:"oldest_date"`
	}
	items, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (row, error) {
		var x row
		return x, r.Scan(&x.PartyID, &x.PartyName, &x.Owed, &x.Sales, &x.Oldest)
	})
	if err != nil {
		return err
	}
	if items == nil {
		items = []row{}
	}
	return c.JSON(fiber.Map{"items": items})
}
