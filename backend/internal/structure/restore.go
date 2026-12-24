package structure

import (
	"encoding/json"
	"errors"
	"time"

	"github.com/gofiber/fiber/v3"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"app/internal/platform/history"
	"app/internal/platform/httpx"
	"app/internal/platform/perm"
)

// restore undoes a delete: the row and everything that was deleted together with it. delete stamps the whole
// cascade with one transaction's now(), so rows deleted earlier on their own keep their tombstone.
func (m *Module) restore(e *entity) fiber.Handler {
	return func(c fiber.Ctx) error {
		id, err := idParam(c)
		if err != nil {
			return err
		}
		org, by := httpx.OrgID(c), httpx.UserID(c)
		tx, err := m.d.DB.Begin(c)
		if err != nil {
			return err
		}
		defer tx.Rollback(c)
		sc, sargs := scopeWhere(perm.FromCtx(c), e.table, false, 3)
		var at time.Time
		var row json.RawMessage
		err = tx.QueryRow(c, `SELECT t.deleted_at, to_jsonb(t) FROM `+e.table+` t WHERE t.id=$1 AND t.org_id=$2
			AND t.deleted_at IS NOT NULL AND `+sc+` FOR UPDATE OF t`, append([]any{id, org}, sargs...)...).Scan(&at, &row)
		if errors.Is(err, pgx.ErrNoRows) {
			return httpx.ErrNotFound
		}
		if err != nil {
			return err
		}
		// Every place above it must still exist (a plot cannot come back into a deleted field).
		var up struct {
			FarmID  *uuid.UUID `json:"farm_id"`
			BlockID *uuid.UUID `json:"block_id"`
			FieldID *uuid.UUID `json:"field_id"`
			PlotID  *uuid.UUID `json:"plot_id"`
			Area    *float64   `json:"total_area_m2"`
		}
		if err := json.Unmarshal(row, &up); err != nil {
			return err
		}
		for _, p := range []struct {
			table string
			id    *uuid.UUID
		}{{"farms", up.FarmID}, {"blocks", up.BlockID}, {"fields", up.FieldID}, {"plots", up.PlotID}} {
			if p.id == nil {
				continue
			}
			var live bool
			if err := tx.QueryRow(c, `SELECT EXISTS(SELECT 1 FROM `+p.table+` WHERE id=$1 AND org_id=$2 AND deleted_at IS NULL)`, *p.id, org).Scan(&live); err != nil {
				return err
			}
			if !live {
				return httpx.Err(409, "parent_deleted", "The place this belonged to is deleted. Restore that first.")
			}
		}
		if e.table == "farms" && up.Area != nil {
			if err := checkArea(c, tx, org, id, *up.Area); err != nil {
				return err
			}
		}
		if _, err := tx.Exec(c, `UPDATE `+e.table+` SET deleted_at=NULL, updated_by=$3, version=version+1 WHERE id=$1 AND org_id=$2`, id, org, by); err != nil {
			return err
		}
		for _, ch := range e.children {
			if _, err := tx.Exec(c, `UPDATE `+ch+` SET deleted_at=NULL, updated_by=$3, version=version+1
				WHERE `+childCol[e.table]+`=$1 AND org_id=$2 AND deleted_at=$4`, id, org, by, at); err != nil {
				return err
			}
		}
		if e.table != "features" {
			if err := checkPlants(c, tx, org, 0); err != nil { // the plan may have filled up since
				return err
			}
			col := "id"
			if e.table != "plots" {
				col = childCol[e.table]
			}
			if _, err := tx.Exec(c, `UPDATE plots SET plants_version=plants_version+1 WHERE org_id=$2 AND `+col+`=$1`, id, org); err != nil {
				return err
			}
		}
		if err := history.Record(c, tx, history.Entry{OrgID: org, Entity: e.table, EntityID: id, Op: "update", By: by,
			Diff: map[string]any{"restored": true}}); err != nil {
			return err
		}
		j, err := m.fetch(c, tx, e.table, id, true)
		if err != nil {
			return err
		}
		if err := tx.Commit(c); err != nil {
			return err
		}
		c.Set(fiber.HeaderContentType, fiber.MIMEApplicationJSON)
		return c.Send(j)
	}
}

// clearGrid soft-deletes every plant of a plot, so a grid made with wrong numbers can be created again.
func (m *Module) clearGrid(c fiber.Ctx) error {
	id, err := idParam(c)
	if err != nil {
		return err
	}
	org, by := httpx.OrgID(c), httpx.UserID(c)
	tx, err := m.d.DB.Begin(c)
	if err != nil {
		return err
	}
	defer tx.Rollback(c)
	if _, err := m.loadPlot(c, tx, id, false, true); err != nil {
		return err
	}
	tag, err := tx.Exec(c, `UPDATE plants SET deleted_at=now(), updated_by=$3, version=version+1
		WHERE plot_id=$1 AND org_id=$2 AND deleted_at IS NULL`, id, org, by)
	if err != nil {
		return err
	}
	if _, err := tx.Exec(c, `UPDATE plots SET tracking='none', plants_version=plants_version+1, version=version+1, updated_by=$2 WHERE id=$1`, id, by); err != nil {
		return err
	}
	if err := history.Record(c, tx, history.Entry{OrgID: org, Entity: "plots", EntityID: id, Op: "update", By: by,
		Diff: map[string]any{"grid_cleared": tag.RowsAffected()}}); err != nil {
		return err
	}
	if err := tx.Commit(c); err != nil {
		return err
	}
	return c.SendStatus(204)
}
