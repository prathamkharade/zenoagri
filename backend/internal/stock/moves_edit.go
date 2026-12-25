package stock

import (
	"errors"
	"math"
	"time"

	"github.com/gofiber/fiber/v3"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"app/internal/platform/db"
	"app/internal/platform/history"
	"app/internal/platform/httpx"
	"app/internal/platform/perm"
)

// Correcting the stock ledger: an entry a person typed (no ref_entity) can be edited or deleted. Entries made by
// a purchase, task, harvest, sale… belong to that record and change only there. The item's history keeps what the
// entry was, and the books follow (the ledger trigger on edit, an explicit reversal on delete). Entries booked
// later keep the FIFO cost they were booked at.

type moveRow struct {
	ID, ItemID uuid.UUID
	Kind       string
	Qty        float64
	UnitCost   *float64
	StoreID    *uuid.UUID
	RefEntity  *string
	Date       string
	Notes      string
	TransferID *uuid.UUID
	Version    int
}

// lockMove reads one entry of the org for changing it, with its item row locked first (as Post does).
func (m *Module) lockMove(c fiber.Ctx, tx pgx.Tx) (moveRow, error) {
	var r moveRow
	id, err := idParam(c, "id")
	if err != nil {
		return r, err
	}
	org := httpx.OrgID(c)
	err = tx.QueryRow(c, `SELECT i.id FROM items i WHERE i.id=(SELECT item_id FROM stock_moves WHERE id=$1 AND org_id=$2)
		AND i.org_id=$2 AND i.deleted_at IS NULL FOR UPDATE`, id, org).Scan(&r.ItemID)
	if err == nil {
		err = tx.QueryRow(c, `SELECT id, kind, qty::float8, unit_cost::float8, store_id, ref_entity, to_char(date,'YYYY-MM-DD'), notes, transfer_id, version
			FROM stock_moves WHERE id=$1 AND org_id=$2 FOR UPDATE`, id, org).
			Scan(&r.ID, &r.Kind, &r.Qty, &r.UnitCost, &r.StoreID, &r.RefEntity, &r.Date, &r.Notes, &r.TransferID, &r.Version)
	}
	if errors.Is(err, pgx.ErrNoRows) {
		return r, httpx.ErrNotFound
	}
	if err != nil {
		return r, err
	}
	if r.RefEntity != nil {
		return r, httpx.Err(409, "entry_linked", "This entry was made by another record (a purchase, task, harvest or sale). Change it there.")
	}
	return r, nil
}

type movePatch struct {
	Version  int            `json:"version"`
	Kind     *string        `json:"kind"`
	Qty      *float64       `json:"qty"`
	Unit     string         `json:"unit"` // unit of qty; empty = the item's unit
	UnitCost opt[float64]   `json:"unit_cost"`
	StoreID  opt[uuid.UUID] `json:"store_id"`
	ToStore  *uuid.UUID     `json:"to_store_id"`
	BatchNo  *string        `json:"batch_no"`
	ExpiryOn opt[string]    `json:"expiry_on"`
	Date     *string        `json:"date"`
	Notes    *string        `json:"notes"`
}

func ptr[T any](v T) *T { return &v }

// updateMove: PATCH /v1/stock-moves/:id. Both legs of a transfer change together; a transfer stays a transfer.
// Answers with the item and its new balance.
func (m *Module) updateMove(c fiber.Ctx) error {
	var in movePatch
	if err := c.Bind().Body(&in); err != nil {
		return bad()
	}
	if in.Version == 0 {
		return validation(map[string]string{"version": "required"})
	}
	org, by, seeMoney := httpx.OrgID(c), httpx.UserID(c), perm.FromCtx(c).SeeMoney
	tx, err := m.d.DB.Begin(c)
	if err != nil {
		return err
	}
	defer tx.Rollback(c)
	cur, err := m.lockMove(c, tx)
	if err != nil {
		return err
	}
	if cur.Version != in.Version {
		j, err := m.fetchItem(c, tx, cur.ItemID)
		if err != nil {
			return err
		}
		return c.Status(409).JSON(fiber.Map{"error": httpx.ErrConflict, "current": j})
	}

	f := map[string]string{}
	kind := cur.Kind
	if in.Kind != nil {
		kind = *in.Kind
	}
	transfer := cur.TransferID != nil
	if !manualKinds[kind] || (kind == "transfer") != transfer {
		f["kind"] = "invalid"
	}
	for k, d := range map[string]*string{"date": in.Date, "expiry_on": ptr(in.ExpiryOn.V)} {
		if k == "date" && d == nil || k == "expiry_on" && (!in.ExpiryOn.Set || in.ExpiryOn.Null) {
			continue
		}
		if _, err := time.Parse("2006-01-02", *d); err != nil {
			f[k] = "invalid"
		}
	}
	if in.UnitCost.Set && !in.UnitCost.Null && (in.UnitCost.V < 0 || in.UnitCost.V > 1e12) {
		f["unit_cost"] = "invalid"
	}
	if in.BatchNo != nil && len(*in.BatchNo) > 60 {
		f["batch_no"] = "too_long"
	}
	if in.Notes != nil && len(*in.Notes) > 2000 {
		f["notes"] = "too_long"
	}
	for k, st := range map[string]opt[uuid.UUID]{"store_id": in.StoreID, "to_store_id": {Set: in.ToStore != nil, V: deref(in.ToStore)}} {
		if !st.Set || st.Null {
			continue
		}
		// a store deleted since may stay on the entry
		if ok, err := exists(c, tx, `SELECT 1 FROM features WHERE id=$1 AND org_id=$2 AND (deleted_at IS NULL OR id=$3)`, st.V, org, cur.StoreID); err != nil {
			return err
		} else if !ok {
			f[k] = "invalid"
		}
	}

	// the new signed quantity: what was typed, in the item's unit, with the sign of the kind
	qty, typed := cur.Qty, in.Qty != nil
	if typed {
		q := *in.Qty
		if q == 0 || math.Abs(q) > 1e12 || (kind != "adjust" && q < 0) {
			f["qty"] = "invalid"
		} else if in.Unit != "" {
			q, err = Convert(c, tx, org, cur.ItemID, q, in.Unit)
			if errors.Is(err, ErrUnitMismatch) {
				f["unit"] = "unit_mismatch"
			} else if err != nil {
				return err
			} else if q == 0 {
				f["qty"] = "invalid"
			}
		}
		qty = q
	}
	switch {
	case transfer:
		qty = math.Abs(qty)
	case sign[kind] != 0:
		qty = sign[kind] * math.Abs(qty)
	}
	if len(f) > 0 {
		return validation(f)
	}

	from, to := cur.StoreID, cur.StoreID
	if transfer {
		if err := tx.QueryRow(c, `SELECT (SELECT store_id FROM stock_moves WHERE transfer_id=$1 AND qty < 0), (SELECT store_id FROM stock_moves WHERE transfer_id=$1 AND qty > 0)`,
			*cur.TransferID).Scan(&from, &to); err != nil {
			return err
		}
	}
	if in.StoreID.Set {
		from = nil
		if !in.StoreID.Null {
			from = &in.StoreID.V
		}
	}
	if transfer {
		if in.ToStore != nil {
			to = in.ToStore
		}
		if from != nil && to != nil && *from == *to {
			return validation(map[string]string{"to_store_id": "same_store"})
		}
		var have float64 // what the source store holds without this transfer
		if err := tx.QueryRow(c, `SELECT coalesce(sum(qty),0)::float8 FROM stock_moves WHERE org_id=$1 AND item_id=$2 AND store_id IS NOT DISTINCT FROM $3
			AND transfer_id IS DISTINCT FROM $4`, org, cur.ItemID, from, cur.TransferID).Scan(&have); err != nil {
			return err
		}
		if qty > have+1e-9 {
			return validation(map[string]string{"qty": "over_balance"})
		}
	}

	// cost: stock in keeps the price paid unless a new one is given; stock out takes the FIFO cost of its new quantity
	cost := cur.UnitCost
	switch {
	case in.UnitCost.Set && seeMoney && !transfer:
		cost = nil
		if !in.UnitCost.Null {
			cost = &in.UnitCost.V
		}
	case (qty > 0) != (cur.Qty > 0) && !transfer:
		cost = nil
	}
	if out := transfer || qty < 0; out && (cost == nil || math.Abs(math.Abs(qty)-math.Abs(cur.Qty)) > 1e-9) && !(in.UnitCost.Set && !in.UnitCost.Null && seeMoney) {
		if cost, err = fifoCost(c, tx, org, cur.ItemID, math.Abs(qty), &cur.ID); err != nil {
			return err
		}
	}

	var entered *float64
	var enteredUnit any
	if typed && in.Unit != "" {
		entered, enteredUnit = in.Qty, in.Unit
	}
	where, key := "id=$1", cur.ID
	if transfer {
		where, key = "transfer_id=$1", *cur.TransferID
	}
	if _, err := tx.Exec(c, `UPDATE stock_moves SET kind=$3,
			qty = CASE WHEN transfer_id IS NULL THEN $4::numeric WHEN qty < 0 THEN -$4::numeric ELSE $4::numeric END,
			store_id = CASE WHEN transfer_id IS NOT NULL AND qty > 0 THEN $6::uuid ELSE $5::uuid END,
			unit_cost=$7, date=coalesce($8::date, date), notes=coalesce($9, notes), batch_no=coalesce($10, batch_no),
			expiry_on = CASE WHEN $11 THEN $12::date ELSE expiry_on END,
			entered_qty = CASE WHEN $13 THEN $14::numeric ELSE entered_qty END, entered_unit = CASE WHEN $13 THEN $15::text ELSE entered_unit END,
			version=version+1, updated_at=now(), updated_by=$16
		WHERE org_id=$2 AND `+where,
		key, org, kind, qty, from, to, cost, in.Date, in.Notes, in.BatchNo, in.ExpiryOn.Set, nilIfEmpty(in.ExpiryOn.V), typed, entered, enteredUnit, by); err != nil {
		return err
	}
	diff := map[string]any{"stock_move": kind, "edited": cur.ID, "qty": qty, "was": map[string]any{"kind": cur.Kind, "qty": cur.Qty, "date": cur.Date}}
	if in.Date != nil {
		diff["date"] = *in.Date
	}
	return m.finishMove(c, tx, cur.ItemID, diff)
}

func deref[T any](p *T) (v T) {
	if p != nil {
		v = *p
	}
	return v
}

// deleteMove: DELETE /v1/stock-moves/:id. A transfer goes with both legs. Answers with the item and its new balance.
func (m *Module) deleteMove(c fiber.Ctx) error {
	org := httpx.OrgID(c)
	tx, err := m.d.DB.Begin(c)
	if err != nil {
		return err
	}
	defer tx.Rollback(c)
	cur, err := m.lockMove(c, tx)
	if err != nil {
		return err
	}
	used, err := exists(c, tx, `SELECT 1 FROM trip_loads WHERE org_id=$1 AND ref_type='stock_move' AND ref_id IN
		(SELECT id FROM stock_moves WHERE id=$2 OR transfer_id=$3)`, org, cur.ID, cur.TransferID)
	if err != nil {
		return err
	}
	if used {
		return httpx.Err(409, "entry_on_trip", "This entry is loaded on a trip. Take it off the trip first.")
	}
	// No lines = the entry's journal posting is reversed.
	if _, err := tx.Exec(c, `SELECT ledger_post(org_id, 'stock_moves', id, 'posted', date, 'Stock entry deleted', '[]')
		FROM stock_moves WHERE org_id=$1 AND (id=$2 OR transfer_id=$3)`, org, cur.ID, cur.TransferID); err != nil {
		return err
	}
	if _, err := tx.Exec(c, `DELETE FROM stock_moves WHERE org_id=$1 AND (id=$2 OR transfer_id=$3)`, org, cur.ID, cur.TransferID); err != nil {
		return err
	}
	return m.finishMove(c, tx, cur.ItemID, map[string]any{"stock_move": cur.Kind, "deleted": cur.ID, "qty": cur.Qty, "date": cur.Date})
}

// finishMove records the change on the item, commits and answers with the item.
func (m *Module) finishMove(c fiber.Ctx, tx pgx.Tx, item uuid.UUID, diff map[string]any) error {
	if err := history.Record(c, tx, history.Entry{OrgID: httpx.OrgID(c), Entity: "items", EntityID: item, Op: "update", By: httpx.UserID(c), Diff: diff}); err != nil {
		return err
	}
	j, err := m.fetchItem(c, tx, item)
	if err != nil {
		return err
	}
	if err := tx.Commit(c); err != nil {
		return err
	}
	return sendJSON(c, 200, j)
}

// changeUnit corrects an item's unit: the numbers people typed stay and now mean the new unit (50 kg → 50 l);
// what they typed in another unit is converted again (1 quintal on a g item = 100000 g). Once other records count
// in the old unit (purchases, tasks, harvest…) it is refused: they would silently change their meaning.
func changeUnit(c fiber.Ctx, tx db.Querier, org, item uuid.UUID, to string) error {
	var old string
	if err := tx.QueryRow(c, `SELECT unit FROM items WHERE id=$1 AND org_id=$2`, item, org).Scan(&old); err != nil {
		return err
	}
	if old == to {
		return nil
	}
	used, err := exists(c, tx, `SELECT 1 FROM stock_moves WHERE item_id=$1 AND ref_entity IS NOT NULL
		UNION ALL SELECT 1 FROM purchase_lines WHERE item_id=$1 UNION ALL SELECT 1 FROM activity_inputs WHERE item_id=$1
		UNION ALL SELECT 1 FROM purchase_request_lines WHERE item_id=$1 UNION ALL SELECT 1 FROM rfq_lines WHERE item_id=$1
		UNION ALL SELECT 1 FROM animal_events WHERE item_id=$1 UNION ALL SELECT 1 FROM nursery_logs WHERE item_id=$1
		UNION ALL SELECT 1 FROM lots WHERE item_id=$1 UNION ALL SELECT 1 FROM crop_batches WHERE fodder_item_id=$1
		UNION ALL SELECT 1 FROM schedules WHERE org_id=$2 AND ration @> jsonb_build_array(jsonb_build_object('item_id', $3::text))`, item, org, item.String())
	if err != nil {
		return err
	}
	if used {
		return httpx.Err(422, "unit_in_use", "Purchases, tasks or other records already use this item in its unit. Add a new item with the right unit instead.")
	}
	if _, err := tx.Exec(c, `UPDATE stock_moves m SET qty = sign(m.qty) * x.q, unit_cost = m.unit_cost * abs(m.qty) / x.q,
			entered_qty = CASE WHEN m.entered_unit <> $3 THEN m.entered_qty END, entered_unit = nullif(m.entered_unit, $3), version = m.version + 1
		FROM (SELECT s.id, round(abs(s.entered_qty) * u.to_base / n.to_base, 6) AS q FROM stock_moves s
			JOIN units u ON u.code = s.entered_unit JOIN units n ON n.code = $3 AND n.kind = u.kind
			WHERE s.item_id=$1 AND s.org_id=$2 AND s.entered_unit NOT IN ('pack', $4)) x
		WHERE x.id = m.id AND x.q > 0`, item, org, to, old); err != nil {
		return err
	}
	_, err = tx.Exec(c, `UPDATE stock_moves m SET entered_qty = NULL, entered_unit = NULL WHERE item_id=$1 AND org_id=$2 AND entered_unit <> 'pack'
		AND NOT EXISTS (SELECT 1 FROM units u JOIN units n ON n.code=$3 AND n.kind=u.kind WHERE u.code=m.entered_unit AND u.code<>$4)`, item, org, to, old)
	return err
}

// writeOff brings an item's stock to zero in every store, before the item is deleted.
func writeOff(c fiber.Ctx, tx pgx.Tx, org, by, item uuid.UUID) error {
	if _, err := tx.Exec(c, `SELECT 1 FROM items WHERE id=$1 AND org_id=$2 AND deleted_at IS NULL FOR UPDATE`, item, org); err != nil {
		return err
	}
	rows, err := tx.Query(c, `SELECT store_id, balance::float8 AS balance FROM item_store_stock WHERE item_id=$1 AND org_id=$2 AND balance <> 0`, item, org)
	if err != nil {
		return err
	}
	type left struct {
		StoreID *uuid.UUID
		Balance float64
	}
	list, err := pgx.CollectRows(rows, pgx.RowToStructByPos[left])
	if err != nil {
		return err
	}
	for _, s := range list {
		if _, err := Post(c, tx, org, by, Move{ItemID: item, Kind: "adjust", Qty: -s.Balance, StoreID: s.StoreID}); err != nil {
			return err
		}
	}
	return nil
}
