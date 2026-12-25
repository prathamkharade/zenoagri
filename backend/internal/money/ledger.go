package money

import (
	"encoding/json"
	"errors"
	"math"
	"slices"
	"strings"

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

// Worker ledger. A mistake is corrected in place (PATCH, DELETE): every change is kept in record_history and the
// books re-post the entry. POST /:id/reverse still appends an adjustment of the opposite effect. "Settle /
// cross-off" marks earlier entries as settled by a later one (settles[] or settle_all);
// crossed-off rows stay in the history. Advances and loans ask for approval (kind
// worker_advance); a pending entry does not count in the balance.

var ledgerKinds = []string{"advance", "loan", "wage_earned", "bonus", "deduction", "repayment", "wage_paid", "adjustment"}

// sign of each kind's effect on "what the worker owes the farm".
var kindSign = map[string]float64{"advance": 1, "loan": 1, "wage_paid": 1, "deduction": 1,
	"wage_earned": -1, "bonus": -1, "repayment": -1, "adjustment": 1}

var methods = []string{"cash", "bank", "upi"}

type entryIn struct {
	ID         opt[uuid.UUID] `json:"id"`
	PersonID   uuid.UUID      `json:"person_id"`
	Date       opt[string]    `json:"date"`
	Kind       string         `json:"kind"`
	Amount     float64        `json:"amount"`
	Method     opt[string]    `json:"method"`
	Ref        opt[string]    `json:"ref"`
	Notes      opt[string]    `json:"notes"`
	Settles    []uuid.UUID    `json:"settles"`
	SettleAll  bool           `json:"settle_all"`
	DeviceTime opt[string]    `json:"device_time"`
}

const entrySel = `to_jsonb(t) - 'org_id' || jsonb_build_object('person_name', p.name,
	'approval_id', (SELECT ap.id FROM approvals ap WHERE ap.entity_type='worker_ledger' AND ap.entity_id=t.id AND ap.status='pending'))`
const entryFrom = ` FROM worker_ledger t JOIN people p ON p.id=t.person_id`

func entryPost(c fiber.Ctx) func(json.RawMessage) (json.RawMessage, error) {
	return moneyPost(c, "amount", "effect")
}

func (m *Module) fetchEntry(c fiber.Ctx, q db.Querier, id uuid.UUID) (json.RawMessage, error) {
	return fetch(c, q, entrySel, entryFrom, "t.deleted_at IS NULL", id, entryPost(c))
}

var ledgerSpec = listquery.Spec{
	Filters: map[string]listquery.Field{"person_id": {Column: "t.person_id", Type: listquery.UUID}, "kind": {Column: "t.kind", Type: listquery.Text},
		"status": {Column: "t.status", Type: listquery.Text}, "date": {Column: "t.date", Type: listquery.Time}},
	Sorts:       map[string]listquery.Field{"date": {Column: "t.date", Type: listquery.Time}, "created_at": {Column: "t.created_at", Type: listquery.Time}},
	DefaultSort: "-date", IDColumn: "t.id",
}

func (m *Module) listLedger(c fiber.Ctx) error {
	cond, args := "t.org_id = $1 AND t.deleted_at IS NULL", []any{}
	if c.Query("open") == "true" { // not crossed off, not reversed
		cond += " AND t.settled_by IS NULL AND t.reversed_by IS NULL AND t.reverses IS NULL AND t.status='posted'"
	}
	cond, args = assignedOnly(c, cond, args)
	return m.page(c, ledgerSpec, entrySel, entryFrom, cond, entryPost(c), args...)
}

func (m *Module) getEntry(c fiber.Ctx) error {
	id, err := idParam(c, "id")
	if err != nil {
		return err
	}
	j, err := m.fetchEntry(c, m.d.DB, id)
	if err != nil {
		return err
	}
	return sendJSON(c, 200, j)
}

func (m *Module) createEntry(c fiber.Ctx) error {
	var in entryIn
	if err := c.Bind().Body(&in); err != nil {
		return bad()
	}
	a := perm.FromCtx(c)
	if !a.SeeMoney {
		return httpx.Err(403, "forbidden", "You cannot record money")
	}
	f, v := map[string]string{}, map[string]any{}
	if !slices.Contains(ledgerKinds, in.Kind) {
		f["kind"] = "invalid"
	}
	if in.Amount == 0 || math.IsNaN(in.Amount) || math.IsInf(in.Amount, 0) || math.Abs(in.Amount) > 1e10 || (in.Kind != "adjustment" && in.Amount < 0) {
		f["amount"] = "invalid"
	}
	if err := dateField(c, m.d.DB, in.Date, true, "date", f, v); err != nil {
		return err
	}
	if in.Method.Set {
		if !in.Method.Null && !slices.Contains(methods, in.Method.V) {
			f["method"] = "invalid"
		}
		v["method"] = in.Method.val()
	}
	text(in.Ref, "ref", 120, f, v)
	text(in.Notes, "notes", 2000, f, v)
	deviceTime(in.DeviceTime, v)
	if len(in.Settles) > 200 {
		f["settles"] = "too_long"
	}
	if len(f) > 0 {
		return validation(f)
	}
	amount := math.Round(in.Amount*100) / 100
	v["person_id"], v["kind"], v["amount"], v["effect"] = in.PersonID, in.Kind, amount, kindSign[in.Kind]*amount
	return m.tx(c, 201, func(tx pgx.Tx) (json.RawMessage, error) {
		var name string
		err := tx.QueryRow(c, `SELECT name FROM people WHERE id=$1 AND org_id=$2 AND deleted_at IS NULL FOR UPDATE`, in.PersonID, a.OrgID).Scan(&name)
		if err == pgx.ErrNoRows {
			return nil, validation(map[string]string{"person_id": "invalid"})
		}
		if err != nil {
			return nil, err
		}
		id, err := insertRow(c, tx, "worker_ledger", in.ID, v)
		if err != nil {
			return nil, err
		}
		pending := false
		if in.Kind == "advance" || in.Kind == "loan" {
			if pending, err = approvals.Request(c, tx, a, approvals.Req{Kind: "worker_advance", EntityType: "worker_ledger", EntityID: id,
				Amount: amount, Summary: strings.ToUpper(in.Kind[:1]) + in.Kind[1:] + " to " + name}); err != nil {
				return nil, err
			}
			if pending {
				if _, err := tx.Exec(c, `UPDATE worker_ledger SET status='pending' WHERE id=$1`, id); err != nil {
					return nil, err
				}
			}
		}
		if len(in.Settles) > 0 || in.SettleAll {
			if pending {
				return nil, validation(map[string]string{"settles": "pending_approval"})
			}
			if err := settle(c, tx, a.OrgID, in.PersonID, id, in.Settles, in.SettleAll); err != nil {
				return nil, err
			}
		}
		return m.fetchEntry(c, tx, id)
	})
}

// settle crosses off entries of the person with entry `by`. settle_all crosses off every open
// entry (including `by`) and is allowed only when the balance is then zero.
func settle(c fiber.Ctx, tx pgx.Tx, org, person, by uuid.UUID, ids []uuid.UUID, all bool) error {
	open := `person_id=$1 AND org_id=$2 AND deleted_at IS NULL AND status='posted' AND settled_by IS NULL AND reversed_by IS NULL AND reverses IS NULL`
	if all {
		var bal float64
		if err := tx.QueryRow(c, `SELECT coalesce(sum(effect),0) FROM worker_ledger WHERE person_id=$1 AND org_id=$2 AND status='posted' AND deleted_at IS NULL`, person, org).Scan(&bal); err != nil {
			return err
		}
		if math.Abs(bal) > 0.005 {
			return httpx.Err(409, "balance_not_zero", "The balance must be zero to settle everything")
		}
		_, err := tx.Exec(c, `UPDATE worker_ledger SET settled_by=$3, version=version+1 WHERE `+open, person, org, by)
		return err
	}
	seen := map[uuid.UUID]bool{by: true}
	ids = slices.DeleteFunc(slices.Clone(ids), func(x uuid.UUID) bool { dup := seen[x]; seen[x] = true; return dup })
	tag, err := tx.Exec(c, `UPDATE worker_ledger SET settled_by=$3, version=version+1 WHERE `+open+` AND id = ANY($4)`, person, org, by, ids)
	if err != nil {
		return err
	}
	if int(tag.RowsAffected()) != len(ids) {
		return validation(map[string]string{"settles": "invalid"})
	}
	_, err = tx.Exec(c, `UPDATE worker_ledger SET settles=$2 WHERE id=$1`, by, ids)
	return err
}

// reverseEntry appends an adjustment that cancels a posted entry's effect.
func (m *Module) reverseEntry(c fiber.Ctx) error {
	id, err := idParam(c, "id")
	if err != nil {
		return err
	}
	var in struct {
		ID    opt[uuid.UUID] `json:"id"`
		Notes string         `json:"notes"`
	}
	if len(c.Body()) > 0 {
		if err := c.Bind().Body(&in); err != nil {
			return bad()
		}
	}
	a := perm.FromCtx(c)
	if !a.SeeMoney {
		return httpx.Err(403, "forbidden", "You cannot record money")
	}
	return m.tx(c, 201, func(tx pgx.Tx) (json.RawMessage, error) {
		var person uuid.UUID
		var effect float64
		var status string
		var reversedBy, reverses *uuid.UUID
		err := tx.QueryRow(c, `SELECT person_id, effect, status, reversed_by, reverses FROM worker_ledger WHERE id=$1 AND org_id=$2 AND deleted_at IS NULL FOR UPDATE`, id, a.OrgID).
			Scan(&person, &effect, &status, &reversedBy, &reverses)
		if err == pgx.ErrNoRows {
			return nil, httpx.ErrNotFound
		}
		if err != nil {
			return nil, err
		}
		if status != "posted" || reversedBy != nil || reverses != nil {
			return nil, httpx.Err(409, "cannot_reverse", "Only a posted entry that is not already reversed can be reversed")
		}
		today, err := orgToday(c, tx, a.OrgID)
		if err != nil {
			return nil, err
		}
		notes := strings.TrimSpace(in.Notes)
		if len([]rune(notes)) > 2000 {
			return nil, validation(map[string]string{"notes": "too_long"})
		}
		rid, err := insertRow(c, tx, "worker_ledger", in.ID, map[string]any{"person_id": person, "date": today, "kind": "adjustment",
			"amount": -effect, "effect": -effect, "reverses": id, "ref": "reversal", "notes": notes})
		if err != nil {
			return nil, err
		}
		if _, err := tx.Exec(c, `UPDATE worker_ledger SET reversed_by=$2, version=version+1, updated_by=$3 WHERE id=$1`, id, rid, a.UserID); err != nil {
			return nil, err
		}
		if err := history.Record(c, tx, history.Entry{OrgID: a.OrgID, Entity: "worker_ledger", EntityID: id, Op: "update", By: a.UserID,
			Diff: map[string]any{"reversed_by": rid}}); err != nil {
			return nil, err
		}
		return m.fetchEntry(c, tx, rid)
	})
}

type entryPatch struct {
	Version int          `json:"version"`
	Date    opt[string]  `json:"date"`
	Kind    opt[string]  `json:"kind"`
	Amount  opt[float64] `json:"amount"`
	Method  opt[string]  `json:"method"`
	Ref     opt[string]  `json:"ref"`
	Notes   opt[string]  `json:"notes"`
}

// entryRow is what a correction needs to know about an entry.
type entryRow struct {
	person              uuid.UUID
	kind, status        string
	amount              float64
	version             int
	activity, settledBy *uuid.UUID
	reversedBy, revers  *uuid.UUID
	period              bool
}

// lockEntry loads a live entry for a correction. Pay that comes from a task is changed on the task.
func lockEntry(c fiber.Ctx, tx pgx.Tx, id uuid.UUID) (entryRow, error) {
	var x entryRow
	err := tx.QueryRow(c, `SELECT person_id, kind, status, amount::float8, version, activity_id, settled_by, reversed_by, reverses, period_from IS NOT NULL
		FROM worker_ledger WHERE id=$1 AND org_id=$2 AND deleted_at IS NULL FOR UPDATE`, id, httpx.OrgID(c)).
		Scan(&x.person, &x.kind, &x.status, &x.amount, &x.version, &x.activity, &x.settledBy, &x.reversedBy, &x.revers, &x.period)
	if errors.Is(err, pgx.ErrNoRows) {
		return x, httpx.ErrNotFound
	}
	if err != nil {
		return x, err
	}
	if err := scoped404(c, tx, "people", x.person); err != nil {
		return x, err
	}
	if a := perm.FromCtx(c); !a.IsOwner && a.Visibility == "assigned" {
		if ok, err := exists(c, tx, `SELECT 1 FROM worker_ledger WHERE id=$1 AND created_by=$2`, id, a.UserID); err != nil {
			return x, err
		} else if !ok {
			return x, httpx.ErrNotFound
		}
	}
	if x.activity != nil {
		return x, httpx.Err(409, "from_task", "This pay comes from a task. Change the worker's line on that task instead.")
	}
	return x, nil
}

// unsettle re-opens the entries crossed off together with an entry: after a correction they may not add up any more.
func unsettle(c fiber.Ctx, tx pgx.Tx, id uuid.UUID, settledBy *uuid.UUID) error {
	_, err := tx.Exec(c, `UPDATE worker_ledger SET settled_by=NULL, version=version+1 WHERE org_id=$1 AND (settled_by=$2 OR settled_by=$3)`,
		httpx.OrgID(c), id, settledBy)
	return err
}

// updateEntry corrects an entry in place. A changed advance or loan asks for approval again.
func (m *Module) updateEntry(c fiber.Ctx) error {
	id, err := idParam(c, "id")
	if err != nil {
		return err
	}
	var in entryPatch
	if err := c.Bind().Body(&in); err != nil {
		return bad()
	}
	a := perm.FromCtx(c)
	if !a.SeeMoney {
		return httpx.Err(403, "forbidden", "You cannot record money")
	}
	f, v := map[string]string{}, map[string]any{}
	if in.Version == 0 {
		f["version"] = "required"
	}
	if err := dateField(c, m.d.DB, in.Date, false, "date", f, v); err != nil {
		return err
	}
	if in.Kind.Set && !slices.Contains(ledgerKinds, in.Kind.V) {
		f["kind"] = "invalid"
	}
	if in.Method.Set {
		if !in.Method.Null && !slices.Contains(methods, in.Method.V) {
			f["method"] = "invalid"
		}
		v["method"] = in.Method.val()
	}
	text(in.Ref, "ref", 120, f, v)
	text(in.Notes, "notes", 2000, f, v)
	if len(f) > 0 {
		return validation(f)
	}
	return send409(c, m.tx(c, 200, func(tx pgx.Tx) (json.RawMessage, error) {
		x, err := lockEntry(c, tx, id)
		if err != nil {
			return nil, err
		}
		if x.reversedBy != nil || x.revers != nil {
			return nil, httpx.Err(409, "entry_reversed", "This entry was reversed. Delete it instead.")
		}
		kind, amount := x.kind, x.amount
		if in.Kind.Set {
			if x.period && in.Kind.V != x.kind {
				return nil, validation(map[string]string{"kind": "from_attendance"})
			}
			kind = in.Kind.V
		}
		if in.Amount.Set {
			amount = math.Round(in.Amount.V*100) / 100
		}
		if amount == 0 || math.IsNaN(amount) || math.Abs(amount) > 1e10 || (kind != "adjustment" && amount < 0) {
			return nil, validation(map[string]string{"amount": "invalid"})
		}
		changed := kind != x.kind || amount != x.amount
		if changed {
			v["kind"], v["amount"], v["effect"] = kind, amount, kindSign[kind]*amount
			if err := unsettle(c, tx, id, x.settledBy); err != nil {
				return nil, err
			}
			if x.version, err = entryVersion(c, tx, id, x.version, &in.Version); err != nil {
				return nil, err
			}
		}
		fetchFn := func(q db.Querier, id uuid.UUID) (json.RawMessage, error) { return m.fetchEntry(c, q, id) }
		if err := updateRow(c, tx, "worker_ledger", id, in.Version, x.version, v, fetchFn); err != nil {
			return nil, err
		}
		if changed || x.status == "rejected" {
			status := "posted"
			if err := approvals.Cancel(c, tx, "worker_ledger", id); err != nil {
				return nil, err
			}
			if kind == "advance" || kind == "loan" {
				var name string
				if err := tx.QueryRow(c, `SELECT name FROM people WHERE id=$1`, x.person).Scan(&name); err != nil {
					return nil, err
				}
				pending, err := approvals.Request(c, tx, a, approvals.Req{Kind: "worker_advance", EntityType: "worker_ledger", EntityID: id,
					Amount: amount, Summary: strings.ToUpper(kind[:1]) + kind[1:] + " to " + name})
				if err != nil {
					return nil, err
				}
				if pending {
					status = "pending"
				}
			}
			if _, err := tx.Exec(c, `UPDATE worker_ledger SET status=$2 WHERE id=$1`, id, status); err != nil {
				return nil, err
			}
		}
		return m.fetchEntry(c, tx, id)
	}))
}

// entryVersion follows the version bump unsettle may have given the entry itself, so an up-to-date client is not
// refused for it (a stale one still is).
func entryVersion(c fiber.Ctx, tx pgx.Tx, id uuid.UUID, before int, sent *int) (int, error) {
	var now int
	if err := tx.QueryRow(c, `SELECT version FROM worker_ledger WHERE id=$1`, id).Scan(&now); err != nil {
		return 0, err
	}
	if *sent == before {
		*sent = now
	}
	return now, nil
}

// deleteEntry removes an entry from the balance and the books. A reversed entry goes together with its reversal.
func (m *Module) deleteEntry(c fiber.Ctx) error {
	id, err := idParam(c, "id")
	if err != nil {
		return err
	}
	if !perm.FromCtx(c).SeeMoney {
		return httpx.Err(403, "forbidden", "You cannot record money")
	}
	tx, err := m.d.DB.Begin(c)
	if err != nil {
		return err
	}
	defer tx.Rollback(c)
	x, err := lockEntry(c, tx, id)
	if err != nil {
		return err
	}
	ids := []uuid.UUID{id}
	for _, o := range []*uuid.UUID{x.reversedBy, x.revers} {
		if o != nil {
			ids = append(ids, *o)
		}
	}
	if err := unsettle(c, tx, id, x.settledBy); err != nil {
		return err
	}
	if err := deleteEntries(c, tx, ids); err != nil {
		return err
	}
	if err := tx.Commit(c); err != nil {
		return err
	}
	return c.SendStatus(204)
}

func deleteEntries(c fiber.Ctx, tx pgx.Tx, ids []uuid.UUID) error {
	org, by := httpx.OrgID(c), httpx.UserID(c)
	if _, err := tx.Exec(c, `UPDATE worker_ledger SET deleted_at=now(), updated_by=$3, version=version+1 WHERE org_id=$1 AND id = ANY($2)`, org, ids, by); err != nil {
		return err
	}
	for _, id := range ids {
		if err := approvals.Cancel(c, tx, "worker_ledger", id); err != nil {
			return err
		}
		if err := history.Record(c, tx, history.Entry{OrgID: org, Entity: "worker_ledger", EntityID: id, Op: "delete", By: by}); err != nil {
			return err
		}
	}
	return nil
}
