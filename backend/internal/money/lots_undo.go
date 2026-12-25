package money

import (
	"context"
	"encoding/json"
	"errors"
	"math"

	"github.com/gofiber/fiber/v3"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"app/internal/platform/history"
	"app/internal/platform/httpx"
	"app/internal/stock"
)

// Correcting what was done to a lot (M16): a split, store change, processing, spoilage or merge can be changed and
// taken back. Quantities return to the lot they came from and the linked store item follows. A split or merged lot must
// be untouched: once it was sold, moved, split again or loaded on a trip, that has to be undone first.

type lotMove struct {
	ID, Lot   uuid.UUID
	Kind      string
	Qty       *float64
	Date      string
	ToLot     *uuid.UUID
	Store     *uuid.UUID
	FromStore *uuid.UUID
	Notes     string
}

func (mv lotMove) qty() float64 {
	if mv.Qty == nil {
		return 0
	}
	return *mv.Qty
}

func (mv lotMove) diff() map[string]any {
	return map[string]any{"kind": mv.Kind, "qty": mv.Qty, "date": mv.Date, "to_lot": mv.ToLot, "store_id": mv.Store, "notes": mv.Notes}
}

const lotMoveSel = `SELECT id, lot_id, kind, qty::float8, date::text, to_lot, store_id, from_store, notes FROM lot_moves `

// loadMove reads a move of the lot in the path and locks the lot. Sales and returns change on their sale.
func (m *Module) loadMove(c fiber.Ctx, tx pgx.Tx) (lotMove, error) {
	var mv lotMove
	id, err := idParam(c, "id")
	if err != nil {
		return mv, err
	}
	mid, err := idParam(c, "mid")
	if err != nil {
		return mv, err
	}
	if _, err := m.fetchLot(c, tx, id); err != nil { // scope + 404
		return mv, err
	}
	if _, err := lock(c, tx, "lots", id); err != nil {
		return mv, err
	}
	rows, err := tx.Query(c, lotMoveSel+`WHERE id=$1 AND lot_id=$2 AND org_id=$3 FOR UPDATE`, mid, id, httpx.OrgID(c))
	if err != nil {
		return mv, err
	}
	mv, err = pgx.CollectExactlyOneRow(rows, pgx.RowToStructByPos[lotMove])
	if errors.Is(err, pgx.ErrNoRows) {
		return mv, httpx.ErrNotFound
	}
	if err != nil {
		return mv, err
	}
	if mv.Kind == "sale" || mv.Kind == "sale_return" {
		return mv, httpx.Err(409, "move_from_sale", "This entry comes from a sale. Change the sale or its return instead.")
	}
	return mv, nil
}

// lotUntouched refuses to change or remove a split or merged lot something was already done with.
func lotUntouched(ctx context.Context, tx pgx.Tx, id uuid.UUID) error {
	var ok bool
	if err := tx.QueryRow(ctx, `SELECT l.qty_left = l.qty
		AND NOT EXISTS(SELECT 1 FROM lot_moves WHERE lot_id=l.id AND kind NOT IN ('sale','sale_return'))
		AND NOT EXISTS(SELECT 1 FROM sale_lines sl JOIN sales s ON s.id=sl.sale_id WHERE sl.lot_id=l.id AND s.deleted_at IS NULL AND s.status NOT IN ('cancelled','rejected'))
		AND NOT EXISTS(SELECT 1 FROM trip_loads tl JOIN trips t ON t.id=tl.trip_id WHERE tl.lot_id=l.id AND t.deleted_at IS NULL)
		FROM lots l WHERE l.id=$1 FOR UPDATE`, id).Scan(&ok); err != nil {
		return err
	}
	if !ok {
		return httpx.Err(409, "lot_used", "The lot made here was already sold, split, moved or loaded on a trip. Undo that first.")
	}
	return nil
}

// dropLotStock takes back one stock entry a lot made (kind, quantity in the lot's unit, day). When it cannot be told
// which one it was, the opposite entry is posted, so the balance is right either way.
func dropLotStock(ctx context.Context, tx pgx.Tx, org, by, lot uuid.UUID, qty float64, kind, opposite, refEntity string, refID uuid.UUID, date string) error {
	var item *uuid.UUID
	var unit string
	if err := tx.QueryRow(ctx, `SELECT item_id, unit FROM lots WHERE id=$1 AND org_id=$2`, lot, org).Scan(&item, &unit); err != nil || item == nil {
		return err
	}
	q, err := stock.Convert(ctx, tx, org, *item, qty, unit)
	if err != nil {
		return err
	}
	tag, err := tx.Exec(ctx, `DELETE FROM stock_moves WHERE id=(SELECT id FROM stock_moves WHERE org_id=$1 AND item_id=$2 AND kind=$3
		AND ref_entity=$4 AND ref_id=$5 AND abs(abs(qty) - $6) < 0.000001 AND date=$7::date ORDER BY id DESC LIMIT 1)`, org, *item, kind, refEntity, refID, q, date)
	if err != nil || tag.RowsAffected() > 0 {
		return err
	}
	return lotStock(ctx, tx, org, by, lot, qty, opposite, refEntity, refID, date)
}

// undoLotMove takes a move back and removes it. The caller checked and locked the lot.
func undoLotMove(ctx context.Context, tx pgx.Tx, org, by uuid.UUID, mv lotMove) error {
	switch mv.Kind {
	case "process", "spoil":
		if err := takeFromLot(ctx, tx, mv.Lot, -mv.qty(), mv.Kind, by); err != nil {
			return err
		}
		if err := dropLotStock(ctx, tx, org, by, mv.Lot, mv.qty(), "damage", "return", "lots", mv.Lot, mv.Date); err != nil {
			return err
		}
	case "store":
		if err := setMoveStore(ctx, tx, by, mv, mv.FromStore); err != nil {
			return err
		}
	case "split", "merge":
		if mv.ToLot == nil {
			return httpx.Err(409, "lot_used", "The lot made here is not known any more")
		}
		if err := lotUntouched(ctx, tx, *mv.ToLot); err != nil {
			return err
		}
		// a merge took from several lots: all of them get their quantity back
		rows, err := tx.Query(ctx, lotMoveSel+`WHERE org_id=$1 AND to_lot=$2 AND kind=$3 ORDER BY lot_id FOR UPDATE`, org, *mv.ToLot, mv.Kind)
		if err != nil {
			return err
		}
		all, err := pgx.CollectRows(rows, pgx.RowToStructByPos[lotMove])
		if err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `UPDATE lots SET deleted_at=now(), version=version+1, updated_by=$2 WHERE id=$1`, *mv.ToLot, by); err != nil {
			return err
		}
		for _, x := range all {
			if err := takeFromLot(ctx, tx, x.Lot, -x.qty(), x.Kind, by); err != nil {
				return err
			}
			if x.ID == mv.ID {
				continue
			}
			if _, err := tx.Exec(ctx, `DELETE FROM lot_moves WHERE id=$1`, x.ID); err != nil {
				return err
			}
			if err := history.Record(ctx, tx, history.Entry{OrgID: org, Entity: "lots", EntityID: x.Lot, Op: "update", By: by, Diff: map[string]any{"move_deleted": x.diff()}}); err != nil {
				return err
			}
		}
		if err := history.Record(ctx, tx, history.Entry{OrgID: org, Entity: "lots", EntityID: *mv.ToLot, Op: "delete", By: by, Diff: map[string]any{"undone": mv.Kind}}); err != nil {
			return err
		}
	}
	if _, err := tx.Exec(ctx, `DELETE FROM lot_moves WHERE id=$1`, mv.ID); err != nil {
		return err
	}
	return history.Record(ctx, tx, history.Entry{OrgID: org, Entity: "lots", EntityID: mv.Lot, Op: "update", By: by, Diff: map[string]any{"move_deleted": mv.diff()}})
}

// setMoveStore: what a store change moved the lot to becomes store. The latest change decides where the lot is now; an
// earlier one only changes where the next one came from.
func setMoveStore(ctx context.Context, tx pgx.Tx, by uuid.UUID, mv lotMove, store *uuid.UUID) error {
	tag, err := tx.Exec(ctx, `UPDATE lot_moves SET from_store=$3 WHERE id=(SELECT n.id FROM lot_moves n, lot_moves t WHERE t.id=$1 AND n.lot_id=$2 AND n.kind='store'
		AND (n.created_at, n.id) > (t.created_at, t.id) ORDER BY n.created_at, n.id LIMIT 1)`, mv.ID, mv.Lot, store)
	if err != nil || tag.RowsAffected() > 0 {
		return err
	}
	_, err = tx.Exec(ctx, `UPDATE lots SET store_id=$2, version=version+1, updated_by=$3 WHERE id=$1`, mv.Lot, store, by)
	return err
}

// deleteLotMove: DELETE /v1/lots/:id/moves/:mid. Answers with the lot.
func (m *Module) deleteLotMove(c fiber.Ctx) error {
	return m.tx(c, 200, func(tx pgx.Tx) (json.RawMessage, error) {
		mv, err := m.loadMove(c, tx)
		if err != nil {
			return nil, err
		}
		if err := undoLotMove(c, tx, httpx.OrgID(c), httpx.UserID(c), mv); err != nil {
			return nil, err
		}
		return m.fetchLot(c, tx, mv.Lot)
	})
}

// updateLotMove: PATCH /v1/lots/:id/moves/:mid {qty?, date?, store_id? (store), notes?}. The kind stays; a merge took all
// that was left, so its quantities stay too. Answers with the lot.
func (m *Module) updateLotMove(c fiber.Ctx) error {
	var in struct {
		Qty     opt[float64]   `json:"qty"`
		Date    opt[string]    `json:"date"`
		StoreID opt[uuid.UUID] `json:"store_id"`
		Notes   opt[string]    `json:"notes"`
	}
	if err := c.Bind().Body(&in); err != nil {
		return bad()
	}
	f, v := map[string]string{}, map[string]any{}
	if err := dateField(c, m.d.DB, in.Date, false, "date", f, v); err != nil {
		return err
	}
	text(in.Notes, "notes", 2000, f, v)
	if in.Qty.Set && (in.Qty.Null || !(in.Qty.V > 0) || math.IsInf(in.Qty.V, 0) || in.Qty.V > 1e12) {
		f["qty"] = "invalid"
	}
	if in.StoreID.Set {
		if in.StoreID.Null {
			f["store_id"] = "required"
		} else if ok, err := inOrg(c, m.d.DB, "features", in.StoreID.V); err != nil {
			return err
		} else if !ok {
			f["store_id"] = "invalid"
		}
	}
	if len(f) > 0 {
		return validation(f)
	}
	org, by := httpx.OrgID(c), httpx.UserID(c)
	return m.tx(c, 200, func(tx pgx.Tx) (json.RawMessage, error) {
		mv, err := m.loadMove(c, tx)
		if err != nil {
			return nil, err
		}
		was := mv.diff()
		oldQty, oldDate := mv.qty(), mv.Date
		if d, ok := v["date"].(string); ok {
			mv.Date = d
		}
		qty := oldQty
		if in.Qty.Set {
			qty = in.Qty.V
		}
		changed := math.Abs(qty-oldQty) > 1e-9
		switch mv.Kind {
		case "merge", "store":
			if in.Qty.Set && changed {
				return nil, validation(map[string]string{"qty": "not_allowed"})
			}
		case "split":
			if changed {
				if mv.ToLot == nil {
					return nil, httpx.Err(409, "lot_used", "The lot made here is not known any more")
				}
				if err := lotUntouched(c, tx, *mv.ToLot); err != nil {
					return nil, err
				}
				if err := takeFromLot(c, tx, mv.Lot, qty-oldQty, "split", by); err != nil {
					return nil, err
				}
				if _, err := tx.Exec(c, `UPDATE lots SET qty=$2, qty_left=$2, version=version+1, updated_by=$3 WHERE id=$1`, *mv.ToLot, qty, by); err != nil {
					return nil, err
				}
				if err := history.Record(c, tx, history.Entry{OrgID: org, Entity: "lots", EntityID: *mv.ToLot, Op: "update", By: by, Diff: map[string]any{"qty": qty}}); err != nil {
					return nil, err
				}
			}
		case "process", "spoil":
			if changed {
				if err := takeFromLot(c, tx, mv.Lot, qty-oldQty, mv.Kind, by); err != nil {
					return nil, err
				}
			}
			if changed || mv.Date != oldDate {
				if err := dropLotStock(c, tx, org, by, mv.Lot, oldQty, "damage", "return", "lots", mv.Lot, oldDate); err != nil {
					return nil, err
				}
				if err := lotStock(c, tx, org, by, mv.Lot, qty, "damage", "lots", mv.Lot, mv.Date); err != nil {
					return nil, err
				}
			}
		}
		if in.StoreID.Set {
			if mv.Kind != "store" {
				return nil, validation(map[string]string{"store_id": "not_allowed"})
			}
			if err := setMoveStore(c, tx, by, mv, &in.StoreID.V); err != nil {
				return nil, err
			}
			mv.Store = &in.StoreID.V
		}
		if mv.Qty != nil {
			mv.Qty = &qty
		}
		if n, ok := v["notes"].(string); ok {
			mv.Notes = n
		}
		if mv.Kind == "merge" && mv.ToLot != nil { // one merge, one date and note
			if _, err := tx.Exec(c, `UPDATE lot_moves SET date=$3::date, notes=$4 WHERE org_id=$1 AND to_lot=$2 AND kind='merge'`, org, *mv.ToLot, mv.Date, mv.Notes); err != nil {
				return nil, err
			}
		}
		if _, err := tx.Exec(c, `UPDATE lot_moves SET qty=$2, date=$3::date, store_id=$4, notes=$5 WHERE id=$1`, mv.ID, mv.Qty, mv.Date, mv.Store, mv.Notes); err != nil {
			return nil, err
		}
		if err := history.Record(c, tx, history.Entry{OrgID: org, Entity: "lots", EntityID: mv.Lot, Op: "update", By: by,
			Diff: map[string]any{"move_edited": mv.diff(), "was": was}}); err != nil {
			return nil, err
		}
		return m.fetchLot(c, tx, mv.Lot)
	})
}
