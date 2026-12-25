package server

// 0042: plant grid row numbers and side texts, planting in gaps, plant codes past row 99; correcting stock
// entries (edit, delete, transfer legs, books), item unit change and delete with write-off.

import (
	"context"
	"net/http"
	"testing"

	"github.com/stretchr/testify/require"
)

func TestGridAndStoreEdits(t *testing.T) {
	app, d := setup(t)
	ctx := context.Background()
	admin := adminLogin(t, app, "gsadmin", "admin-password-123", createTestAdmin(t, d, "gsadmin", "admin-password-123"))
	var state string
	require.NoError(t, d.DB.QueryRow(ctx, `SELECT id::text FROM regions WHERE code='IN-MH'`).Scan(&state))
	enrol := func(code string) string {
		st, out := call(t, app, "POST", "/v1/admin/orgs", admin, map[string]any{"code": code, "name": "Farm " + code, "country_code": "IN",
			"region_id": state, "owner": map[string]any{"name": "Owner", "login": "own"}, "age_confirmed": true})
		require.Equal(t, http.StatusCreated, st, out)
		o := out["owner"].(map[string]any)
		return signInFirstTime(t, app, o["username"].(string), o["temporary_password"].(string))
	}
	a, b := enrol("gridstore"), enrol("gsrival")
	req := func(tok, method, path string, body map[string]any, want int) map[string]any {
		t.Helper()
		st, out := call(t, app, method, path, tok, body)
		require.Equal(t, want, st, "%s %s: %v", method, path, out)
		return out
	}
	field := func(out map[string]any, k string) any {
		return out["error"].(map[string]any)["fields"].(map[string]any)[k]
	}

	// ================================================================ plant grid
	farm := req(a, "POST", "/v1/farms", map[string]any{"name": "Home"}, 201)
	block := req(a, "POST", "/v1/blocks", map[string]any{"farm_id": farm["id"], "name": "B", "code": "B"}, 201)
	fld := req(a, "POST", "/v1/fields", map[string]any{"block_id": block["id"], "name": "F", "code": "F"}, 201)
	plot := req(a, "POST", "/v1/plots", map[string]any{"field_id": fld["id"], "name": "P", "code": "P"}, 201)
	base := "/v1/plots/" + plot["id"].(string)
	req(a, "POST", base+"/grid", map[string]any{"rows": 4, "per_row": 3, "row_lengths": []int{3, 3, 3, 0}, "numbering": "snake"}, 201)
	type cell struct{ row, pos, kind float64 }
	grid := func() (map[string]cell, map[string]any, []string) {
		p := req(a, "GET", base+"/plants", nil, 200)
		out, ids := map[string]cell{}, []string{}
		for i, id := range p["ids"].([]any) {
			ids = append(ids, id.(string))
			out[id.(string)] = cell{p["row"].([]any)[i].(float64), p["pos"].([]any)[i].(float64), p["kind"].([]any)[i].(float64)}
		}
		return out, p["layout"].(map[string]any), ids
	}
	code := func(id string) string {
		return req(a, "GET", "/v1/plants/"+id, nil, 200)["plant"].(map[string]any)["code"].(string)
	}
	before, layout, ids := grid()
	require.NotContains(t, layout, "row1", "an old grid has nothing saved: row 1 is at the top")
	require.Equal(t, "B-F-P-R02-003", code(ids[3]), "snake: row 2 counts from the other end")

	// a gap is planted again; the other selected plants are left alone
	req(a, "POST", base+"/plants/bulk", map[string]any{"ids": ids[:1], "action": "vacant"}, 200)
	out := req(a, "POST", base+"/plants/bulk", map[string]any{"ids": ids[:3], "action": "plant"}, 200)
	require.Equal(t, 1.0, out["changed"])
	after, _, ids2 := grid()
	require.Len(t, after, 9)
	require.NotContains(t, after, ids[0], "a new plant, not the old one")
	require.Equal(t, ids[1:], ids2[1:])
	require.Equal(t, 0.0, after[ids2[0]].kind)
	require.Len(t, req(a, "GET", "/v1/plants/"+ids2[0], nil, 200)["previous"], 1, "the old plant's history is linked")

	// texts, then row 1 at the bottom: every plant stays in place, numbers and codes count from the other end
	req(b, "PATCH", base+"/grid", map[string]any{"label_top": "x"}, 404)
	req(a, "PATCH", base+"/grid", map[string]any{"row1": "left"}, 422)
	req(a, "PATCH", base+"/grid", map[string]any{"label_top": "  Near bandh ", "label_bottom": "Near another field"}, 200)
	for range 2 { // the second time changes nothing
		req(a, "PATCH", base+"/grid", map[string]any{"row1": "bottom"}, 200)
		now, l, _ := grid()
		require.Equal(t, "bottom", l["row1"])
		require.Equal(t, "Near bandh", l["label_top"])
		require.Equal(t, []any{0.0, 3.0, 3.0, 3.0}, l["row_lengths"])
		for id, c := range now {
			require.Equal(t, 5-after[id].row, c.row, "4 rows, counted from the other end")
			require.Equal(t, after[id].pos, c.pos)
		}
	}
	require.Equal(t, "B-F-P-R03-001", code(ids[3]))
	require.Equal(t, "B-F-P-R04-002", code(ids[1]), "pos 2 of 3")
	req(a, "PATCH", base+"/grid", map[string]any{"row1": "top"}, 200)
	back, _, _ := grid()
	require.Equal(t, before[ids[5]], back[ids[5]])
	require.Equal(t, "B-F-P-R02-003", code(ids[3]))

	// the texts survive "delete all plants and start over"; codes past row 99 are whole
	req(a, "DELETE", base+"/grid", nil, 204)
	req(a, "POST", base+"/grid", map[string]any{"rows": 101, "per_row": 2}, 201)
	_, layout, ids = grid()
	require.Equal(t, "Near bandh", layout["label_top"])
	require.Equal(t, "B-F-P-R100-001", code(ids[198]))

	// ================================================================ stock entries
	var cat string
	require.NoError(t, d.DB.QueryRow(ctx, `SELECT id::text FROM lookup_values WHERE list_key='item_category' AND code='fertilizer'`).Scan(&cat))
	item := func(name, unit string) string {
		return req(a, "POST", "/v1/items", map[string]any{"name": name, "category": cat, "unit": unit}, 201)["id"].(string)
	}
	move := func(body map[string]any) { t.Helper(); req(a, "POST", "/v1/stock-moves", body, 201) }
	moves := func(it, kind string) []map[string]any {
		out := []map[string]any{}
		for _, x := range req(a, "GET", "/v1/stock-moves?filter[item_id]="+it+"&filter[kind]="+kind, nil, 200)["items"].([]any) {
			out = append(out, x.(map[string]any))
		}
		return out
	}
	bal := func(it string) float64 { return req(a, "GET", "/v1/items/"+it, nil, 200)["balance"].(float64) }
	stockBooks := func() float64 { // what the books say the store is worth
		var v float64
		require.NoError(t, d.DB.QueryRow(ctx, `SELECT coalesce(sum(jl.debit-jl.credit),0)::float8 FROM journal_lines jl JOIN accounts ac ON ac.id=jl.account_id
			WHERE ac.id = ledger_acct(jl.org_id, 'stock') AND jl.org_id=(SELECT id FROM orgs WHERE code='gridstore')`).Scan(&v))
		return v
	}
	urea := item("Urea", "kg")
	move(map[string]any{"item_id": urea, "kind": "purchase_in", "qty": 10, "unit_cost": 5, "date": "2026-01-01"})
	move(map[string]any{"item_id": urea, "kind": "purchase_in", "qty": 10, "unit_cost": 20, "date": "2026-01-02"})
	move(map[string]any{"item_id": urea, "kind": "issue", "qty": 15, "date": "2026-01-03"})
	iss := moves(urea, "issue")[0]
	require.InDelta(t, 150.0/15, iss["unit_cost"], 1e-6)
	issue := "/v1/stock-moves/" + iss["id"].(string)
	req(b, "PATCH", issue, map[string]any{"qty": 1, "version": 1}, 404)
	req(b, "DELETE", issue, nil, 404)
	req(a, "PATCH", issue, map[string]any{"qty": 1}, 422)
	req(a, "PATCH", issue, map[string]any{"qty": -5, "version": 1}, 422)
	req(a, "PATCH", issue, map[string]any{"qty": 5, "unit": "l", "version": 1}, 422)
	req(a, "PATCH", issue, map[string]any{"kind": "transfer", "version": 1}, 422)
	out = req(a, "PATCH", issue, map[string]any{"qty": 5000, "unit": "g", "date": "2026-01-04", "notes": "typo", "version": 1}, 200)
	require.Equal(t, 15.0, out["balance"])
	iss = moves(urea, "issue")[0]
	require.Equal(t, 5.0, iss["unit_cost"], "5 kg come from the first bag")
	require.Equal(t, "2026-01-04", iss["date"])
	require.Equal(t, 5000.0, iss["entered_qty"])
	require.Equal(t, 225.0, stockBooks(), "50 + 200 − 25")
	req(a, "PATCH", issue, map[string]any{"qty": 6, "version": 1}, 409)
	out = req(a, "PATCH", issue, map[string]any{"kind": "return", "version": 2}, 200) // entered the wrong way round
	require.Equal(t, 25.0, out["balance"])
	out = req(a, "DELETE", issue, nil, 200)
	require.Equal(t, 20.0, out["balance"])
	require.Equal(t, 250.0, stockBooks(), "the deleted entry is reversed in the books")
	req(a, "DELETE", issue, nil, 404)

	// a transfer changes and goes with both legs
	shedType := ""
	require.NoError(t, d.DB.QueryRow(ctx, `SELECT id::text FROM lookup_values WHERE list_key='feature_type' LIMIT 1`).Scan(&shedType))
	s1 := req(a, "POST", "/v1/features", map[string]any{"farm_id": farm["id"], "name": "Shed 1", "type": shedType}, 201)["id"]
	s2 := req(a, "POST", "/v1/features", map[string]any{"farm_id": farm["id"], "name": "Shed 2", "type": shedType}, 201)["id"]
	move(map[string]any{"item_id": urea, "kind": "transfer", "qty": 8, "to_store_id": s1})
	in := moves(urea, "transfer")[0]
	if in["qty"].(float64) < 0 {
		in = moves(urea, "transfer")[1]
	}
	leg := "/v1/stock-moves/" + in["id"].(string)
	require.Nil(t, in["other_store_id"])
	require.Equal(t, "over_balance", field(req(a, "PATCH", leg, map[string]any{"qty": 21, "version": 1}, 422), "qty"))
	req(a, "PATCH", leg, map[string]any{"qty": 12, "to_store_id": s2, "version": 1}, 200)
	stores := map[any]any{}
	for _, s := range req(a, "GET", "/v1/items/"+urea, nil, 200)["stores"].([]any) {
		stores[s.(map[string]any)["store_id"]] = s.(map[string]any)["balance"]
	}
	require.Equal(t, map[any]any{nil: 8.0, s2: 12.0}, stores)
	req(a, "DELETE", leg, nil, 200)
	require.Empty(t, moves(urea, "transfer"))
	require.Equal(t, 20.0, bal(urea))

	// an entry made by a purchase changes only through it; its item keeps the unit
	dap := item("DAP", "kg")
	po := req(a, "POST", "/v1/purchases", map[string]any{"submit": true, "lines": []any{map[string]any{"item_id": dap, "qty": 3, "price": 10}}}, 201)
	req(a, "POST", "/v1/purchases/"+po["id"].(string)+"/receive", map[string]any{}, 200)
	linked := "/v1/stock-moves/" + moves(dap, "purchase_in")[0]["id"].(string)
	require.Equal(t, "entry_linked", errCode(req(a, "PATCH", linked, map[string]any{"qty": 1, "version": 1}, 409)))
	require.Equal(t, "entry_linked", errCode(req(a, "DELETE", linked, nil, 409)))
	require.Equal(t, "unit_in_use", errCode(req(a, "PATCH", "/v1/items/"+dap, map[string]any{"unit": "g", "version": 1}, 422)))
	req(a, "PATCH", "/v1/items/"+dap, map[string]any{"name": "DAP 18-46", "unit": "kg", "version": 1}, 200)

	// ================================================================ items: wrong unit, delete
	oil := item("Neem oil", "kg")
	move(map[string]any{"item_id": oil, "kind": "purchase_in", "qty": 50, "unit_cost": 2})
	move(map[string]any{"item_id": oil, "kind": "purchase_in", "qty": 1, "unit": "quintal", "unit_cost": 3})
	out = req(a, "PATCH", "/v1/items/"+oil, map[string]any{"unit": "g", "version": 1}, 200)
	require.Equal(t, 100050.0, out["balance"], "50 stays 50, 1 quintal is 100 000 g")
	for _, x := range moves(oil, "purchase_in") {
		if x["entered_unit"] != nil {
			require.InDelta(t, 0.003, x["unit_cost"], 1e-9, "the same money for the same quintal")
		}
	}
	require.Equal(t, 250.0+30+100+300, stockBooks())
	req(a, "DELETE", "/v1/items/"+oil, nil, 409)
	req(b, "DELETE", "/v1/items/"+oil+"?write_off=true", nil, 404)
	req(a, "DELETE", "/v1/items/"+oil+"?write_off=true", nil, 204)
	req(a, "GET", "/v1/items/"+oil, nil, 404)
	var left float64
	require.NoError(t, d.DB.QueryRow(ctx, `SELECT sum(qty)::float8 FROM stock_moves WHERE item_id=$1`, oil).Scan(&left))
	require.Zero(t, left)
	require.InDelta(t, 280.0, stockBooks(), 0.01)
}
