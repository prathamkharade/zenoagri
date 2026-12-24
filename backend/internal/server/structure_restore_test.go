package server

import (
	"context"
	"net/http"
	"testing"

	"github.com/stretchr/testify/require"
)

// Undo of a delete brings back exactly what that delete removed; a plot's plant grid can be cleared and made again.
func TestStructureRestore(t *testing.T) {
	app, d := setup(t)
	ctx := context.Background()
	admin := adminLogin(t, app, "rootadmin", "admin-password-123", createTestAdmin(t, d, "rootadmin", "admin-password-123"))
	var state, well string
	require.NoError(t, d.DB.QueryRow(ctx, `SELECT id::text FROM regions WHERE code='IN-MH'`).Scan(&state))
	require.NoError(t, d.DB.QueryRow(ctx, `SELECT id::text FROM lookup_values WHERE list_key='feature_type' AND code='well'`).Scan(&well))
	enrol := func(code string) string {
		st, out := call(t, app, "POST", "/v1/admin/orgs", admin, map[string]any{
			"code": code, "name": "Farm " + code, "country_code": "IN", "region_id": state,
			"owner": map[string]any{"name": "Owner", "login": "own"}, "age_confirmed": true})
		require.Equal(t, http.StatusCreated, st, out)
		o := out["owner"].(map[string]any)
		return signInFirstTime(t, app, o["username"].(string), o["temporary_password"].(string))
	}
	a, b := enrol("undofarm"), enrol("otherundo")
	do := func(want int, method, path string, body map[string]any) map[string]any {
		t.Helper()
		st, out := call(t, app, method, path, a, body)
		require.Equal(t, want, st, out)
		return out
	}
	mk := func(table string, body map[string]any) string {
		t.Helper()
		return do(http.StatusCreated, "POST", "/v1/"+table, body)["id"].(string)
	}
	farm := mk("farms", map[string]any{"name": "Home", "total_area_m2": 8000})
	block := mk("blocks", map[string]any{"farm_id": farm, "name": "F"})
	field := mk("fields", map[string]any{"block_id": block, "name": "F1"})
	plot := mk("plots", map[string]any{"field_id": field, "name": "P1"})
	old := mk("plots", map[string]any{"field_id": field, "name": "Mistake"})
	feat := mk("features", map[string]any{"farm_id": farm, "block_id": block, "name": "Well", "type": well, "shape": [][]float64{{10, 10}}})
	do(http.StatusCreated, "POST", "/v1/plots/"+plot+"/grid", map[string]any{"rows": 2, "per_row": 3})

	do(http.StatusNotFound, "POST", "/v1/blocks/"+block+"/restore", nil) // not deleted
	do(http.StatusNoContent, "DELETE", "/v1/plots/"+old, nil)
	do(http.StatusNoContent, "DELETE", "/v1/blocks/"+block, nil)
	out := do(http.StatusConflict, "POST", "/v1/fields/"+field+"/restore", nil)
	require.Equal(t, "parent_deleted", errCode(out))
	st, _ := call(t, app, "POST", "/v1/blocks/"+block+"/restore", b, nil)
	require.Equal(t, http.StatusNotFound, st, "another org")
	do(http.StatusOK, "POST", "/v1/blocks/"+block+"/restore", nil)
	lay := do(http.StatusOK, "GET", "/v1/farms/"+farm+"/layout", nil)
	require.Len(t, lay["fields"], 1)
	require.Len(t, lay["features"], 1)
	require.Len(t, lay["plots"], 1, "the plot deleted earlier stays deleted")
	require.Len(t, do(http.StatusOK, "GET", "/v1/plots/"+plot+"/plants", nil)["ids"], 6)

	for _, p := range []string{"plots/" + plot, "fields/" + field, "features/" + feat, "farms/" + farm} {
		do(http.StatusNoContent, "DELETE", "/v1/"+p, nil)
		do(http.StatusOK, "POST", "/v1/"+p+"/restore", nil)
	}

	// a restore may not take the org over its plan (free: 5 acres)
	do(http.StatusNoContent, "DELETE", "/v1/farms/"+farm, nil)
	second := mk("farms", map[string]any{"name": "Second", "total_area_m2": 18000})
	require.Equal(t, "plan_limit_reached", errCode(do(http.StatusUnprocessableEntity, "POST", "/v1/farms/"+farm+"/restore", nil)))
	do(http.StatusNoContent, "DELETE", "/v1/farms/"+second, nil)
	do(http.StatusOK, "POST", "/v1/farms/"+farm+"/restore", nil)

	// a well dragged to another block (link in the layout document) is deleted with that one, not with the old one
	b2 := mk("blocks", map[string]any{"farm_id": farm, "name": "G"})
	link := func(want int, l map[string]any) {
		t.Helper()
		lv := do(http.StatusOK, "GET", "/v1/farms/"+farm+"/layout", nil)["farm"].(map[string]any)["layout_version"]
		do(want, "PUT", "/v1/farms/"+farm+"/layout", map[string]any{"layout_version": lv,
			"items": []map[string]any{{"kind": "features", "id": feat, "shape": [][]float64{{600, 10}}, "link": l}}})
	}
	link(http.StatusUnprocessableEntity, map[string]any{"block_id": b2, "field_id": field}) // field of another block
	link(http.StatusUnprocessableEntity, map[string]any{"block_id": farm, "field_id": nil})
	link(http.StatusOK, map[string]any{"block_id": b2, "field_id": nil})
	require.Equal(t, b2, do(http.StatusOK, "GET", "/v1/features/"+feat, nil)["block_id"])
	do(http.StatusNoContent, "DELETE", "/v1/blocks/"+block, nil)
	do(http.StatusOK, "GET", "/v1/features/"+feat, nil)
	do(http.StatusNoContent, "DELETE", "/v1/blocks/"+b2, nil)
	do(http.StatusNotFound, "GET", "/v1/features/"+feat, nil)
	do(http.StatusOK, "POST", "/v1/blocks/"+block+"/restore", nil)

	// wrong rows × plants: clear and create again
	st, _ = call(t, app, "DELETE", "/v1/plots/"+plot+"/grid", b, nil)
	require.Equal(t, http.StatusNotFound, st)
	do(http.StatusNoContent, "DELETE", "/v1/plots/"+plot+"/grid", nil)
	require.Empty(t, do(http.StatusOK, "GET", "/v1/plots/"+plot+"/plants", nil)["ids"])
	do(http.StatusCreated, "POST", "/v1/plots/"+plot+"/grid", map[string]any{"rows": 1, "per_row": 4})
	require.Len(t, do(http.StatusOK, "GET", "/v1/plots/"+plot+"/plants", nil)["ids"], 4)
}
