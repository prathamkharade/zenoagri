package stock

import (
	"context"
	"errors"

	"github.com/gofiber/fiber/v3"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"app/internal/platform/history"
	"app/internal/platform/httpx"
	"app/internal/platform/perm"
)

// Correcting goods received (M16). A receipt's lines know the stock entries they made (stock_move_id), so an edit
// changes those entries in place (they keep their place in the FIFO queue) and a delete takes them out. The order's
// open quantities, its status and value, the books and the automatic supplier review follow in the same transaction.
// It is refused when the store would drop below zero: the goods were already used, sold or moved. Entries booked
// later keep the FIFO cost they were booked at.

var errGoodsUsed = httpx.Err(409, "goods_used", "Some of these goods were already used, sold or moved. Undo that first.")

type receiptRow struct {
	ID    uuid.UUID
	No    string
	Date  string
	Lines map[uuid.UUID]receiptLineRow // by purchase line
}

type receiptLineRow struct {
	ID, PurchaseLine uuid.UUID
	Received         float64
	Rejected         float64
	Move             *uuid.UUID
}

func loadReceipt(c fiber.Ctx, tx pgx.Tx, purchase uuid.UUID) (receiptRow, error) {
	var r receiptRow
	rid, err := idParam(c, "rid")
	if err != nil {
		return r, err
	}
	err = tx.QueryRow(c, `SELECT id, no, date::text FROM purchase_receipts WHERE id=$1 AND purchase_id=$2 AND org_id=$3 FOR UPDATE`, rid, purchase, httpx.OrgID(c)).
		Scan(&r.ID, &r.No, &r.Date)
	if errors.Is(err, pgx.ErrNoRows) {
		return r, httpx.ErrNotFound
	}
	if err != nil {
		return r, err
	}
	rows, err := tx.Query(c, `SELECT id, purchase_line_id, qty_received::float8, qty_rejected::float8, stock_move_id FROM purchase_receipt_lines WHERE receipt_id=$1`, rid)
	if err != nil {
		return r, err
	}
	list, err := pgx.CollectRows(rows, pgx.RowToStructByPos[receiptLineRow])
	if err != nil {
		return r, err
	}
	r.Lines = map[uuid.UUID]receiptLineRow{}
	for _, l := range list {
		if l.Received-l.Rejected > 0 && l.Move == nil {
			return r, httpx.Err(409, "receipt_too_old", "The stock entry of this receipt is not known. Correct the stock in Store instead.")
		}
		r.Lines[l.PurchaseLine] = l
	}
	return r, nil
}

// receiveRight: goods received are corrected by who may change purchases or the store (purchases.<code> or stock.<code>).
func receiveRight(c fiber.Ctx, code string) error {
	if a := perm.FromCtx(c); !a.Can("purchases."+code) && !a.Can("stock."+code) {
		return perm.ErrDenied
	}
	return nil
}

// dropPurchaseMove takes one purchase_in entry out of the store.
func dropPurchaseMove(ctx context.Context, tx pgx.Tx, org, move uuid.UUID) error {
	loaded, err := exists(ctx, tx, `SELECT 1 FROM trip_loads WHERE org_id=$1 AND ref_type='stock_move' AND ref_id=$2`, org, move)
	if err != nil {
		return err
	}
	if loaded {
		return httpx.Err(409, "entry_on_trip", "This entry is loaded on a trip. Take it off the trip first.")
	}
	_, err = tx.Exec(ctx, `DELETE FROM stock_moves WHERE id=$1 AND org_id=$2`, move, org)
	return err
}

// itemsHold refuses the change when an item that lost quantity ends below zero.
func itemsHold(ctx context.Context, tx pgx.Tx, org uuid.UUID, items []uuid.UUID) error {
	short, err := exists(ctx, tx, `SELECT 1 FROM item_stock WHERE org_id=$1 AND item_id = ANY($2) AND balance < -0.000001`, org, items)
	if err == nil && short {
		return errGoodsUsed
	}
	return err
}

// lockItems locks the items of an order in a fixed order, as Post does one by one.
func lockItems(ctx context.Context, tx pgx.Tx, org uuid.UUID, lines []poLine) error {
	_, err := tx.Exec(ctx, `SELECT 1 FROM items WHERE org_id=$1 AND id = ANY($2) ORDER BY id FOR UPDATE`, org, itemIDs(lines))
	return err
}

func itemIDs(lines []poLine) []uuid.UUID {
	ids := make([]uuid.UUID, len(lines))
	for i, l := range lines {
		ids[i] = l.ItemID
	}
	return ids
}

// settleReceipts gives the order the status and value its receipts now add up to. closed = it was closed short before
// the change and stays closed while anything is received.
func settleReceipts(ctx context.Context, tx pgx.Tx, id, by uuid.UUID, closed bool) (bool, error) {
	lines, err := poLines(ctx, tx, id)
	if err != nil {
		return false, err
	}
	full, any := true, false
	ordered := 0.0
	for _, l := range lines {
		full = full && l.Accepted >= l.Qty-1e-9
		any = any || l.Accepted > 1e-9
		if c := l.unitCost(); c != nil {
			ordered += l.Qty * *c
		}
	}
	if full || (closed && any) {
		return true, completeReceipts(ctx, tx, id, by, lines, true)
	}
	_, err = tx.Exec(ctx, `UPDATE purchases SET status = CASE WHEN ordered_on IS NULL AND NOT EXISTS (SELECT 1 FROM purchase_receipts WHERE purchase_id=$1)
			THEN 'approved' ELSE 'ordered' END, total=$2, received_at=NULL, received_on=NULL, version=version+1, updated_by=$3 WHERE id=$1`,
		id, round2(ordered), by)
	return false, err
}

func shortClosed(status string, lines []poLine) bool {
	if status != "received" && status != "paid" {
		return false
	}
	for _, l := range lines {
		if l.Accepted < l.Qty-1e-9 {
			return true
		}
	}
	return false
}

func receivedStatus(status string) error {
	switch status {
	case "approved", "ordered", "received", "paid":
		return nil
	}
	return httpx.Err(409, "not_received", "Nothing was received on this purchase")
}

// updateReceipt: PATCH /v1/purchases/:id/receipts/:rid {date?, notes?, document_id?, lines?}. Lines, when sent, replace
// the receipt's lines.
func (m *Module) updateReceipt(c fiber.Ctx) error {
	if err := receiveRight(c, "edit"); err != nil {
		return err
	}
	var in struct {
		Date       *string          `json:"date"`
		Notes      *string          `json:"notes"`
		DocumentID opt[uuid.UUID]   `json:"document_id"`
		Lines      *[]receiptLineIn `json:"lines"`
	}
	if err := c.Bind().Body(&in); err != nil {
		return bad()
	}
	f := map[string]string{}
	if in.Date != nil && !validDate(*in.Date) {
		f["date"] = "invalid"
	}
	if in.Notes != nil && len([]rune(*in.Notes)) > 2000 {
		f["notes"] = "too_long"
	}
	if in.Lines != nil && (len(*in.Lines) == 0 || len(*in.Lines) > 200) {
		f["lines"] = "required"
	}
	org, by := httpx.OrgID(c), httpx.UserID(c)
	if in.DocumentID.Set && !in.DocumentID.Null {
		if ok, err := exists(c, m.d.DB, `SELECT 1 FROM documents WHERE id=$1 AND org_id=$2 AND deleted_at IS NULL`, in.DocumentID.V, org); err != nil {
			return err
		} else if !ok {
			f["document_id"] = "invalid"
		}
	}
	if len(f) > 0 {
		return validation(f)
	}
	return m.transition(c, "receipt_edit", func(tx pgx.Tx, id uuid.UUID, status string) (map[string]any, error) {
		if err := receivedStatus(status); err != nil {
			return nil, err
		}
		old, err := loadReceipt(c, tx, id)
		if err != nil {
			return nil, err
		}
		lines, err := poLines(c, tx, id)
		if err != nil {
			return nil, err
		}
		closed := shortClosed(status, lines)
		if err := lockItems(c, tx, org, lines); err != nil {
			return nil, err
		}
		lowered := []uuid.UUID{}
		date := old.Date
		if in.Date != nil {
			date = *in.Date
		}
		want := []receiptLineIn{}
		if in.Lines != nil {
			want = *in.Lines
		}
		byID := map[uuid.UUID]*poLine{}
		for i := range lines { // what the other receipts accepted
			if o, ok := old.Lines[lines[i].ID]; ok {
				lines[i].Accepted -= o.Received - o.Rejected
				if in.Lines == nil {
					want = append(want, receiptLineIn{PurchaseLineID: o.PurchaseLine, QtyReceived: o.Received, QtyRejected: o.Rejected})
				}
			}
			byID[lines[i].ID] = &lines[i]
		}
		if err := checkReceiptLines(want, byID); err != nil {
			return nil, err
		}
		if _, err := tx.Exec(c, `UPDATE purchase_receipts SET date=$2::date, notes=coalesce($3, notes),
			document_id=CASE WHEN $4 THEN $5::uuid ELSE document_id END WHERE id=$1`, old.ID, date, in.Notes, in.DocumentID.Set, in.DocumentID.val()); err != nil {
			return nil, err
		}
		was := []map[string]any{}
		keep := map[uuid.UUID]bool{}
		for _, l := range want {
			keep[l.PurchaseLineID] = true
			if o, ok := old.Lines[l.PurchaseLineID]; ok && l.QtyReceived-l.QtyRejected < o.Received-o.Rejected {
				lowered = append(lowered, byID[l.PurchaseLineID].ItemID)
			}
		}
		for _, o := range old.Lines {
			was = append(was, map[string]any{"purchase_line_id": o.PurchaseLine, "received": o.Received, "rejected": o.Rejected})
			if keep[o.PurchaseLine] {
				continue
			}
			lowered = append(lowered, byID[o.PurchaseLine].ItemID)
			if o.Move != nil {
				if err := dropPurchaseMove(c, tx, org, *o.Move); err != nil {
					return nil, err
				}
			}
			if _, err := tx.Exec(c, `DELETE FROM purchase_receipt_lines WHERE id=$1`, o.ID); err != nil {
				return nil, err
			}
		}
		recv, rej := 0.0, 0.0
		for _, l := range want {
			recv, rej = recv+l.QtyReceived, rej+l.QtyRejected
			acc := l.QtyReceived - l.QtyRejected
			o, had := old.Lines[l.PurchaseLineID]
			lid := o.ID
			if had {
				var reason *string // not sent = unchanged
				if in.Lines != nil {
					reason = &l.Reason
				}
				if _, err := tx.Exec(c, `UPDATE purchase_receipt_lines SET qty_received=$2, qty_rejected=$3, reason=coalesce($4, reason) WHERE id=$1`,
					o.ID, l.QtyReceived, l.QtyRejected, reason); err != nil {
					return nil, err
				}
			} else if err := tx.QueryRow(c, `INSERT INTO purchase_receipt_lines(org_id, receipt_id, purchase_line_id, qty_received, qty_rejected, reason)
				VALUES ($1,$2,$3,$4,$5,$6) RETURNING id`, org, old.ID, l.PurchaseLineID, l.QtyReceived, l.QtyRejected, l.Reason).Scan(&lid); err != nil {
				return nil, err
			}
			switch {
			case o.Move != nil && acc > 0:
				_, err = tx.Exec(c, `UPDATE stock_moves SET qty=$3, date=$4::date, version=version+1, updated_at=now(), updated_by=$5 WHERE id=$1 AND org_id=$2`,
					*o.Move, org, acc, date, by)
			case o.Move != nil:
				err = dropPurchaseMove(c, tx, org, *o.Move)
			case acc > 0:
				err = postReceiptLine(c, tx, org, by, id, lid, *byID[l.PurchaseLineID], acc, date)
			}
			if err != nil {
				return nil, err
			}
		}
		if err := itemsHold(c, tx, org, lowered); err != nil {
			return nil, err
		}
		done, err := settleReceipts(c, tx, id, by, closed)
		if err != nil {
			return nil, err
		}
		if err := m.redoReview(c, tx, org, by, id, old.ID, date, recv, rej); err != nil {
			return nil, err
		}
		return map[string]any{"receipt": old.No, "date": date, "was": map[string]any{"date": old.Date, "lines": was}, "complete": done}, nil
	})
}

// deleteReceipt: DELETE /v1/purchases/:id/receipts/:rid. The goods leave the store and are open on the order again.
func (m *Module) deleteReceipt(c fiber.Ctx) error {
	if err := receiveRight(c, "delete"); err != nil {
		return err
	}
	return m.transition(c, "receipt_delete", func(tx pgx.Tx, id uuid.UUID, status string) (map[string]any, error) {
		if err := receivedStatus(status); err != nil {
			return nil, err
		}
		org, by := httpx.OrgID(c), httpx.UserID(c)
		old, err := loadReceipt(c, tx, id)
		if err != nil {
			return nil, err
		}
		lines, err := poLines(c, tx, id)
		if err != nil {
			return nil, err
		}
		closed := shortClosed(status, lines)
		if err := lockItems(c, tx, org, lines); err != nil {
			return nil, err
		}
		was := []map[string]any{}
		for _, o := range old.Lines {
			was = append(was, map[string]any{"purchase_line_id": o.PurchaseLine, "received": o.Received, "rejected": o.Rejected})
			if o.Move != nil {
				if err := dropPurchaseMove(c, tx, org, *o.Move); err != nil {
					return nil, err
				}
			}
		}
		if err := itemsHold(c, tx, org, itemIDs(lines)); err != nil {
			return nil, err
		}
		if err := dropReview(c, tx, org, by, old.ID); err != nil {
			return nil, err
		}
		// no lines = the receipt's journal entry is reversed
		if _, err := tx.Exec(c, `SELECT ledger_post($1, 'purchases', $2, 'grn:' || $3::text, $4::date, 'Goods received deleted', '[]')`, org, id, old.ID, old.Date); err != nil {
			return nil, err
		}
		if _, err := tx.Exec(c, `DELETE FROM purchase_receipts WHERE id=$1`, old.ID); err != nil { // its lines cascade
			return nil, err
		}
		done, err := settleReceipts(c, tx, id, by, closed)
		if err != nil {
			return nil, err
		}
		return map[string]any{"receipt": old.No, "was": map[string]any{"date": old.Date, "lines": was}, "complete": done}, nil
	})
}

// undoReceive: DELETE /v1/purchases/:id/receive takes back a purchase received in one go: the goods leave the store
// (machines leave the list, when nothing was recorded on them) and the purchase waits to be received again.
func (m *Module) undoReceive(c fiber.Ctx) error {
	if err := receiveRight(c, "delete"); err != nil {
		return err
	}
	return m.transition(c, "receive_undo", func(tx pgx.Tx, id uuid.UUID, status string) (map[string]any, error) {
		if status != "received" && status != "paid" {
			return nil, httpx.Err(409, "not_received", "Nothing was received on this purchase")
		}
		org, by := httpx.OrgID(c), httpx.UserID(c)
		if parts, err := exists(c, tx, `SELECT 1 FROM purchase_receipts WHERE purchase_id=$1`, id); err != nil {
			return nil, err
		} else if parts {
			return nil, httpx.Err(409, "use_receipts", "This purchase was received in parts; delete the goods receipts instead")
		}
		used, err := exists(c, tx, `SELECT 1 FROM assets a WHERE a.purchase_id=$1 AND a.org_id=$2 AND a.deleted_at IS NULL AND (
			EXISTS (SELECT 1 FROM activity_machine x WHERE x.asset_id=a.id AND x.deleted_at IS NULL)
			OR EXISTS (SELECT 1 FROM breakdowns x WHERE x.asset_id=a.id AND x.deleted_at IS NULL)
			OR EXISTS (SELECT 1 FROM maintenance_plans x WHERE x.asset_id=a.id AND x.deleted_at IS NULL)
			OR EXISTS (SELECT 1 FROM meters x WHERE x.target_type='asset' AND x.target_id=a.id AND x.deleted_at IS NULL))`, id, org)
		if err != nil {
			return nil, err
		}
		if used {
			return nil, httpx.Err(409, "asset_in_use", "The machine already has work, service or readings. Delete those first.")
		}
		lines, err := poLines(c, tx, id)
		if err != nil {
			return nil, err
		}
		if err := lockItems(c, tx, org, lines); err != nil {
			return nil, err
		}
		if loaded, err := exists(c, tx, `SELECT 1 FROM trip_loads tl JOIN stock_moves m ON m.id=tl.ref_id WHERE tl.org_id=$1 AND tl.ref_type='stock_move'
			AND m.ref_entity='purchases' AND m.ref_id=$2`, org, id); err != nil {
			return nil, err
		} else if loaded {
			return nil, httpx.Err(409, "entry_on_trip", "This entry is loaded on a trip. Take it off the trip first.")
		}
		if _, err := tx.Exec(c, `DELETE FROM stock_moves WHERE org_id=$1 AND ref_entity='purchases' AND ref_id=$2 AND kind='purchase_in'`, org, id); err != nil {
			return nil, err
		}
		if err := itemsHold(c, tx, org, itemIDs(lines)); err != nil {
			return nil, err
		}
		if _, err := tx.Exec(c, `UPDATE assets SET deleted_at=now(), version=version+1, updated_by=$3 WHERE purchase_id=$1 AND org_id=$2 AND deleted_at IS NULL`, id, org, by); err != nil {
			return nil, err
		}
		_, err = tx.Exec(c, `UPDATE purchases SET status=CASE WHEN ordered_on IS NULL THEN 'approved' ELSE 'ordered' END,
			received_at=NULL, received_on=NULL, version=version+1, updated_by=$2 WHERE id=$1`, id, by)
		return map[string]any{}, err
	})
}

// ---- the automatic supplier review of a receipt

// dropReview removes a receipt's review for good (the receipt goes with it); record_history keeps the scores.
func dropReview(ctx context.Context, tx pgx.Tx, org, by, receipt uuid.UUID) error {
	var id uuid.UUID
	var onTime, quality, price *int
	err := tx.QueryRow(ctx, `DELETE FROM vendor_reviews WHERE receipt_id=$1 AND org_id=$2 RETURNING id, on_time, quality, price`, receipt, org).
		Scan(&id, &onTime, &quality, &price)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	return history.Record(ctx, tx, history.Entry{OrgID: org, Entity: "vendor_reviews", EntityID: id, Op: "delete", By: by,
		Diff: map[string]any{"receipt_id": receipt, "on_time": onTime, "quality": quality, "price": price}})
}

// redoReview scores a corrected receipt again. Scores a person changed, and a review a person deleted, stay as they are.
func (m *Module) redoReview(ctx context.Context, tx pgx.Tx, org, by, purchase, receipt uuid.UUID, date string, recv, rej float64) error {
	if auto, err := exists(ctx, tx, `SELECT 1 FROM vendor_reviews WHERE receipt_id=$1 AND NOT edited AND deleted_at IS NULL`, receipt); err != nil || !auto {
		return err
	}
	if err := dropReview(ctx, tx, org, by, receipt); err != nil {
		return err
	}
	var party uuid.UUID
	var expected *string
	var quote *uuid.UUID
	if err := tx.QueryRow(ctx, `SELECT party_id, expected_on::text, quote_id FROM purchases WHERE id=$1`, purchase).Scan(&party, &expected, &quote); err != nil {
		return err
	}
	return m.autoReview(ctx, tx, org, by, party, purchase, receipt, date, expected, quote, recv, rej)
}
