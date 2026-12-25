package refs

import (
	"context"
	"fmt"
	"slices"
	"strings"

	"github.com/jackc/pgx/v5"

	"app/internal/platform/db"
	"app/internal/platform/httpx"
)

// labels names tables the way an admin knows them; the others show their table name.
var labels = map[string]string{
	"orgs": "farm accounts", "regions": "states or districts", "countries": "countries", "units": "units", "activities": "tasks",
	"features": "map objects", "items": "store items", "assets": "machines", "people": "workers", "lots": "harvest lots",
	"stock_moves": "stock entries", "parties": "suppliers and buyers", "animal_groups": "animal groups", "crop_batches": "crop batches",
	"nursery_batches": "nursery batches", "lab_tests": "tests", "observations": "scouting records", "visits": "visitor records",
	"activity_resources": "task lines", "waste_records": "waste records", "knowledge": "guides", "production_records": "milk and egg records",
}

// InUse says in words what still points at a row of table ("3 tasks, 1 budget line"), "" when nothing does. It reads
// every foreign key to the table from the catalogue, so new tables count without a change here, and the declared array
// columns, which have none. owned tables are left out (they go with the row).
func InUse(ctx context.Context, q db.Querier, table string, id any, owned ...string) (string, error) {
	return inUse(ctx, q, table, id, false, owned)
}

// LiveUse is InUse without deleted records: for a row that is only taken off the lists, not removed.
func LiveUse(ctx context.Context, q db.Querier, table string, id any) (string, error) {
	return inUse(ctx, q, table, id, true, nil)
}

func inUse(ctx context.Context, q db.Querier, table string, id any, live bool, owned []string) (string, error) {
	rows, err := q.Query(ctx, `SELECT c.conrelid::regclass::text, a.attname::text FROM pg_constraint c
		JOIN pg_attribute a ON a.attrelid=c.conrelid AND a.attnum=c.conkey[1]
		WHERE c.contype='f' AND c.confrelid=$1::regclass AND c.conparentid=0 AND cardinality(c.conkey)=1 AND c.confdeltype IN ('a','r')
		ORDER BY 1, 2`, table)
	if err != nil {
		return "", err
	}
	cols, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (Column, error) {
		var c Column
		return c, r.Scan(&c.Table, &c.Column)
	})
	if err != nil {
		return "", err
	}
	for _, c := range Columns(table) {
		if c.Array || !slices.Contains(cols, c) {
			cols = append(cols, c)
		}
	}
	n := map[string]int{}
	var order []string
	for _, c := range cols {
		if slices.Contains(owned, c.Table) {
			continue
		}
		cond := c.Column + " = $1"
		if c.Array {
			cond = "$1 = ANY(" + c.Column + ")"
		}
		if live { // rows without a deleted_at column have no such key and count
			cond += " AND to_jsonb(t)->>'deleted_at' IS NULL AND coalesce(to_jsonb(t)->>'status','') <> 'deleted'"
		}
		var k int
		if err := q.QueryRow(ctx, `SELECT count(*) FROM (SELECT 1 FROM `+c.Table+` t WHERE `+cond+` LIMIT 1000) x`, id).Scan(&k); err != nil {
			return "", fmt.Errorf("in use %s.%s: %w", c.Table, c.Column, err)
		}
		if k == 0 {
			continue
		}
		label := labels[c.Table]
		switch {
		case c.Table == table && c.Column == "merged_into":
			label = "values merged into it"
		case c.Table == table:
			label = "entries under it"
		case label == "":
			label = strings.ReplaceAll(c.Table, "_", " ")
		}
		if n[label] == 0 {
			order = append(order, label)
		}
		n[label] += k
	}
	parts := make([]string, len(order))
	for i, l := range order {
		c := fmt.Sprint(n[l])
		if n[l] >= 1000 {
			c = "over 1000"
		}
		parts[i] = c + " " + l
	}
	return strings.Join(parts, ", "), nil
}

// ErrInUse refuses a delete, naming what uses the row and what to do instead.
func ErrInUse(uses, instead string) error {
	msg := "Still used by " + uses + "."
	if instead != "" {
		msg += " " + instead
	}
	return &httpx.APIError{Status: 409, Code: "in_use", Message: msg, Fields: map[string]string{"used_by": uses}}
}

// ErrBuiltIn refuses to delete what the app's own code reads.
var ErrBuiltIn = httpx.Err(409, "built_in", "The app itself needs this one. You can rename it, but not delete it.")
