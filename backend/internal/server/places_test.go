package server

import (
	"context"
	"encoding/json"
	"net/http"
	"net/url"
	"os"
	"strings"
	"testing"

	"github.com/gofiber/fiber/v3"
	"github.com/google/uuid"
	"github.com/stretchr/testify/require"

	"app/internal/platform/kit"
)

// Every sort, filter and search the app's lists send (testdata/app_lists.json, which frontend/test/list_tools_test.dart
// compares with the app's own queries) is accepted by its endpoint. More › Vendors & parties once asked for a sort the
// list did not have and showed only an error.
func TestAppLists(t *testing.T) {
	app, d := setup(t)
	tok := placesOwner(t, app, d, "applists")
	raw, err := os.ReadFile("testdata/app_lists.json")
	require.NoError(t, err)
	var lists map[string]struct {
		Sort    string            `json:"sort"`
		Filters map[string]string `json:"filters"`
		Search  bool              `json:"search"`
	}
	require.NoError(t, json.Unmarshal(raw, &lists))
	for path, l := range lists {
		var queries []url.Values
		for k, v := range l.Filters {
			key := "filter[" + k + "]"
			switch v {
			case "uuid":
				queries = append(queries, url.Values{key: {uuid.NewString()}})
			case "range":
				queries = append(queries, url.Values{key + "[gte]": {"2026-01-01"}, key + "[lte]": {"2026-12-31"}})
			case "instant":
				queries = append(queries, url.Values{key + "[gte]": {"2026-01-01T00:00:00.000Z"}, key + "[lt]": {"2027-01-01T00:00:00.000Z"}})
			case "place":
				for _, p := range []string{"farm_id", "block_id", "field_id", "plot_id"} {
					queries = append(queries, url.Values{"filter[" + p + "]": {uuid.NewString()}})
				}
			default:
				queries = append(queries, url.Values{key: {v}})
			}
		}
		queries = append(queries, url.Values{})
		if l.Search {
			queries = append(queries, url.Values{"q": {"50% a_b"}, "sort": {"relevance"}})
		}
		for _, q := range queries {
			if l.Sort != "" && q.Get("sort") == "" {
				q.Set("sort", l.Sort)
			}
			st, out := call(t, app, "GET", path+"?"+q.Encode(), tok, nil)
			require.Equal(t, http.StatusOK, st, "%s?%s: %v", path, q.Encode(), out)
		}
	}
}

// Machines, meters, sensors, lab tests, irrigation and records know their exact place; a fitted meter follows its machine.
func TestPlaces(t *testing.T) {
	app, d := setup(t)
	ctx := context.Background()
	a, b := placesOwner(t, app, d, "placefarm"), placesOwner(t, app, d, "placerival")
	do := func(want int, method, path string, body map[string]any) map[string]any {
		t.Helper()
		st, out := call(t, app, method, path, a, body)
		require.Equal(t, want, st, out)
		return out
	}
	post := func(path string, body map[string]any) map[string]any {
		t.Helper()
		return do(http.StatusCreated, "POST", path, body)
	}
	refused := func(method, path, field string, body map[string]any) {
		t.Helper()
		out := do(http.StatusUnprocessableEntity, method, path, body)
		require.Contains(t, out["error"].(map[string]any)["fields"], field)
	}
	names := func(path string) string {
		t.Helper()
		var s []string
		for _, x := range do(http.StatusOK, "GET", path, nil)["items"].([]any) {
			s = append(s, x.(map[string]any)["name"].(string))
		}
		return strings.Join(s, ",")
	}
	lookup := func(list, code string) string {
		var id string
		require.NoError(t, d.DB.QueryRow(ctx, `SELECT id::text FROM lookup_values WHERE list_key=$1 AND code=$2`, list, code).Scan(&id))
		return id
	}
	id := func(x map[string]any) string { return x["id"].(string) }
	farm := id(post("/v1/farms", map[string]any{"name": "Home"}))
	block := id(post("/v1/blocks", map[string]any{"farm_id": farm, "name": "North"}))
	field := id(post("/v1/fields", map[string]any{"block_id": block, "name": "F1"}))
	field2 := id(post("/v1/fields", map[string]any{"block_id": block, "name": "F2"}))
	plot := id(post("/v1/plots", map[string]any{"field_id": field, "name": "P1"}))
	other := id(post("/v1/farms", map[string]any{"name": "Away"}))
	oblock := id(post("/v1/blocks", map[string]any{"farm_id": other, "name": "South"}))

	// ---- machines: the most specific place wins and brings its ancestors; the farm follows
	typ := lookup("asset_type", "pump")
	pump := post("/v1/assets", map[string]any{"type": typ, "name": "Drip pump", "plot_id": plot})
	require.Equal(t, "Home › North › F1 › P1", pump["place_name"])
	require.Equal(t, []any{farm, block, field}, []any{pump["farm_id"], pump["block_id"], pump["field_id"]})
	post("/v1/assets", map[string]any{"type": lookup("asset_type", "tractor"), "name": "Tractor", "farm_id": farm})
	refused("POST", "/v1/assets", "block_id", map[string]any{"type": typ, "name": "X", "farm_id": other, "block_id": block})
	refused("POST", "/v1/assets", "block_id", map[string]any{"type": typ, "name": "X", "farm_id": farm, "block_id": uuid.NewString()})
	st, out := call(t, app, "POST", "/v1/assets", b, map[string]any{"type": typ, "name": "X", "field_id": field})
	require.Equal(t, http.StatusUnprocessableEntity, st, out)
	require.Equal(t, "Drip pump,Tractor", names("/v1/assets?filter[farm_id]="+farm+"&sort=name"))
	for k, v := range map[string]string{"block_id": block, "field_id": field, "plot_id": plot, "type": typ} {
		require.Equal(t, "Drip pump", names("/v1/assets?filter["+k+"]="+v), k)
	}

	// ---- its meter and sensor stand where it stands; the repair task is raised there
	meter := post("/v1/meters", map[string]any{"kind": "electricity", "name": "Pump meter", "unit": "kWh", "target_type": "asset", "target_id": pump["id"]})
	require.Equal(t, []any{"Home › North › F1 › P1", "Drip pump", farm}, []any{meter["place_name"], meter["target_name"], meter["farm_id"]})
	level := post("/v1/meters", map[string]any{"kind": "soil_moisture", "name": "Soil", "unit": "%", "farm_id": farm, "target_type": "block", "target_id": block})
	require.Equal(t, "Home › North", level["place_name"])
	refused("POST", "/v1/meters", "target_id", map[string]any{"kind": "other", "name": "X", "unit": "x", "farm_id": other, "target_type": "block", "target_id": block})
	require.Equal(t, "Pump meter", names("/v1/meters?filter[field_id]="+field))
	require.Equal(t, "Pump meter,Soil", names("/v1/meters?filter[block_id]="+block))
	require.Equal(t, "Pump meter", names("/v1/meters?q=met+pump"), "every word, any order")
	bd := post("/v1/breakdowns", map[string]any{"asset_id": pump["id"], "description": "Seal", "create_task": true})
	require.Equal(t, pump["place_name"], bd["place_name"])
	require.Equal(t, plot, do(http.StatusOK, "GET", "/v1/activities/"+bd["activity_id"].(string), nil)["plot_id"])
	plan := post("/v1/maintenance-plans", map[string]any{"asset_id": pump["id"], "name": "Grease", "every_days": 7, "last_done_on": "2026-01-01"})
	require.Equal(t, field, do(http.StatusOK, "GET", "/v1/activities/"+plan["open_activity_id"].(string), nil)["field_id"])

	var model string
	require.NoError(t, d.DB.QueryRow(ctx, `SELECT id::text FROM sensor_models WHERE active ORDER BY code LIMIT 1`).Scan(&model))
	dev := post("/v1/devices", map[string]any{"model_id": model, "ext_id": "place0001", "name": "Probe", "farm_id": farm, "target_type": "field", "target_id": field2})
	require.Equal(t, "Home › North › F2", dev["place_name"])
	require.Equal(t, "Probe", names("/v1/devices?filter[field_id]="+field2+"&q=place0001"))
	refused("PATCH", "/v1/devices/"+id(dev), "target_id", map[string]any{"version": dev["version"], "farm_id": other, "target_type": "field", "target_id": field2})
	dev = do(http.StatusOK, "PATCH", "/v1/devices/"+id(dev), map[string]any{"version": dev["version"], "farm_id": other, "target_type": ""})
	require.Equal(t, []any{"Away", nil}, []any{dev["place_name"], dev["target_id"]})
	for _, m := range dev["meters"].([]any) {
		require.Equal(t, other, do(http.StatusOK, "GET", "/v1/meters/"+id(m.(map[string]any)), nil)["farm_id"], "its meters move too")
	}

	// ---- moving the pump to another farm takes the meter along; a farm alone means the whole farm
	pump = do(http.StatusOK, "GET", "/v1/assets/"+id(pump), nil)
	moved := do(http.StatusOK, "PATCH", "/v1/assets/"+id(pump), map[string]any{"version": pump["version"], "farm_id": other, "block_id": oblock, "field_id": nil, "plot_id": nil})
	require.Equal(t, "Away › South", moved["place_name"])
	meter = do(http.StatusOK, "GET", "/v1/meters/"+id(meter), nil)
	require.Equal(t, []any{"Away › South", other}, []any{meter["place_name"], meter["farm_id"]})
	moved = do(http.StatusOK, "PATCH", "/v1/assets/"+id(pump), map[string]any{"version": moved["version"], "farm_id": farm})
	require.Equal(t, []any{"Home", nil}, []any{moved["place_name"], moved["block_id"]})
	level = do(http.StatusOK, "PATCH", "/v1/meters/"+id(level), map[string]any{"version": level["version"], "target_type": "plot", "target_id": plot})
	require.Equal(t, "Home › North › F1 › P1", level["place_name"])

	// ---- lab test on a plot, irrigation of a block, records down to the plot
	require.Equal(t, "Home › North › F1 › P1", post("/v1/lab-tests", map[string]any{"kind": "soil", "target_type": "plot", "target_id": plot})["place_name"])
	require.Len(t, do(http.StatusOK, "GET", "/v1/lab-tests?filter[block_id]="+block+"&q=north", nil)["items"], 1)
	require.Equal(t, "Home › North", post("/v1/irrigation", map[string]any{"block_id": block, "qty": 500})["place_name"])
	require.Len(t, do(http.StatusOK, "GET", "/v1/irrigation?filter[block_id]="+block+"&q=NORTH", nil)["items"], 1)
	require.Empty(t, do(http.StatusOK, "GET", "/v1/irrigation?filter[field_id]="+field, nil)["items"])
	require.Empty(t, do(http.StatusOK, "GET", "/v1/irrigation?filter[done_at][lte]=2020-01-01", nil)["items"])
	inc := post("/v1/incidents", map[string]any{"kind": "theft", "description": "Pipe stolen", "plot_id": plot})
	require.Equal(t, []any{"Home › North › F1 › P1", farm, field}, []any{inc["place_name"], inc["farm_id"], inc["field_id"]})
	inc = do(http.StatusOK, "PATCH", "/v1/incidents/"+id(inc), map[string]any{"version": inc["version"], "farm_id": farm, "block_id": block, "field_id": nil, "plot_id": nil})
	require.Equal(t, "Home › North", inc["place_name"])
	inc = do(http.StatusOK, "PATCH", "/v1/incidents/"+id(inc), map[string]any{"version": inc["version"], "description": "Two pipes stolen"})
	require.Equal(t, "Home › North", inc["place_name"], "an edit of something else keeps the place")
	require.Len(t, do(http.StatusOK, "GET", "/v1/incidents?filter[block_id]="+block+"&q=stolen+two", nil)["items"], 1)
	require.Equal(t, "Home › North › F1", post("/v1/ecology-records", map[string]any{"kind": "beehive", "field_id": field})["place_name"])
	post("/v1/waste-records", map[string]any{"stream": firstLookup(t, app, a, "waste_stream"), "method": firstLookup(t, app, a, "waste_method"), "qty": 5, "unit": "kg", "plot_id": plot})
	require.Len(t, do(http.StatusOK, "GET", "/v1/waste-records?filter[plot_id]="+plot, nil)["items"], 1)

	// ---- a deleted place is no longer named; Undo names it again
	level2 := "/v1/meters/" + id(level)
	do(http.StatusNoContent, "DELETE", "/v1/plots/"+plot, nil)
	require.Equal(t, "Home › North › F1", do(http.StatusOK, "GET", level2, nil)["place_name"])
	do(http.StatusOK, "POST", "/v1/plots/"+plot+"/restore", nil)
	require.Equal(t, "Home › North › F1 › P1", do(http.StatusOK, "GET", level2, nil)["place_name"])
}

func placesOwner(t *testing.T, app *fiber.App, d *kit.Deps, code string) string {
	t.Helper()
	ctx := context.Background()
	var state, admin string
	require.NoError(t, d.DB.QueryRow(ctx, `SELECT id::text FROM regions WHERE code='IN-MH'`).Scan(&state))
	name := "adm" + code
	admin = adminLogin(t, app, name, "admin-password-123", createTestAdmin(t, d, name, "admin-password-123"))
	st, out := call(t, app, "POST", "/v1/admin/orgs", admin, map[string]any{
		"code": code, "name": "Farm " + code, "country_code": "IN", "region_id": state,
		"owner": map[string]any{"name": "Owner", "login": "own"}, "age_confirmed": true})
	require.Equal(t, http.StatusCreated, st, out)
	var org string
	require.NoError(t, d.DB.QueryRow(ctx, `UPDATE orgs SET modules_on = '{livestock}', plan_id = (SELECT id FROM plans WHERE code='large') WHERE code=$1 RETURNING id::text`, code).Scan(&org))
	o := out["owner"].(map[string]any)
	return signInFirstTime(t, app, o["username"].(string), o["temporary_password"].(string))
}

func firstLookup(t *testing.T, app *fiber.App, tok, list string) string {
	t.Helper()
	st, out := call(t, app, "GET", "/v1/ref/lookups/"+list, tok, nil)
	require.Equal(t, http.StatusOK, st, out)
	return out["items"].([]any)[0].(map[string]any)["id"].(string)
}
