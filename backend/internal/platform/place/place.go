// Package place resolves "where on the farm" (farm → block → field → plot) for any module: callers send the ids they
// have, the most specific one wins and its ancestors come from the database, so a stored place never contradicts itself.
package place

import (
	"context"
	"errors"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"app/internal/platform/db"
	"app/internal/platform/listquery"
)

// Place is a resolved place; the levels below the most specific one are nil.
type Place struct {
	Farm               uuid.UUID
	Block, Field, Plot *uuid.UUID
}

// ErrNotFound: the place does not exist in the org (or is deleted). Key names the offending request field.
type ErrNotFound struct{ Key string }

func (e ErrNotFound) Error() string { return "place not found: " + e.Key }

// Resolve returns the place of the most specific id given, or nil when all are nil.
func Resolve(ctx context.Context, q db.Querier, org uuid.UUID, block, field, plot *uuid.UUID) (*Place, error) {
	var p Place
	var err error
	key := ""
	switch {
	case plot != nil:
		key = "plot_id"
		err = q.QueryRow(ctx, `SELECT farm_id, block_id, field_id, id FROM plots WHERE id=$1 AND org_id=$2 AND deleted_at IS NULL`,
			*plot, org).Scan(&p.Farm, &p.Block, &p.Field, &p.Plot)
	case field != nil:
		key = "field_id"
		err = q.QueryRow(ctx, `SELECT farm_id, block_id, id FROM fields WHERE id=$1 AND org_id=$2 AND deleted_at IS NULL`,
			*field, org).Scan(&p.Farm, &p.Block, &p.Field)
	case block != nil:
		key = "block_id"
		err = q.QueryRow(ctx, `SELECT farm_id, id FROM blocks WHERE id=$1 AND org_id=$2 AND deleted_at IS NULL`,
			*block, org).Scan(&p.Farm, &p.Block)
	default:
		return nil, nil
	}
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrNotFound{key}
	}
	if err != nil {
		return nil, err
	}
	return &p, nil
}

// TargetFilters are the list filters of rows placed through target_type/target_id (meters t, devices t, lab_tests t):
// block/field/plot match whatever the target stands in (migration 0041, target_place).
func TargetFilters(f map[string]listquery.Field) map[string]listquery.Field {
	for _, k := range []string{"block_id", "field_id", "plot_id"} {
		f[k] = listquery.Field{Column: "(SELECT p." + k + " FROM target_place(t.target_type, t.target_id) p)", Type: listquery.UUID}
	}
	return f
}
