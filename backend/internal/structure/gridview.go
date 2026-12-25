package structure

import (
	"encoding/json"
	"strings"

	"github.com/gofiber/fiber/v3"

	"app/internal/platform/history"
	"app/internal/platform/httpx"
)

// gridViewKeys are the layout keys a farmer sets on an existing grid. They describe the ground, not the
// plants, so they survive "delete all plants and start over".
var gridViewKeys = []string{"row1", "label_top", "label_bottom"}

type gridViewIn struct {
	Row1        *string `json:"row1" validate:"omitempty,oneof=top bottom"`
	LabelTop    *string `json:"label_top" validate:"omitempty,max=80"`
	LabelBottom *string `json:"label_bottom" validate:"omitempty,max=80"`
}

func row1Of(layout map[string]any) string {
	if layout["row1"] == "bottom" {
		return "bottom"
	}
	return "top"
}

// gridView (PATCH /v1/plots/:id/grid) sets which end row 1 is at and the texts above and below the grid.
// Moving row 1 to the other end keeps every plant where it stands on the ground (and on the screen): the rows
// are numbered from the other end, and the plant codes follow. Sending the end it already has changes nothing.
func (m *Module) gridView(c fiber.Ctx) error {
	id, err := idParam(c)
	if err != nil {
		return err
	}
	var in gridViewIn
	if err := httpx.Bind(c, &in); err != nil {
		return err
	}
	org, by := httpx.OrgID(c), httpx.UserID(c)
	tx, err := m.d.DB.Begin(c)
	if err != nil {
		return err
	}
	defer tx.Rollback(c)
	p, err := m.loadPlot(c, tx, id, false, true)
	if err != nil {
		return err
	}
	layout := p.Layout
	if layout == nil {
		layout = map[string]any{}
	}
	diff := map[string]any{}
	for k, v := range map[string]*string{"label_top": in.LabelTop, "label_bottom": in.LabelBottom} {
		if v != nil {
			layout[k] = strings.TrimSpace(*v)
			diff[k] = layout[k]
		}
	}
	if in.Row1 != nil && *in.Row1 != row1Of(layout) {
		var rows int
		if err := tx.QueryRow(c, `SELECT coalesce(max(row_no), 0) FROM plants WHERE plot_id=$1 AND deleted_at IS NULL`, id).Scan(&rows); err != nil {
			return err
		}
		if n, ok := layout["rows"].(float64); ok && int(n) > rows { // rows without a plant at the far end count too
			rows = int(n)
		}
		// Two steps: positions are unique, so the rows first move out of the way. History rows (removed) move along.
		if _, err := tx.Exec(c, `UPDATE plants SET row_no = row_no + 1000000 WHERE plot_id=$1 AND deleted_at IS NULL`, id); err != nil {
			return err
		}
		if _, err := tx.Exec(c, `WITH len AS (SELECT row_no, max(pos_no) AS n FROM plants WHERE plot_id=$1 AND deleted_at IS NULL GROUP BY row_no)
			UPDATE plants p SET row_no = $2::int + 1000001 - p.row_no, version = version + 1, updated_by = $4,
				code = plant_code(regexp_replace(p.code, '-R[0-9]+-[0-9]+$', ''), $2::int + 1000001 - p.row_no, p.pos_no, len.n, $3)
			FROM len WHERE len.row_no = p.row_no AND p.plot_id=$1 AND p.deleted_at IS NULL`,
			id, rows, layout["numbering"] == "snake", by); err != nil {
			return err
		}
		if l, ok := layout["row_lengths"].([]any); ok {
			for i, j := 0, len(l)-1; i < j; i, j = i+1, j-1 {
				l[i], l[j] = l[j], l[i]
			}
		}
		layout["row1"] = *in.Row1
		diff["row1"] = *in.Row1
	}
	if len(diff) > 0 {
		lj, err := json.Marshal(layout)
		if err != nil {
			return err
		}
		if _, err := tx.Exec(c, `UPDATE plots SET layout=$2, plants_version=plants_version+1, version=version+1, updated_by=$3 WHERE id=$1`, id, lj, by); err != nil {
			return err
		}
		if err := history.Record(c, tx, history.Entry{OrgID: org, Entity: "plots", EntityID: id, Op: "update", By: by, Diff: diff}); err != nil {
			return err
		}
	}
	if err := tx.Commit(c); err != nil {
		return err
	}
	return c.JSON(fiber.Map{"plot_id": id, "layout": layout})
}
