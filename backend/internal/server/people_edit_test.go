package server

// Workers, members and their records can be corrected: a login is given to a worker, attendance and pay are edited and
// deleted with the books in step, nobody hands out more rights than their own, and a sale or harvest lot is corrected.

import (
	"context"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gofiber/fiber/v3"
	"github.com/google/uuid"
	"github.com/stretchr/testify/require"

	"app/internal/platform/perm"
)

func TestPeopleEdit(t *testing.T) {
	app, d := setup(t)
	ctx := context.Background()
	admin := adminLogin(t, app, "peadmin", "admin-password-123", createTestAdmin(t, d, "peadmin", "admin-password-123"))
	var state string
	require.NoError(t, d.DB.QueryRow(ctx, `SELECT id::text FROM regions WHERE code='IN-MH'`).Scan(&state))
	st, out := call(t, app, "POST", "/v1/admin/orgs", admin, map[string]any{"code": "peedit", "name": "Farm", "country_code": "IN",
		"region_id": state, "owner": map[string]any{"name": "Owner", "login": "own"}, "age_confirmed": true})
	require.Equal(t, http.StatusCreated, st, out)
	o := out["owner"].(map[string]any)
	a := signInFirstTime(t, app, o["username"].(string), o["temporary_password"].(string))
	_, err := d.DB.Exec(ctx, `UPDATE plans SET max_members=NULL`)
	require.NoError(t, err)

	req := func(tok, method, path string, body any, want int) map[string]any {
		t.Helper()
		st, out := call(t, app, method, path, tok, body)
		require.Equal(t, want, st, "%s %s: %v", method, path, out)
		return out
	}
	roles := map[string]map[string]any{}
	for _, r := range req(a, "GET", "/v1/org/roles", nil, 200)["items"].([]any) {
		roles[r.(map[string]any)["name"].(string)] = r.(map[string]any)
	}
	worker := func(name string) map[string]any {
		return req(a, "POST", "/v1/people", map[string]any{"name": name, "wage_type": "daily", "wage_rate": 400}, 201)
	}
	pid := func(p map[string]any) string { return p["id"].(string) }
	login := func(p map[string]any, user, role string) (map[string]any, string) {
		t.Helper()
		out := req(a, "POST", "/v1/org/members", map[string]any{"person_id": pid(p), "login": user, "role_id": roles[role]["id"], "age_confirmed": true}, 201)
		m := out["member"].(map[string]any)
		_, err := d.DB.Exec(ctx, `UPDATE users SET must_change_password=false WHERE id=$1`, m["id"]) // a token, not a sign-in: 10 a minute
		require.NoError(t, err)
		tok, _, err := d.Tokens.Issue(uuid.MustParse(m["id"].(string)), uuid.New(), "member")
		require.NoError(t, err)
		return m, tok
	}

	// ---- a member is added on their own, or chosen from the workers
	out = req(a, "POST", "/v1/org/members", map[string]any{"person_id": nil, "login": "nobody", "role_id": roles["Viewer"]["id"], "age_confirmed": true}, 422)
	require.Equal(t, "validation_failed", errCode(out))
	alone := req(a, "POST", "/v1/org/members", map[string]any{"person_id": nil, "name": "Accountant Rao", "login": "rao", "role_id": roles["Accountant"]["id"],
		"age_confirmed": true}, 201)["member"].(map[string]any)
	require.Equal(t, "Accountant Rao", alone["name"])
	require.Nil(t, alone["person_id"])
	require.Empty(t, req(a, "GET", "/v1/people", nil, 200)["items"], "a member on their own is no worker")
	ravi, sita := worker("Ravi"), worker("Sita")
	raviM, raviT := login(ravi, "ravi", "Field worker")
	require.Equal(t, "Ravi", raviM["name"], "the worker's name")
	require.Equal(t, pid(ravi), raviM["person_id"])
	require.Equal(t, "peedit.ravi", req(a, "GET", "/v1/people/"+pid(ravi), nil, 200)["username"])
	out = req(a, "POST", "/v1/org/members", map[string]any{"person_id": pid(ravi), "login": "ravi2", "role_id": roles["Viewer"]["id"], "age_confirmed": true}, 409)
	require.Equal(t, "worker_has_login", errCode(out))
	_, mgr := login(worker("Meena"), "meena", "Manager")

	// ---- edit a member: name (the worker follows), username; the worker's name follows back
	raviM = req(a, "PATCH", "/v1/org/members/"+raviM["id"].(string), map[string]any{"name": "Ravi K", "login": "ravik", "version": raviM["version"]}, 200)
	require.Equal(t, "peedit.ravik", raviM["username"])
	ravi = req(a, "GET", "/v1/people/"+pid(ravi), nil, 200)
	require.Equal(t, "Ravi K", ravi["name"])
	out = req(a, "PATCH", "/v1/org/members/"+raviM["id"].(string), map[string]any{"login": "meena", "version": raviM["version"]}, 409)
	require.Equal(t, "username_taken", errCode(out))
	req(a, "PATCH", "/v1/people/"+pid(ravi), map[string]any{"name": "Ravi Kumar", "version": ravi["version"]}, 200)
	require.Equal(t, "Ravi Kumar", req(a, "GET", "/v1/org/members/"+raviM["id"].(string), nil, 200)["name"])

	// ---- nobody hands out, or manages someone with, more than they hold
	out = req(mgr, "POST", "/v1/org/members", map[string]any{"person_id": pid(sita), "login": "sita", "role_id": roles["Partner"]["id"], "age_confirmed": true}, 403)
	require.Equal(t, "beyond_your_role", errCode(out))
	partnerM, partner := login(worker("Asha"), "asha", "Partner")
	out = req(mgr, "POST", "/v1/org/members/"+partnerM["id"].(string)+"/reset-password", map[string]any{}, 403)
	require.Equal(t, "beyond_your_role", errCode(out))
	sitaM := req(mgr, "POST", "/v1/org/members", map[string]any{"person_id": pid(sita), "login": "sita", "role_id": roles["Supervisor"]["id"], "age_confirmed": true}, 201)["member"].(map[string]any)
	hr := req(partner, "POST", "/v1/org/roles", map[string]any{"name": "HR", "permissions": []string{"roles.view", "roles.edit", "people.view"}, "visibility": "all"}, 201)
	_, hrT := func() (map[string]any, string) { roles["HR"] = hr; return login(worker("Hari"), "hari", "HR") }()
	out = req(hrT, "PATCH", "/v1/org/roles/"+hr["id"].(string), map[string]any{"see_money": true, "version": hr["version"]}, 403)
	require.Equal(t, "beyond_your_role", errCode(out))
	out = req(hrT, "PATCH", "/v1/org/roles/"+hr["id"].(string), map[string]any{"permissions": []string{"roles.view", "roles.edit", "people.view", "people.delete"}, "version": hr["version"]}, 403)
	require.Equal(t, "beyond_your_role", errCode(out))
	hr = req(hrT, "PATCH", "/v1/org/roles/"+hr["id"].(string), map[string]any{"name": "HR desk", "permissions": []string{"roles.view", "roles.edit"}, "version": hr["version"]}, 200)
	require.Equal(t, "HR desk", hr["name"])

	// ---- attendance: a field worker marks from the roster, but does not change someone else's mark
	day := func(n int) string { return time.Now().AddDate(0, 0, n).Format("2006-01-02") }
	require.Len(t, req(raviT, "GET", "/v1/attendance-roster", nil, 200)["items"], 5)
	req(raviT, "GET", "/v1/people", nil, 404)
	req(raviT, "POST", "/v1/attendance", map[string]any{"person_id": pid(sita), "date": day(-3), "status": "present"}, 200)
	req(raviT, "POST", "/v1/attendance", map[string]any{"person_id": pid(sita), "date": day(-3), "status": "half"}, 200)
	att := req(a, "POST", "/v1/attendance", map[string]any{"person_id": pid(sita), "date": day(-2), "status": "present", "overtime_h": 2, "notes": "late shift"}, 200)
	out = req(raviT, "POST", "/v1/attendance", map[string]any{"person_id": pid(sita), "date": day(-2), "status": "absent"}, 403)
	require.Equal(t, "marked_by_other", errCode(out))
	fixed := req(a, "PUT", "/v1/attendance/day", map[string]any{"date": day(-2), "entries": []any{map[string]any{"person_id": pid(sita), "status": "half"}}}, 200)["items"].([]any)[0].(map[string]any)
	require.Equal(t, att["id"], fixed["id"])
	require.Equal(t, "half", fixed["status"])
	require.Equal(t, 2.0, fixed["overtime_h"], "a corrected mark keeps the rest of the day")
	require.Equal(t, "late shift", fixed["notes"])

	// ---- pay: edit and delete, with the balance and the books following
	balance := func(p map[string]any) float64 {
		return req(a, "GET", "/v1/people/"+pid(p), nil, 200)["balance"].(float64)
	}
	entry := func(p map[string]any, kind string, amount float64, extra map[string]any) map[string]any {
		b := map[string]any{"person_id": pid(p), "kind": kind, "amount": amount, "method": "cash"}
		for k, v := range extra {
			b[k] = v
		}
		return req(a, "POST", "/v1/worker-ledger", b, 201)
	}
	path := func(e map[string]any) string { return "/v1/worker-ledger/" + e["id"].(string) }
	adv := entry(sita, "advance", 500, nil)
	adv2 := req(a, "PATCH", path(adv), map[string]any{"amount": 700, "date": day(-1), "version": adv["version"]}, 200)
	require.Equal(t, 700.0, adv2["amount"])
	require.Equal(t, 700.0, balance(sita))
	req(a, "PATCH", path(adv), map[string]any{"amount": 900, "version": adv["version"]}, 409)
	req(a, "PATCH", path(adv), map[string]any{"amount": -5, "version": adv2["version"]}, 422)
	entry(sita, "wage_earned", 700, nil)
	paid := entry(sita, "bonus", 100, nil)
	settling := entry(sita, "wage_paid", 100, map[string]any{"settle_all": true})
	require.Zero(t, balance(sita))
	paid = req(a, "GET", path(paid), nil, 200)
	require.Equal(t, settling["id"], paid["settled_by"])
	paid = req(a, "PATCH", path(paid), map[string]any{"amount": 150, "version": paid["version"]}, 200)
	require.Nil(t, paid["settled_by"], "no longer adds up: open again")
	require.Equal(t, -50.0, balance(sita))
	rev := req(a, "POST", path(paid)+"/reverse", nil, 201)
	paid = req(a, "GET", path(paid), nil, 200)
	require.Equal(t, "entry_reversed", errCode(req(a, "PATCH", path(paid), map[string]any{"amount": 1, "version": paid["version"]}, 409)))
	req(raviT, "DELETE", path(paid), nil, 403)
	req(a, "DELETE", path(paid), nil, 204)
	req(a, "GET", path(rev), nil, 404)
	require.Equal(t, 100.0, balance(sita))
	wages := req(a, "POST", "/v1/people/"+pid(sita)+"/wages", map[string]any{"from": day(-5), "to": day(-1)}, 201)
	require.Equal(t, 500.0, wages["amount"]) // two half days + 2 h overtime at 400
	require.Equal(t, "validation_failed", errCode(req(a, "PATCH", path(wages), map[string]any{"kind": "bonus", "version": wages["version"]}, 422)))
	req(a, "DELETE", path(wages), nil, 204)
	req(a, "POST", "/v1/people/"+pid(sita)+"/wages", map[string]any{"from": day(-5), "to": day(-1)}, 201) // the days are free again
	var live, booked float64
	require.NoError(t, d.DB.QueryRow(ctx, `SELECT (SELECT coalesce(sum(effect),0)::float8 FROM worker_ledger WHERE person_id=$1 AND deleted_at IS NULL),
		(SELECT coalesce(sum(debit-credit),0)::float8 FROM journal_lines WHERE person_id=$1)`, pid(sita)).Scan(&live, &booked))
	require.InDelta(t, live, booked, 0.001, "the books follow every correction")

	// ---- pay that comes from a task is changed on the task
	farm := req(a, "POST", "/v1/farms", map[string]any{"name": "Home"}, 201)
	piece := req(a, "POST", "/v1/people", map[string]any{"name": "Gopi", "wage_type": "piece", "wage_rate": 5}, 201)
	var weeding string
	require.NoError(t, d.DB.QueryRow(ctx, `SELECT id::text FROM lookup_values WHERE list_key='activity_type' AND code='weeding'`).Scan(&weeding))
	req(a, "POST", "/v1/activities", map[string]any{"farm_id": farm["id"], "type": weeding, "status": "done",
		"labour": []any{map[string]any{"person_id": pid(piece), "units": 10}}}, 201)
	fromTask := req(a, "GET", "/v1/worker-ledger?filter[person_id]="+pid(piece), nil, 200)["items"].([]any)[0].(map[string]any)
	require.Equal(t, "from_task", errCode(req(a, "DELETE", path(fromTask), nil, 409)))

	// ---- delete a worker: first the login, then with or without the records
	require.Equal(t, "has_login", errCode(req(a, "DELETE", "/v1/people/"+pid(sita), nil, 409)))
	req(a, "DELETE", "/v1/org/members/"+sitaM["id"].(string), nil, 204)
	require.Nil(t, req(a, "GET", "/v1/people/"+pid(sita), nil, 200)["user_id"], "still a worker, free for a new login")
	req(a, "DELETE", "/v1/people/"+pid(sita)+"?records=true", nil, 204)
	req(a, "GET", "/v1/people/"+pid(sita), nil, 404)
	require.Empty(t, req(a, "GET", "/v1/attendance?filter[person_id]="+pid(sita), nil, 200)["items"])
	require.Empty(t, req(a, "GET", "/v1/worker-ledger?filter[person_id]="+pid(sita), nil, 200)["items"])
	req(a, "DELETE", "/v1/people/"+pid(piece), nil, 204)
	require.Len(t, req(a, "GET", "/v1/worker-ledger?filter[person_id]="+pid(piece), nil, 200)["items"], 1, "what was paid stays")

	correctSales(t, app, a, farm, req)
}

// correctSales: a harvest lot and a sale typed wrongly are corrected or deleted, and the stock follows.
func correctSales(t *testing.T, app *fiber.App, a string, farm map[string]any, req func(tok, method, path string, body any, want int) map[string]any) {
	t.Helper()
	cat := req(a, "GET", "/v1/ref/lookups/item_category", nil, 200)["items"].([]any)[0].(map[string]any)["id"]
	item := req(a, "POST", "/v1/items", map[string]any{"name": "Onion store", "category": cat, "unit": "kg"}, 201)
	stock := func() any { return req(a, "GET", "/v1/items/"+item["id"].(string), nil, 200)["balance"] }
	lot := req(a, "POST", "/v1/lots", map[string]any{"qty": 1000, "unit": "kg", "item_id": item["id"], "sources": []any{map[string]any{"farm_id": farm["id"]}}}, 201)
	lp := "/v1/lots/" + lot["id"].(string)
	lot = req(a, "PATCH", lp, map[string]any{"qty": 100, "version": lot["version"]}, 200) // one zero too many
	require.Equal(t, 100.0, lot["qty_left"])
	require.Equal(t, 100.0, stock())

	buyer := req(a, "POST", "/v1/parties", map[string]any{"kind": "buyer", "name": "Mandi"}, 201)
	line := func(qty, price float64) []any {
		return []any{map[string]any{"lot_id": lot["id"], "qty": qty, "price": price}}
	}
	sale := req(a, "POST", "/v1/sales", map[string]any{"party_id": buyer["id"], "lines": line(40, 50)}, 201)
	sp := "/v1/sales/" + sale["id"].(string)
	require.Equal(t, "lot_in_use", errCode(req(a, "PATCH", lp, map[string]any{"qty": 90, "version": req(a, "GET", lp, nil, 200)["version"]}, 409)))
	sale = req(a, "PATCH", sp, map[string]any{"lines": line(60, 45), "discount": 100, "invoice_no": "INV-7", "version": sale["version"]}, 200)
	require.Equal(t, 2600.0, sale["total"])
	require.Equal(t, "INV-7", sale["invoice_no"])
	require.Equal(t, 40.0, req(a, "GET", lp, nil, 200)["qty_left"])
	require.Equal(t, 40.0, stock())
	req(a, "PATCH", sp, map[string]any{"lines": line(101, 45), "version": sale["version"]}, 422)
	require.Equal(t, 40.0, req(a, "GET", lp, nil, 200)["qty_left"], "a refused change changes nothing")

	pay := req(a, "POST", "/v1/payments", map[string]any{"party_id": buyer["id"], "direction": "in", "amount": 1000,
		"allocations": []any{map[string]any{"sale_id": sale["id"], "amount": 1000}}}, 201)
	sale = req(a, "GET", sp, nil, 200)
	require.Equal(t, "sale_paid", errCode(req(a, "PATCH", sp, map[string]any{"lines": line(10, 45), "version": sale["version"]}, 409)))
	sale = req(a, "PATCH", sp, map[string]any{"notes": "weighed twice", "version": sale["version"]}, 200)
	require.Equal(t, "weighed twice", sale["notes"])
	require.Equal(t, "sale_paid", errCode(req(a, "DELETE", sp, nil, 409)))
	req(a, "DELETE", "/v1/payments/"+pay["id"].(string), nil, 204)
	req(a, "DELETE", sp, nil, 204)
	req(a, "GET", sp, nil, 404)
	require.Equal(t, 100.0, req(a, "GET", lp, nil, 200)["qty_left"])
	req(a, "DELETE", lp, nil, 204) // its only sale is gone
	require.Equal(t, 0.0, stock())
}

// TestPermissionCodesUsed: every switch in the role editor is checked by some route or rule. (Twelve modules had an
// "export" or "approve" that nothing read.)
func TestPermissionCodesUsed(t *testing.T) {
	var b strings.Builder
	require.NoError(t, filepath.WalkDir("..", func(p string, e fs.DirEntry, err error) error {
		if err != nil || e.IsDir() || !strings.HasSuffix(p, ".go") || strings.HasSuffix(p, "_test.go") || strings.HasSuffix(p, "registry.go") {
			return err
		}
		src, err := os.ReadFile(p)
		b.Write(src)
		return err
	}))
	src := b.String()
	for _, m := range perm.Registry {
		// tables that mount view/create/edit/delete for a module by name (work, records), and meters by kind
		table := strings.Contains(src, `module: "`+m.Key+`"`) || strings.Contains(src, `Module: "`+m.Key+`"`) || strings.Contains(src, `"`+m.Key+`", `)
		for _, act := range m.Actions {
			code := m.Key + "." + act
			if code == "tasks_assign.view" || code == "settings.view" { // only carries the module's other switches
				continue
			}
			generic := table && act != "export" && act != "approve"
			require.True(t, generic || strings.Contains(src, `"`+code+`"`), "%s is offered in the role editor but nothing checks it", code)
		}
	}
}
