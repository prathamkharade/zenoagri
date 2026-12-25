package work

import (
	"context"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"app/internal/approvals"
	"app/internal/platform/httpx"
	"app/internal/platform/perm"
	"app/internal/stock"
)

// A spray is an activity of type `spray`. What was sprayed are its inputs (the farm's own store items), like any other
// task. A chemical_application approval rule holds a spray until it is approved (RULES §2).

// afterActivity asks for a spray's approval, issues its stock and freezes its costs for an activity just written in tx.
// ask: the write created the row or set its type.
func afterActivity(ctx context.Context, tx pgx.Tx, a *perm.Access, org, id uuid.UUID, ask bool) error {
	var typ, status, approval, title string
	err := tx.QueryRow(ctx, `SELECT lv.code, t.status, t.approval_status, coalesce(nullif(t.title, ''), 'Spray')
		FROM activities t JOIN lookup_values lv ON lv.id=t.type WHERE t.id=$1 AND t.org_id=$2`, id, org).Scan(&typ, &status, &approval, &title)
	if err != nil {
		return err
	}
	if typ == "spray" && status != "cancelled" {
		if err := checkSpray(ctx, tx, a, id, title, status, approval, ask); err != nil {
			return err
		}
	}
	if err := stock.SyncActivity(ctx, tx, org, id, a.UserID); err != nil {
		return err
	}
	return syncLines(ctx, tx, org, a.UserID, id, false)
}

func checkSpray(ctx context.Context, tx pgx.Tx, a *perm.Access, id uuid.UUID, title, status, approval string, ask bool) error {
	if ask && approval != "approved" {
		pending, err := approvals.Request(ctx, tx, a, approvals.Req{Kind: "chemical_application", EntityType: "activities", EntityID: id,
			Summary: "Spray: " + title})
		if err != nil {
			return err
		}
		approval = "none"
		if pending {
			approval = "pending"
		}
		if _, err := tx.Exec(ctx, `UPDATE activities SET approval_status=$2 WHERE id=$1`, id, approval); err != nil {
			return err
		}
	}
	if (status == "done" || status == "in_progress") && (approval == "pending" || approval == "rejected") {
		return &httpx.APIError{Status: 422, Code: "approval_pending", Message: "This spray needs approval before it can start",
			Fields: map[string]string{"status": "approval_pending"}}
	}
	return nil
}

// cleanChem keeps the one thing `chem` records: that protective gear was confirmed. Older app versions also send a
// product and dose; those are dropped, not refused, so their offline records still arrive.
func cleanChem(m map[string]any) map[string]any {
	if m["ppe_confirmed"] == true {
		return map[string]any{"ppe_confirmed": true}
	}
	return map[string]any{}
}

// decideActivity is the approval applier for sprays.
func decideActivity(ctx context.Context, tx pgx.Tx, org, id, by uuid.UUID, approved bool) error {
	st := "rejected"
	if approved {
		st = "approved"
	}
	_, err := tx.Exec(ctx, `UPDATE activities SET approval_status=$3, version=version+1, updated_by=$4 WHERE id=$1 AND org_id=$2`, id, org, st, by)
	return err
}
