package server

// M16: every record can be corrected and deleted. Each flow edits and deletes with stock, balances and the books checked
// (setup's checkLedger refuses any drift at the end), and is refused once something later depends on the record.

import (
	"context"
	"net/http"
	"testing"
	"time"

	"github.com/gofiber/fiber/v3"
	"github.com/google/uuid"
	"github.com/stretchr/testify/require"

	"app/internal/insights"
	"app/internal/platform/kit"
)

type m16 struct {
	t     *testing.T
	app   *fiber.App
	d     *kit.Deps
	admin string
	tok   string // the owner
	org   uuid.UUID
	today string
}

func newM16(t *testing.T, code string) *m16 {
	app, d := setup(t)
	m := &m16{t: t, app: app, d: d}
	m.admin = adminLogin(t, app, "m16admin", "admin-password-123", createTestAdmin(t, d, "m16admin", "admin-password-123"))
	m.tok = m.enrol(code)
	require.NoError(t, d.DB.QueryRow(context.Background(), `SELECT id, org_today(id)::text FROM orgs WHERE code=$1`, code).Scan(&m.org, &m.today))
	_, err := d.DB.Exec(context.Background(), `UPDATE plans SET max_members=NULL, max_plants=NULL, max_area_m2=NULL, max_sensors=NULL`)
	require.NoError(t, err)
	return m
}

func (m *m16) enrol(code string) string {
	m.t.Helper()
	st, out := call(m.t, m.app, "POST", "/v1/admin/orgs", m.admin, map[string]any{"code": code, "name": "Farm " + code, "country_code": "IN",
		"region_id": m.one(`SELECT id::text FROM regions WHERE code='IN-MH'`), "owner": map[string]any{"name": "Owner", "login": "own"}, "age_confirmed": true})
	require.Equal(m.t, http.StatusCreated, st, out)
	o := out["owner"].(map[string]any)
	return signInFirstTime(m.t, m.app, o["username"].(string), o["temporary_password"].(string))
}

func (m *m16) as(tok, method, path string, body any, want int) map[string]any {
	m.t.Helper()
	st, out := call(m.t, m.app, method, path, tok, body)
	require.Equal(m.t, want, st, "%s %s: %v", method, path, out)
	return out
}

func (m *m16) req(method, path string, body any, want int) map[string]any {
	m.t.Helper()
	return m.as(m.tok, method, path, body, want)
}

// refused runs a request that must fail with want and returns its error code.
func (m *m16) refused(method, path string, body any, want int) string {
	m.t.Helper()
	return errCode(m.as(m.tok, method, path, body, want))
}

func (m *m16) one(q string, args ...any) string {
	m.t.Helper()
	var v string
	require.NoError(m.t, m.d.DB.QueryRow(context.Background(), q, args...).Scan(&v))
	return v
}

func (m *m16) num(q string, args ...any) float64 {
	m.t.Helper()
	var v float64
	require.NoError(m.t, m.d.DB.QueryRow(context.Background(), `SELECT (`+q+`)::float8`, args...).Scan(&v))
	return v
}

func (m *m16) lookup(list, code string) string {
	m.t.Helper()
	return m.one(`SELECT id::text FROM lookup_values WHERE list_key=$1 AND code=$2`, list, code)
}

func (m *m16) member(name, login, role string) string {
	m.t.Helper()
	out := m.req("POST", "/v1/org/members", map[string]any{"name": name, "login": login, "age_confirmed": true,
		"role_id": m.one(`SELECT id::text FROM roles WHERE org_id=$1 AND name=$2`, m.org, role)}, 201)
	uid := out["member"].(map[string]any)["id"].(string)
	_, err := m.d.DB.Exec(context.Background(), `UPDATE users SET must_change_password=false WHERE id=$1`, uid)
	require.NoError(m.t, err)
	tok, _, err := m.d.Tokens.Issue(uuid.MustParse(uid), uuid.New(), "member")
	require.NoError(m.t, err)
	return tok
}

func (m *m16) day(n int) string {
	x, _ := time.Parse("2006-01-02", m.today)
	return x.AddDate(0, 0, n).Format("2006-01-02")
}

func (m *m16) item(name, cat, unit string) string {
	m.t.Helper()
	return id(m.req("POST", "/v1/items", map[string]any{"name": name, "category": m.lookup("item_category", cat), "unit": unit}, 201))
}

func (m *m16) balance(item string) float64 {
	m.t.Helper()
	return m.num(`SELECT coalesce(sum(qty),0) FROM stock_moves WHERE item_id=$1`, item)
}

// book is the balance of a system account (debit − credit).
func (m *m16) book(key string) float64 {
	m.t.Helper()
	return m.num(`SELECT coalesce(sum(l.debit-l.credit),0) FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id
		WHERE a.org_id=$1 AND a.system_key=$2 AND e.status='posted'`, m.org, key)
}

type obj = map[string]any

func id(x map[string]any) string { return x["id"].(string) }

func list(x any) []any { l, _ := x.([]any); return l }

func at(x any, i int) map[string]any { return x.([]any)[i].(map[string]any) }

// Goods received, supplier reviews, quote requests.
func TestM16Goods(t *testing.T) {
	m := newM16(t, "m16goods")
	urea, dap := m.item("Urea", "fertilizer", "kg"), m.item("DAP", "fertilizer", "kg")
	sup := id(m.req("POST", "/v1/parties", obj{"kind": "supplier", "name": "Agro One"}, 201))
	order := func() (string, string, string) {
		p := m.req("POST", "/v1/purchases", obj{"party_id": sup, "date": m.day(-10), "lines": []any{
			obj{"item_id": urea, "qty": 100, "price": 10}, obj{"item_id": dap, "qty": 50, "price": 30}}}, 201)
		if p["status"] == "draft" {
			p = m.req("POST", "/v1/purchases/"+id(p)+"/submit", nil, 200)
		}
		p = m.req("POST", "/v1/purchases/"+id(p)+"/order", obj{"expected_on": m.day(-5)}, 200)
		return id(p), at(p["lines"], 0)["id"].(string), at(p["lines"], 1)["id"].(string)
	}
	po, lu, ld := order()
	path := "/v1/purchases/" + po
	recv := func(u, d float64, date string) obj {
		return obj{"date": date, "lines": []any{obj{"purchase_line_id": lu, "qty_received": u}, obj{"purchase_line_id": ld, "qty_received": d}}}
	}
	m.req("POST", path+"/receipts", recv(60, 50, m.day(-5)), 200)
	p := m.req("POST", path+"/receipts", obj{"date": m.day(-4), "lines": []any{obj{"purchase_line_id": lu, "qty_received": 40}}}, 200)
	require.Equal(t, "received", p["status"])
	r1 := m.one(`SELECT id::text FROM purchase_receipts WHERE purchase_id=$1 ORDER BY id LIMIT 1`, po)
	r2 := m.one(`SELECT id::text FROM purchase_receipts WHERE purchase_id=$1 ORDER BY id DESC LIMIT 1`, po)
	require.InDelta(t, 2500, m.book("stock"), 0.01)

	// correct the first receipt: 5 kg fewer, 3 of the rest rejected → open again, books and review follow
	p = m.req("PATCH", path+"/receipts/"+r1, obj{"date": m.day(-3), "lines": []any{obj{"purchase_line_id": lu, "qty_received": 55, "qty_rejected": 3, "reason": "wet"},
		obj{"purchase_line_id": ld, "qty_received": 50}}}, 200)
	require.Equal(t, "ordered", p["status"])
	require.Equal(t, 92.0, m.balance(urea))
	require.InDelta(t, 2420, m.book("stock"), 0.01)
	require.InDelta(t, -2420, m.book("ap"), 0.01)
	require.InDelta(t, 2500, m.num(`SELECT total FROM purchases WHERE id=$1`, po), 0.01, "open again: the ordered value")
	require.Equal(t, 4.0, m.num(`SELECT on_time FROM vendor_reviews WHERE receipt_id=$1`, r1), "two days late now")
	require.Equal(t, 422, statusOf(m, "PATCH", path+"/receipts/"+r1, recv(61, 50, m.day(-3))), "more than ordered")
	require.Equal(t, 1.0, m.num(`SELECT count(*) FROM stock_moves WHERE ref_id=$1 AND item_id=$2 AND qty=52`, po, urea), "the same entry, corrected")
	// only the note
	p = m.req("PATCH", path+"/receipts/"+r1, obj{"notes": "checked"}, 200)
	require.Equal(t, 92.0, m.balance(urea))
	// a line taken off
	p = m.req("PATCH", path+"/receipts/"+r1, obj{"lines": []any{obj{"purchase_line_id": lu, "qty_received": 60}}}, 200)
	require.Equal(t, 0.0, m.balance(dap))
	p = m.req("PATCH", path+"/receipts/"+r1, recv(60, 50, m.day(-3)), 200)
	require.Equal(t, "received", p["status"])

	// used goods cannot go
	mv := m.req("POST", "/v1/stock-moves", obj{"item_id": urea, "kind": "issue", "qty": 70}, 201)
	_ = mv
	require.Equal(t, "goods_used", m.refused("DELETE", path+"/receipts/"+r1, nil, 409))
	require.Equal(t, 100.0-70, m.balance(urea))
	p = m.req("DELETE", path+"/receipts/"+r2, nil, 409)
	_, err := m.d.DB.Exec(context.Background(), `UPDATE stock_moves SET qty=-10 WHERE item_id=$1 AND kind='issue'`, urea)
	require.NoError(t, err)
	p = m.req("DELETE", path+"/receipts/"+r2, nil, 200)
	require.Equal(t, "ordered", p["status"])
	require.Equal(t, 50.0, m.balance(urea))
	require.Equal(t, 0.0, m.num(`SELECT count(*) FROM vendor_reviews WHERE receipt_id=$1`, r2))
	// closed short stays closed while anything is received
	p = m.req("POST", path+"/close", nil, 200)
	require.Equal(t, "received", p["status"])
	p = m.req("PATCH", path+"/receipts/"+r1, recv(50, 50, m.day(-3)), 200)
	require.Equal(t, "received", p["status"])
	require.InDelta(t, 2000, m.num(`SELECT total FROM purchases WHERE id=$1`, po), 0.01)

	// received in one go: undone, and received again
	po2, _, _ := order()
	before := m.book("ap")
	m.req("POST", "/v1/purchases/"+po2+"/receive", obj{}, 200)
	require.Equal(t, 140.0, m.balance(urea))
	require.Equal(t, "use_receipts", m.refused("DELETE", path+"/receive", nil, 409))
	p = m.req("DELETE", "/v1/purchases/"+po2+"/receive", nil, 200)
	require.Equal(t, "ordered", p["status"])
	require.Equal(t, 40.0, m.balance(urea))
	require.InDelta(t, before, m.book("ap"), 0.01)

	// supplier review
	rv := at(m.req("GET", "/v1/vendor-reviews?filter[party_id]="+sup, nil, 200)["items"], 0)
	m.req("DELETE", "/v1/vendor-reviews/"+id(rv), nil, 204)
	require.Empty(t, m.req("GET", "/v1/vendor-reviews?filter[party_id]="+sup, nil, 200)["items"])
	m.req("PATCH", path+"/receipts/"+r1, recv(51, 50, m.day(-3)), 200)
	require.Empty(t, m.req("GET", "/v1/vendor-reviews?filter[party_id]="+sup, nil, 200)["items"], "a deleted review does not come back")

	// quote request: its purchase request is open again; refused once ordered
	pr := m.req("POST", "/v1/purchase-requests", obj{"lines": []any{obj{"item_id": urea, "qty": 10}}}, 201)
	rfq := func() map[string]any {
		return m.req("POST", "/v1/rfqs", obj{"request_id": id(pr), "party_ids": []any{sup}}, 201)
	}
	r := rfq()
	m.req("DELETE", "/v1/rfqs/"+id(r), nil, 204)
	require.Equal(t, "open", m.req("GET", "/v1/purchase-requests/"+id(pr), nil, 200)["status"])
	r = rfq()
	q := m.req("POST", "/v1/quotes", obj{"rfq_id": id(r), "party_id": sup, "delivery_days": 2, "lines": []any{obj{"rfq_line_id": at(r["lines"], 0)["id"], "price": 9}}}, 201)
	m.req("POST", "/v1/rfqs/"+id(r)+"/award", obj{"quote_id": at(q["quotes"], 0)["id"]}, 201)
	require.Equal(t, "rfq_ordered", m.refused("DELETE", "/v1/rfqs/"+id(r), nil, 409))

	// who may: a storekeeper corrects (stock.edit) but does not delete; a viewer neither; another farm sees nothing
	keeper, viewer := m.member("Kamla", "kamla", "Storekeeper"), m.member("Vik", "vik", "Viewer")
	m.as(keeper, "PATCH", path+"/receipts/"+r1, obj{"notes": "by the store"}, 200)
	m.as(keeper, "DELETE", path+"/receipts/"+r1, nil, 403)
	m.as(viewer, "PATCH", path+"/receipts/"+r1, obj{"notes": "x"}, 403)
	m.as(viewer, "DELETE", "/v1/purchases/"+po2+"/receive", nil, 403)
	other := m.enrol("m16other")
	m.as(other, "PATCH", path+"/receipts/"+r1, obj{"notes": "x"}, 404)
	m.as(other, "DELETE", path+"/receipts/"+r1, nil, 404)
}

func statusOf(m *m16, method, path string, body any) int {
	st, _ := call(m.t, m.app, method, path, m.tok, body)
	return st
}

// place makes a farm with one field.
func (m *m16) place() (farm, block, field string) {
	farm = id(m.req("POST", "/v1/farms", obj{"name": "Home"}, 201))
	block = id(m.req("POST", "/v1/blocks", obj{"farm_id": farm, "name": "B1"}, 201))
	field = id(m.req("POST", "/v1/fields", obj{"block_id": block, "name": "North"}, 201))
	return
}

// Lots (split, store, spoiled, processed, merge), sale returns, trip temperatures.
func TestM16Harvest(t *testing.T) {
	m := newM16(t, "m16harvest")
	farm, _, field := m.place()
	store := func(n string) string {
		return id(m.req("POST", "/v1/features", obj{"farm_id": farm, "type": m.lookup("feature_type", "store"), "name": n}, 201))
	}
	s1, s2, s3 := store("Shed"), store("Cold room"), store("Pack house")
	grapes := m.item("Grapes stock", "other", "kg")
	newLot := func(qty float64) string {
		return id(m.req("POST", "/v1/lots", obj{"date": m.day(-5), "qty": qty, "unit": "kg", "item_id": grapes, "store_id": s1, "sources": []any{obj{"field_id": field}}}, 201))
	}
	left := func(l string) float64 { return m.num(`SELECT qty_left FROM lots WHERE id=$1`, l) }
	lot := newLot(100)
	mvs := "/v1/lots/" + lot + "/moves"
	last := func() string {
		return m.one(`SELECT id::text FROM lot_moves WHERE lot_id=$1 ORDER BY created_at DESC, id DESC LIMIT 1`, lot)
	}

	// spoiled 10 → 4 → gone
	m.req("POST", mvs, obj{"kind": "spoil", "qty": 10, "date": m.day(-3)}, 201)
	require.Equal(t, 90.0, m.balance(grapes))
	sp := last()
	m.req("PATCH", mvs+"/"+sp, obj{"qty": 4, "date": m.day(-2), "notes": "rain"}, 200)
	require.Equal(t, 96.0, left(lot))
	require.Equal(t, 96.0, m.balance(grapes))
	m.req("PATCH", mvs+"/"+sp, obj{"qty": 400}, 422)
	m.req("DELETE", mvs+"/"+sp, nil, 200)
	require.Equal(t, 100.0, left(lot))
	require.Equal(t, 100.0, m.balance(grapes))
	require.Equal(t, 1.0, m.num(`SELECT count(*) FROM stock_moves WHERE item_id=$1`, grapes), "only the harvest is left in the store's list")

	// processed to nothing, then undone: the lot is back in store
	m.req("POST", mvs, obj{"kind": "process", "qty": 100, "date": m.day(-3)}, 201)
	require.Equal(t, "processed", m.one(`SELECT status FROM lots WHERE id=$1`, lot))
	require.Equal(t, "in_store", m.req("DELETE", mvs+"/"+last(), nil, 200)["status"])

	// stores: undoing the earlier change keeps where the lot is now
	at0 := func() string { return m.one(`SELECT store_id::text FROM lots WHERE id=$1`, lot) }
	m.req("POST", mvs, obj{"kind": "store", "store_id": s2, "date": m.day(-3)}, 201)
	m1 := last()
	m.req("POST", mvs, obj{"kind": "store", "store_id": s3, "date": m.day(-2)}, 201)
	m2 := last()
	m.req("DELETE", mvs+"/"+m1, nil, 200)
	require.Equal(t, s3, at0())
	m.req("PATCH", mvs+"/"+m2, obj{"store_id": s2}, 200)
	require.Equal(t, s2, at0())
	m.req("DELETE", mvs+"/"+m2, nil, 200)
	require.Equal(t, s1, at0())

	// split 30 → 40; refused once the split lot was sold
	out := m.req("POST", mvs, obj{"kind": "split", "qty": 30, "date": m.day(-2)}, 201)
	child := id(out["child"].(map[string]any))
	split := last()
	m.req("PATCH", mvs+"/"+split, obj{"qty": 40}, 200)
	require.Equal(t, 60.0, left(lot))
	require.Equal(t, 40.0, left(child))
	buyer := id(m.req("POST", "/v1/parties", obj{"kind": "buyer", "name": "Mandi"}, 201))
	sale := m.req("POST", "/v1/sales", obj{"party_id": buyer, "date": m.day(-1), "lines": []any{obj{"lot_id": child, "qty": 10, "price": 50}}}, 201)
	require.Equal(t, 90.0, m.balance(grapes), "a split lot sells from its parent's stock item")
	require.Equal(t, "lot_used", m.refused("DELETE", mvs+"/"+split, nil, 409))
	require.Equal(t, "lot_used", m.refused("PATCH", mvs+"/"+split, obj{"qty": 20}, 409))
	require.Equal(t, "move_from_sale", m.refused("DELETE", "/v1/lots/"+child+"/moves/"+m.one(`SELECT id::text FROM lot_moves WHERE lot_id=$1 AND kind='sale'`, child), nil, 409))

	// ---- returns: 4 kg back, credit 200
	rp := "/v1/sales/" + id(sale) + "/returns"
	line := at(sale["lines"], 0)["id"]
	sale = m.req("POST", rp, obj{"sale_line_id": line, "qty": 4, "credit": 200, "reason": "soft", "date": m.day(0)}, 201)
	rid := at(sale["returns"], 0)["id"].(string)
	require.Equal(t, 300.0, sale["total"])
	require.Equal(t, 34.0, left(child))
	sale = m.req("PATCH", rp+"/"+rid, obj{"qty": 2, "credit": 100, "reason": "two boxes"}, 200)
	require.Equal(t, 400.0, sale["total"])
	require.Equal(t, 100.0, sale["returned"])
	require.Equal(t, rid, at(sale["returns"], 0)["id"])
	require.Equal(t, 32.0, left(child))
	require.Equal(t, 92.0, m.balance(grapes))
	require.InDelta(t, 100, m.book("sales_returns"), 0.01)
	require.InDelta(t, 400, m.book("ar"), 0.01)
	sale = m.req("PATCH", rp+"/"+rid, obj{"qty": 2, "credit": 100, "restock": false}, 200)
	require.Equal(t, 30.0, left(child), "written off instead of back on the lot")
	m.req("PATCH", rp+"/"+rid, obj{"qty": 11, "credit": 100}, 422)
	m.req("PATCH", rp+"/"+rid, obj{"qty": 2, "credit": 100, "restock": true}, 200)
	// paid in full, then a bigger return pays money back; deleting it takes the refund with it
	m.req("POST", "/v1/payments", obj{"party_id": buyer, "direction": "in", "amount": 400, "date": m.day(0), "allocations": []any{obj{"sale_id": id(sale), "amount": 400}}}, 201)
	require.Equal(t, "over_owed", at0Field(m.as(m.tok, "PATCH", rp+"/"+rid, obj{"qty": 3, "credit": 150}, 422), "credit"))
	sale = m.req("PATCH", rp+"/"+rid, obj{"qty": 3, "credit": 150, "refund": obj{"method": "upi"}}, 200)
	require.Equal(t, 350.0, sale["paid"])
	require.InDelta(t, 0, m.book("ar"), 0.01)
	refund := m.one(`SELECT id::text FROM payments WHERE sale_return_id=$1`, rid)
	require.Equal(t, "refund_locked", m.refused("DELETE", "/v1/payments/"+refund, nil, 409))
	sale = m.req("PATCH", rp+"/"+rid, obj{"qty": 3, "credit": 160}, 200) // the refund follows, paid the same way
	require.Equal(t, 340.0, sale["paid"])
	require.Equal(t, "upi", m.one(`SELECT method FROM payments WHERE sale_return_id=$1`, rid))
	// the returned goods are sold again: the goods stay, words and money can still change
	m.req("POST", "/v1/sales", obj{"date": m.day(0), "lines": []any{obj{"lot_id": child, "qty": left(child), "price": 1}}}, 201)
	require.Equal(t, "return_used", m.refused("DELETE", rp+"/"+rid, nil, 409))
	sale = m.req("PATCH", rp+"/"+rid, obj{"qty": 3, "credit": 150, "reason": "soft fruit"}, 200)
	require.Equal(t, "soft fruit", at(sale["returns"], 0)["reason"])
	resale := m.one(`SELECT id::text FROM sales WHERE org_id=$1 AND party_id IS NULL`, m.org)
	m.req("DELETE", "/v1/sales/"+resale, nil, 204)
	sale = m.req("DELETE", rp+"/"+rid, nil, 200)
	require.Equal(t, 500.0, sale["total"])
	require.Equal(t, 400.0, sale["paid"])
	require.Equal(t, 0.0, sale["returned"])
	require.Equal(t, "confirmed", sale["status"])
	require.Equal(t, 0.0, m.num(`SELECT count(*) FROM payments WHERE id=$1 AND deleted_at IS NULL`, refund))
	require.InDelta(t, 0, m.book("sales_returns"), 0.01)
	require.Equal(t, 90.0, m.balance(grapes))

	// ---- merge: all lots get their quantity back, from the move or by deleting the merged lot
	a, b := newLot(20), newLot(30)
	merged := id(m.req("POST", "/v1/lots/merge", obj{"lot_ids": []any{a, b}, "date": m.day(-1)}, 201))
	mm := m.one(`SELECT id::text FROM lot_moves WHERE lot_id=$1 AND kind='merge'`, a)
	m.req("PATCH", "/v1/lots/"+a+"/moves/"+mm, obj{"qty": 5}, 422)
	m.req("PATCH", "/v1/lots/"+a+"/moves/"+mm, obj{"notes": "same grade"}, 200)
	require.Equal(t, 2.0, m.num(`SELECT count(*) FROM lot_moves WHERE to_lot=$1 AND notes='same grade'`, merged))
	m.req("DELETE", "/v1/lots/"+a+"/moves/"+mm, nil, 200)
	require.Equal(t, 20.0, left(a))
	require.Equal(t, 30.0, left(b))
	m.req("GET", "/v1/lots/"+merged, nil, 404)
	merged = id(m.req("POST", "/v1/lots/merge", obj{"lot_ids": []any{a, b}, "date": m.day(-1)}, 201))
	m.req("DELETE", "/v1/lots/"+merged, nil, 204)
	require.Equal(t, 30.0, left(b))
	require.Equal(t, 140.0, m.balance(grapes))

	// ---- trip temperatures: a mistyped 58 °C flagged the trip and its lot
	trip := m.req("POST", "/v1/trips", obj{"farm_id": farm, "planned_at": time.Now().Add(-4 * time.Hour).Format(time.RFC3339), "to_text": "Mandi", "temp_min": 0, "temp_max": 8}, 201)
	tp := "/v1/trips/" + id(trip)
	m.req("POST", tp+"/loads", obj{"ref_type": "lot", "ref_id": a, "qty": 5}, 201)
	m.req("POST", tp+"/depart", obj{"at": time.Now().Add(-3 * time.Hour).Format(time.RFC3339)}, 200)
	ts := func(min int) string { return time.Now().Add(-time.Duration(min) * time.Minute).Format(time.RFC3339) }
	m.req("POST", tp+"/readings", obj{"ts": ts(150), "value": 5}, 201)
	m.req("POST", tp+"/readings", obj{"ts": ts(100), "value": 58}, 201)
	trip = m.req("POST", tp+"/readings", obj{"ts": ts(50), "value": 6}, 201)
	require.Equal(t, true, trip["cold_excursion"])
	flag := func() string { return m.one(`SELECT cold_excursion::text FROM lots WHERE id=$1`, a) }
	require.Equal(t, "true", flag())
	wrong := m.one(`SELECT id::text FROM readings WHERE org_id=$1 AND value=58`, m.org)
	trip = m.req("PATCH", tp+"/readings/"+wrong, obj{"value": 8}, 200)
	require.Equal(t, false, trip["cold_excursion"])
	require.Equal(t, "false", flag())
	require.Equal(t, "resolved", m.one(`SELECT status FROM alerts WHERE org_id=$1 AND rule='cold_excursion'`, m.org))
	m.req("PATCH", tp+"/readings/"+wrong, obj{"value": 99}, 422)
	m.req("DELETE", tp+"/readings/"+wrong, nil, 200)
	require.Len(t, m.req("GET", tp+"/readings", nil, 200)["items"], 2)
	m.req("DELETE", tp+"/readings/"+wrong, nil, 404)
}

func at0Field(out map[string]any, k string) any {
	e, _ := out["error"].(map[string]any)
	f, _ := e["fields"].(map[string]any)
	return f[k]
}

// Plants, what a task used, nursery entries, watering, readings, weather, photos.
func TestM16Farm(t *testing.T) {
	m := newM16(t, "m16farm")
	ctx := context.Background()
	farm, _, field := m.place()

	// ---- one plant
	plot := id(m.req("POST", "/v1/plots", obj{"field_id": field, "name": "P1"}, 201))
	m.req("POST", "/v1/plots/"+plot+"/grid", obj{"rows": 1, "per_row": 3}, 201)
	plant := m.one(`SELECT id::text FROM plants WHERE plot_id=$1 AND pos_no=2`, plot)
	variety := id(m.req("POST", "/v1/catalog", obj{"kind": "variety", "name": "Kesar X", "parent_id": m.one(`SELECT id::text FROM catalog_items WHERE kind='crop' AND name='Mango' AND origin_org_id IS NULL`)}, 201))
	x := m.req("GET", "/v1/plants/"+plant, nil, 200)["plant"].(map[string]any)
	x = m.req("PATCH", "/v1/plants/"+plant, obj{"version": x["version"], "variety_id": variety, "planted_on": "2024-06-01", "status": "sick", "notes": "yellow leaves"}, 200)
	require.Equal(t, variety, x["variety_id"])
	x = m.req("PATCH", "/v1/plants/"+plant, obj{"version": x["version"], "clear": []any{"variety_id"}}, 200)
	require.Nil(t, x["variety_id"])
	require.Equal(t, "2024-06-01", x["planted_on"])
	lot := m.req("POST", "/v1/lots", obj{"date": m.day(0), "qty": 7, "sources": []any{obj{"plant_id": plant}}}, 201)
	m.req("DELETE", "/v1/plants/"+plant, nil, 204)
	require.Equal(t, "plant_removed", m.refused("DELETE", "/v1/plants/"+plant, nil, 409))
	require.Equal(t, 1.0, m.num(`SELECT count(*) FROM plants WHERE plot_id=$1 AND pos_no=2 AND kind='vacant' AND status<>'removed'`, plot))
	require.Contains(t, at(m.req("GET", "/v1/lots/"+id(lot), nil, 200)["sources"], 0)["label"], "P1", "its harvest stays")

	// ---- a done task: input at FIFO, piece work, machine hours, energy
	urea := m.item("Urea", "fertilizer", "kg")
	m.req("POST", "/v1/stock-moves", obj{"item_id": urea, "kind": "purchase_in", "qty": 10, "unit_cost": 10}, 201)
	m.req("POST", "/v1/stock-moves", obj{"item_id": urea, "kind": "purchase_in", "qty": 100, "unit_cost": 20}, 201)
	ravi := id(m.req("POST", "/v1/people", obj{"name": "Ravi", "wage_type": "piece", "wage_rate": 5}, 201))
	tractor := id(m.req("POST", "/v1/assets", obj{"farm_id": farm, "type": m.lookup("asset_type", "other"), "name": "Tractor", "hourly_rate": 100, "hour_meter": 50}, 201))
	task := id(m.req("POST", "/v1/activities", obj{"farm_id": farm, "field_id": field, "type": m.lookup("activity_type", "harvest"), "title": "Work", "status": "done",
		"inputs":  []any{obj{"item_id": urea, "qty": 10}},
		"labour":  []any{obj{"person_id": ravi, "units": 20}},
		"machine": []any{obj{"asset_id": tractor, "meter_start": 50, "meter_end": 520}}, "resources": []any{obj{"kind": "energy", "qty": 5, "unit": "kwh"}}}, 201))
	in := at(m.req("GET", "/v1/activity-inputs/"+task, nil, 200)["items"], 0)
	require.Equal(t, 100.0, in["cost"])
	owed := func() float64 {
		return m.num(`SELECT -coalesce(sum(balance),0) FROM worker_balance WHERE person_id=$1`, ravi)
	}
	require.Equal(t, 100.0, owed())
	in = at(m.req("PATCH", "/v1/activity-inputs/"+task+"/"+id(in), obj{"qty": 4000, "unit": "g"}, 200)["items"], 0)
	require.Equal(t, 4.0, in["qty"])
	require.Equal(t, 106.0, m.balance(urea))
	require.InDelta(t, in["cost"].(float64), m.book("inputs_used"), 0.01)
	m.req("PATCH", "/v1/activity-inputs/"+task+"/"+id(in), obj{"qty": 1, "unit": "l"}, 422)
	require.Equal(t, 422, statusOf(m, "PATCH", "/v1/activity-inputs/"+task+"/"+id(in), obj{"qty": 0}))
	lines := m.req("GET", "/v1/activity-lines/"+task, nil, 200)
	lp := func(kind string) string {
		return "/v1/activity-lines/" + task + "/" + kind + "/" + id(at(lines[kind], 0))
	}
	lines = m.req("PATCH", lp("labour"), obj{"person_id": ravi, "units": 12}, 200)
	require.Equal(t, 60.0, at(lines["labour"], 0)["cost"])
	require.Equal(t, 60.0, owed())
	require.Equal(t, 520.0, m.num(`SELECT hour_meter FROM assets WHERE id=$1`, tractor))
	lines = m.req("PATCH", lp("machine"), obj{"asset_id": tractor, "meter_start": 50, "meter_end": 52}, 200)
	require.Equal(t, 200.0, at(lines["machine"], 0)["cost"])
	require.Equal(t, 52.0, m.num(`SELECT hour_meter FROM assets WHERE id=$1`, tractor), "the mistyped 520 h leaves the machine")
	lines = m.req("PATCH", lp("resources"), obj{"kind": "energy", "qty": 7, "unit": "kwh"}, 200)
	require.Equal(t, 7.0, at(lines["resources"], 0)["qty"])
	m.req("PATCH", lp("labour"), obj{"person_id": ravi}, 422)
	m.req("PATCH", "/v1/activity-lines/"+task+"/labour/"+uuid.NewString(), obj{"person_id": ravi, "units": 1}, 404)
	m.req("DELETE", "/v1/activities/"+task, nil, 204)
	require.Equal(t, 110.0, m.balance(urea))
	require.Equal(t, 0.0, owed())

	// ---- nursery entries
	seed := m.item("Seed", "seed", "g")
	m.req("POST", "/v1/stock-moves", obj{"item_id": seed, "kind": "purchase_in", "qty": 1000, "unit_cost": 1}, 201)
	tomato := m.one(`SELECT id::text FROM catalog_items WHERE kind='crop' AND name='Tomato' AND origin_org_id IS NULL`)
	nb := m.req("POST", "/v1/nursery-batches", obj{"farm_id": farm, "crop_id": tomato, "sown_on": m.day(-30), "sown": 500, "seed_item_id": seed, "seed_qty": 50}, 201)
	np := "/v1/nursery-batches/" + id(nb)
	logOf := func(kind string) map[string]any {
		for _, l := range list(m.req("GET", np, nil, 200)["logs"]) {
			if l.(map[string]any)["kind"] == kind {
				return l.(map[string]any)
			}
		}
		t.Fatalf("no %s entry", kind)
		return nil
	}
	nb = m.req("PATCH", np+"/logs/"+id(logOf("input")), obj{"item_qty": 100}, 200)
	require.Equal(t, 100.0, nb["cost"])
	require.Equal(t, 900.0, m.balance(seed))
	m.req("POST", np+"/logs", obj{"kind": "germinated", "qty": 400, "date": m.day(-20)}, 201)
	m.req("POST", np+"/logs", obj{"kind": "culled", "qty": 100, "date": m.day(-19)}, 201)
	cb := id(m.req("POST", "/v1/crop-batches", obj{"farm_id": farm, "name": "Tomato 1", "crop_id": tomato, "start_date": m.day(-15)}, 201))
	m.req("POST", np+"/logs", obj{"kind": "transplanted", "qty": 100, "crop_batch_id": cb, "date": m.day(-15)}, 201)
	nb = m.req("PATCH", np+"/logs/"+id(logOf("transplanted")), obj{"qty": 150, "notes": "recounted"}, 200)
	require.Equal(t, 150.0, nb["transplanted"])
	require.Equal(t, 150.0, m.num(`SELECT (planting_material->>'qty')::numeric FROM crop_batches WHERE id=$1`, cb))
	m.req("PATCH", np+"/logs/"+id(logOf("transplanted")), obj{"qty": 301}, 422)
	m.req("PATCH", np+"/logs/"+id(logOf("culled")), obj{"kind": "ready"}, 422)
	m.req("POST", np+"/logs", obj{"kind": "sold", "qty": 50, "date": m.day(-10)}, 201)
	sold := logOf("sold")
	m.req("PATCH", np+"/logs/"+id(sold), obj{"qty": 60}, 200)
	require.Equal(t, 60.0, m.num(`SELECT qty_left FROM lots WHERE id=$1`, sold["lot_id"]))
	require.Equal(t, sold["lot_code"], logOf("sold")["lot_code"])
	m.req("POST", "/v1/sales", obj{"date": m.day(0), "lines": []any{obj{"lot_id": sold["lot_id"], "qty": 5, "price": 2}}}, 201)
	require.Equal(t, "lot_used", m.refused("PATCH", np+"/logs/"+id(sold), obj{"qty": 40}, 409))
	m.req("PATCH", np+"/logs/"+id(sold), obj{"notes": "to Ganesh"}, 200)

	// ---- watering
	well := id(m.req("POST", "/v1/features", obj{"farm_id": farm, "type": m.lookup("feature_type", "well"), "name": "Well"}, 201))
	w := m.req("POST", "/v1/irrigation", obj{"field_id": field, "qty": 5000, "unit": "l"}, 201)
	w = m.req("PATCH", "/v1/irrigation/"+id(w), obj{"qty": 3, "unit": "m3", "hours": 2, "feature_id": well, "notes": "drip", "done_at": m.day(-1) + "T06:00:00Z"}, 200)
	require.Equal(t, 3000.0, w["litres"])
	require.Equal(t, "drip", w["notes"])
	m.req("PATCH", "/v1/irrigation/"+id(w), obj{"qty": 0}, 422)
	m.req("PATCH", "/v1/irrigation/"+uuid.NewString(), obj{"qty": 1}, 404)
	m.req("DELETE", "/v1/activities/"+id(w), nil, 204)
	require.Empty(t, m.req("GET", "/v1/irrigation", nil, 200)["items"])

	// ---- readings: typed (recent and in a frozen day), then a sensor's
	meter := id(m.req("POST", "/v1/meters", obj{"farm_id": farm, "kind": "machine_hours", "name": "Hours", "unit": "h", "target_type": "asset", "target_id": tractor}, 201))
	rd := m.req("POST", "/v1/readings", obj{"meter_id": meter, "value": 9000}, 201)
	rd = m.req("PATCH", "/v1/readings/"+id(rd), obj{"value": 90}, 200)
	require.Equal(t, 90.0, m.num(`SELECT last_value FROM meters WHERE id=$1`, meter))
	require.Equal(t, 90.0, m.num(`SELECT hour_meter FROM assets WHERE id=$1`, tractor))
	require.Nil(t, rd["raw_value"])
	level := id(m.req("POST", "/v1/meters", obj{"farm_id": farm, "kind": "water_level", "name": "Tank", "unit": "%"}, 201))
	old := func(n int) string { return m.day(-n) + "T06:00:00Z" }
	r1 := m.req("POST", "/v1/readings", obj{"meter_id": level, "value": 40, "ts": old(200)}, 201)
	r2 := m.req("POST", "/v1/readings", obj{"meter_id": level, "value": 990, "ts": m.day(-200) + "T07:00:00Z"}, 201)
	daily := func(col string, n int) float64 {
		return m.num(`SELECT coalesce((SELECT `+col+` FROM reading_daily WHERE meter_id=$1 AND day=$2::date), -1)`, level, m.day(-n))
	}
	require.Equal(t, 990.0, daily("max", 200))
	m.req("PATCH", "/v1/readings/"+id(r2), obj{"value": 60}, 200)
	require.Equal(t, 60.0, daily("max", 200), "the wrong value is out of the frozen day")
	require.Equal(t, 50.0, daily("avg", 200))
	m.req("PATCH", "/v1/readings/"+id(r2), obj{"ts": old(201)}, 200)
	require.Equal(t, 1.0, daily("count", 200))
	require.Equal(t, 40.0, daily("max", 200))
	require.Equal(t, 60.0, daily("avg", 201))
	m.req("DELETE", "/v1/readings/"+id(r1), nil, 204)
	require.Equal(t, -1.0, daily("count", 200))
	sensor := m.one(`INSERT INTO readings(org_id, meter_id, ts, value, source) VALUES ($1,$2,now(),700,'sensor') RETURNING id::text`, m.org, level)
	require.Equal(t, "sensor_time", at0Field(m.as(m.tok, "PATCH", "/v1/readings/"+sensor, obj{"ts": old(1)}, 422), "ts"))
	sr := m.req("PATCH", "/v1/readings/"+sensor, obj{"value": 70}, 200)
	require.Equal(t, 700.0, sr["raw_value"])
	sr = m.req("PATCH", "/v1/readings/"+sensor, obj{"value": 71}, 200)
	require.Equal(t, 700.0, sr["raw_value"], "what the sensor sent stays")
	require.Equal(t, 1.0, m.num(`SELECT least(count(*),1) FROM jobs WHERE kind='sensors.alerts'`))
	m.req("DELETE", "/v1/readings/"+sensor, nil, 204)

	// ---- typed rain
	rain := m.req("POST", "/v1/weather", obj{"farm_id": farm, "date": m.day(-2), "rain_mm": 120}, 201)
	m.req("POST", "/v1/weather", obj{"farm_id": farm, "date": m.day(-1), "rain_mm": 1}, 201)
	rain = m.req("PATCH", "/v1/weather/"+id(rain), obj{"date": m.day(-3), "rain_mm": 12, "notes": "gauge"}, 200)
	require.Equal(t, 12.0, rain["rain_mm"])
	require.Equal(t, "day_taken", m.refused("PATCH", "/v1/weather/"+id(rain), obj{"date": m.day(-1), "rain_mm": 12}, 409))
	m.req("PATCH", "/v1/weather/"+id(rain), obj{"rain_mm": -1}, 422)

	// ---- a photo's caption
	obs := id(m.req("POST", "/v1/observations", obj{"farm_id": farm, "field_id": field, "date": m.day(0), "kind": "pest"}, 201))
	_, err := m.d.DB.Exec(ctx, `INSERT INTO media(id, owner_id, kind, visibility, original_name, content_type, size_bytes, storage_key, status)
		SELECT uuidv7(), u.id, 'image', 'private', 'leaf.jpg', 'image/jpeg', 10, 'k', 'ready' FROM users u WHERE u.org_id=$1 LIMIT 1`, m.org)
	require.NoError(t, err)
	at1 := m.req("POST", "/v1/attachments", obj{"entity": "observations", "entity_id": obs, "media_id": m.one(`SELECT id::text FROM media LIMIT 1`)}, 201)
	require.Equal(t, "Leaf spots", m.req("PATCH", "/v1/attachments/"+id(at1), obj{"caption": " Leaf spots "}, 200)["caption"])
	m.req("PATCH", "/v1/attachments/"+id(at1), obj{}, 422)
	viewer := m.member("Vik", "vik", "Viewer")
	m.as(viewer, "PATCH", "/v1/attachments/"+id(at1), obj{"caption": "x"}, 403)
	m.as(viewer, "DELETE", "/v1/plants/"+plant, nil, 403)
	m.as(viewer, "PATCH", "/v1/readings/"+id(r2), obj{"value": 1}, 403)
	m.as(viewer, "PATCH", "/v1/irrigation/"+id(w), obj{"qty": 1}, 403)
}

// Loan payments, accounting years, manual journals, alerts, pump commands, the account name.
func TestM16Books(t *testing.T) {
	m := newM16(t, "m16books")
	ctx := context.Background()
	acct := func(k string) string {
		m.req("GET", "/v1/ledger/accounts", nil, 200)
		return m.one(`SELECT id::text FROM accounts WHERE org_id=$1 AND system_key=$2`, m.org, k)
	}
	cash, bank := acct("cash"), acct("bank")
	jr := func(amt float64, date string) obj {
		return obj{"date": date, "narration": "Cash to bank", "lines": []any{obj{"account_id": bank, "debit": amt}, obj{"account_id": cash, "credit": amt}}}
	}
	j := m.req("POST", "/v1/ledger/journals", jr(500, m.day(-3)), 201)
	j2 := m.req("PATCH", "/v1/ledger/journals/"+id(j), jr(450, m.day(-2)), 200)
	require.NotEqual(t, id(j), id(j2))
	require.InDelta(t, 450, m.book("bank"), 0.01)
	require.Len(t, m.req("GET", "/v1/ledger/journals", nil, 200)["items"], 3, "the books keep the pair")
	live := list(m.req("GET", "/v1/ledger/journals?live=1", nil, 200)["items"])
	require.Len(t, live, 1)
	require.Equal(t, id(j2), id(live[0].(map[string]any)))
	require.Equal(t, "not_reversible", m.refused("PATCH", "/v1/ledger/journals/"+id(j), jr(1, m.day(-2)), 409))
	bad := jr(10, m.day(-2))
	bad["lines"].([]any)[0].(obj)["debit"] = 11
	m.req("PATCH", "/v1/ledger/journals/"+id(j2), bad, 422)
	m.req("DELETE", "/v1/ledger/journals/"+id(j2), nil, 204)
	require.InDelta(t, 0, m.book("bank"), 0.01)
	require.Empty(t, m.req("GET", "/v1/ledger/journals?live=1", nil, 200)["items"])

	// one that waits for approval never reached the books: replaced under its id, or gone for good
	m.req("POST", "/v1/approval-rules", obj{"kind": "journal", "min_amount": 1000}, 201)
	o := m.req("GET", "/v1/org", nil, 200)
	o = m.req("PATCH", "/v1/org/settings", obj{"approval_enabled": true, "name": "  Ganga Farms ", "version": o["version"]}, 200)
	require.Equal(t, "Ganga Farms", o["name"])
	mgr := m.member("Mohan", "mohan", "Manager")
	w := m.as(mgr, "POST", "/v1/ledger/journals", jr(5000, m.day(-1)), 201)
	if w["status"] == "pending" {
		w2 := m.as(mgr, "PATCH", "/v1/ledger/journals/"+id(w), jr(6000, m.day(-1)), 200)
		require.Equal(t, id(w), id(w2))
		require.Equal(t, "pending", w2["status"])
		require.Equal(t, 1.0, m.num(`SELECT count(*) FROM approvals WHERE entity_id=$1 AND status='pending'`, id(w)))
		m.as(mgr, "DELETE", "/v1/ledger/journals/"+id(w), nil, 204)
		require.Equal(t, 0.0, m.num(`SELECT count(*) FROM journal_entries WHERE id=$1`, id(w)))
		require.Equal(t, 0.0, m.num(`SELECT count(*) FROM approvals WHERE entity_id=$1 AND status='pending'`, id(w)))
	} else {
		t.Fatalf("the journal rule did not hold it: %v", w)
	}

	// ---- the account's name: owner only
	o = m.req("GET", "/v1/org", nil, 200)
	m.req("PATCH", "/v1/org/settings", obj{"name": " x ", "version": o["version"]}, 422)
	partner := m.member("Asha", "asha", "Partner")
	require.Equal(t, "owner_only", errCode(m.as(partner, "PATCH", "/v1/org/settings", obj{"name": "Mine", "version": o["version"]}, 403)))

	// ---- accounting years
	y := m.req("POST", "/v1/ledger/periods", obj{"name": "2024-25", "from_on": "2024-04-01", "to_on": "2025-03-30"}, 201)
	m.req("POST", "/v1/ledger/periods", obj{"name": "2025-26", "from_on": "2025-04-01", "to_on": "2026-03-31"}, 201)
	yp := "/v1/ledger/periods/" + id(y)
	edit := func(to string, v any) obj {
		return obj{"name": "FY 2024-25", "from_on": "2024-04-01", "to_on": to, "version": v}
	}
	require.Equal(t, "overlaps", at0Field(m.as(m.tok, "PATCH", yp, edit("2025-04-01", y["version"]), 422), "from_on"))
	y = m.req("PATCH", yp, edit("2025-03-31", y["version"]), 200)
	require.Equal(t, "FY 2024-25", y["name"])
	m.req("PATCH", yp, edit("2025-03-31", 1), 409)
	y = m.req("POST", yp+"/lock", nil, 200)
	require.Equal(t, "period_locked", m.refused("PATCH", yp, edit("2025-03-30", y["version"]), 409))

	// ---- a loan payment
	bankParty := id(m.req("POST", "/v1/parties", obj{"kind": "lender", "name": "SBI"}, 201))
	loan := m.req("POST", "/v1/loans", obj{"lender_id": bankParty, "kind": "term", "principal": 12000, "rate_pct": 12, "method": "emi", "tenure_months": 12, "start_on": m.day(-90)}, 201)
	pay := func(dir string, amt float64, date string) map[string]any {
		return m.req("POST", "/v1/payments", obj{"party_id": bankParty, "direction": dir, "amount": amt, "date": date,
			"allocations": []any{obj{"loan_id": id(loan), "amount": amt}}}, 201)
	}
	pay("in", 12000, m.day(-90))
	p := pay("out", 1000, m.day(-30))
	out1 := m.num(`SELECT coalesce(sum(paid_principal+paid_interest),0) FROM loan_installments WHERE loan_id=$1`, id(loan))
	require.InDelta(t, 1000, out1, 0.01)
	p = m.req("PATCH", "/v1/payments/"+id(p), obj{"version": p["version"], "amount": 1066, "date": m.day(-31), "method": "upi",
		"allocations": []any{obj{"loan_id": id(loan), "amount": 1066}}}, 200)
	require.InDelta(t, 1066, m.num(`SELECT coalesce(sum(paid_principal+paid_interest),0) FROM loan_installments WHERE loan_id=$1`, id(loan)), 0.01)
	require.Equal(t, "upi", p["method"])
	m.req("DELETE", "/v1/payments/"+id(p), nil, 204)
	require.InDelta(t, 0, m.num(`SELECT coalesce(sum(paid_principal+paid_interest),0) FROM loan_installments WHERE loan_id=$1`, id(loan)), 0.01)

	// ---- an alert comes back while its cause is true
	m.item("Spare", "other", "pcs")
	it := m.one(`SELECT id::text FROM items WHERE org_id=$1`, m.org)
	_, err := m.d.DB.Exec(ctx, `UPDATE items SET min_stock=5 WHERE id=$1`, it)
	require.NoError(t, err)
	alert := func() string {
		require.NoError(t, insights.RunAlerts(ctx, m.d.DB, m.org))
		return m.one(`SELECT id::text FROM alerts WHERE org_id=$1 AND rule='stock_low'`, m.org)
	}
	al := alert()
	m.as(mgr, "DELETE", "/v1/alerts/"+al, nil, 204)
	m.req("DELETE", "/v1/alerts/"+al, nil, 404)
	require.NotEqual(t, al, alert())
	m.as(m.member("Vik", "vik", "Viewer"), "DELETE", "/v1/alerts/"+alert(), nil, 403)

	// ---- a pump command leaves the list, not the audit trail
	farm, _, _ := m.place()
	dev := m.req("POST", "/v1/devices", obj{"farm_id": farm, "name": "Pump", "model_id": m.one(`SELECT id::text FROM sensor_models WHERE code='pump_controller'`), "ext_id": "0011223344556677"}, 201)
	devID := m.one(`SELECT id::text FROM devices WHERE org_id=$1`, m.org)
	_ = dev
	cmd := m.req("POST", "/v1/devices/"+devID+"/commands", obj{"command": "stop"}, 201)
	require.Equal(t, "command_in_progress", m.refused("DELETE", "/v1/commands/"+id(cmd), nil, 409))
	m.req("POST", "/v1/commands/"+id(cmd)+"/cancel", nil, 200)
	m.req("DELETE", "/v1/commands/"+id(cmd), nil, 204)
	require.Empty(t, m.req("GET", "/v1/commands", nil, 200)["items"])
	require.Empty(t, m.req("GET", "/v1/devices/"+devID+"/commands", nil, 200)["items"])
	m.req("DELETE", "/v1/commands/"+id(cmd), nil, 404)
	require.Equal(t, 1.0, m.num(`SELECT count(*) FROM device_commands WHERE id=$1`, id(cmd)))
}

// Admin panel: delete farm accounts, plans, countries, units, lists, values, catalogue names.
func TestM16Admin(t *testing.T) {
	m := newM16(t, "m16admins")
	adm := func(method, path string, body any, want int) map[string]any {
		t.Helper()
		return m.as(m.admin, method, "/v1/admin"+path, body, want)
	}
	// farm account: typed code, grace period, cancel
	op := "/orgs/" + m.org.String()
	require.Equal(t, "confirm_mismatch", errCode(adm("POST", op+"/deletion", obj{"confirm": "other"}, 422)))
	adm("POST", op+"/deletion", obj{"confirm": "M16admins"}, 202)
	require.NotNil(t, adm("GET", op, nil, 200)["deletion_purge_at"])
	require.NotNil(t, at(adm("GET", "/orgs", nil, 200)["items"], 0)["deletion_purge_at"])
	require.NotNil(t, m.req("GET", "/v1/org", nil, 200)["deletion_purge_at"], "the owner sees it")
	adm("DELETE", op+"/deletion", nil, 204)
	require.Nil(t, adm("GET", op, nil, 200)["deletion_purge_at"])

	// plans
	pl := adm("POST", "/plans", obj{"code": "tiny", "name": "Tiny"}, 201)
	o := adm("GET", op, nil, 200)
	adm("PATCH", op, obj{"plan_id": id(pl), "version": o["version"]}, 200)
	out := adm("DELETE", "/plans/"+id(pl), nil, 409)
	require.Equal(t, "in_use", errCode(out))
	require.Contains(t, out["error"].(map[string]any)["message"], "Farm m16admins")
	free := m.one(`SELECT id::text FROM plans WHERE code='free'`)
	require.Equal(t, "built_in", errCode(adm("DELETE", "/plans/"+free, nil, 409)))
	o = adm("GET", op, nil, 200)
	adm("PATCH", op, obj{"plan_id": free, "version": o["version"]}, 200)
	adm("DELETE", "/plans/"+id(pl), nil, 204)
	adm("DELETE", "/plans/"+id(pl), nil, 404)

	// units and countries
	adm("POST", "/units", obj{"code": "bigha_x", "kind": "area", "names": obj{"en": "Bigha X"}, "to_base": 2500}, 201)
	o = m.req("GET", "/v1/org", nil, 200)
	m.req("PATCH", "/v1/org/settings", obj{"overrides": obj{"area_unit": "bigha_x"}, "version": o["version"]}, 200)
	out = adm("DELETE", "/units/bigha_x", nil, 409)
	require.Contains(t, out["error"].(map[string]any)["message"], "farm accounts")
	o = m.req("GET", "/v1/org", nil, 200)
	m.req("PATCH", "/v1/org/settings", obj{"overrides": obj{}, "version": o["version"]}, 200)
	adm("DELETE", "/units/bigha_x", nil, 204)
	require.Equal(t, "built_in", errCode(adm("DELETE", "/units/kg", nil, 409)))
	adm("POST", "/countries", obj{"code": "NP", "name": "Nepal", "currency": "NPR", "locale": "ne_NP"}, 201)
	st := adm("POST", "/regions", obj{"country_code": "NP", "level": "state", "code": "NP-P3", "name": "Bagmati"}, 201)
	out = adm("DELETE", "/countries/NP", nil, 409)
	require.Contains(t, out["error"].(map[string]any)["message"], "states or districts")
	adm("DELETE", "/regions/"+id(at(st["items"], 0)), nil, 204)
	adm("DELETE", "/countries/NP", nil, 204)
	require.Equal(t, "in_use", errCode(adm("DELETE", "/countries/IN", nil, 409)))
	adm("DELETE", "/countries/ZZ", nil, 404)

	// a value in use (also inside an array), then free
	val := func(list, code string) string {
		return id(adm("POST", "/lookups/"+list+"/values", obj{"code": code, "labels": obj{"en": code}}, 201))
	}
	skill := val("skill", "grafting_x")
	p := m.req("POST", "/v1/people", obj{"name": "Ravi", "skills": []any{skill}}, 201)
	out = adm("DELETE", "/lookup-values/"+skill, nil, 409)
	require.Contains(t, out["error"].(map[string]any)["message"], "1 workers")
	m.req("PATCH", "/v1/people/"+id(p), obj{"skills": []any{}, "version": p["version"]}, 200)
	adm("DELETE", "/lookup-values/"+skill, nil, 204)
	require.Equal(t, "built_in", errCode(adm("DELETE", "/lookup-values/"+m.lookup("activity_type", "irrigation"), nil, 409)))
	cat := val("item_category", "rope_x")
	m.req("POST", "/v1/items", obj{"name": "Rope", "category": cat, "unit": "pcs"}, 201)
	require.Equal(t, "in_use", errCode(adm("DELETE", "/lookup-values/"+cat, nil, 409)))
	// a list of ours goes with its values; the app's own lists stay
	adm("POST", "/lookups", obj{"key": "soil_colour", "names": obj{"en": "Soil colour"}}, 200)
	val("soil_colour", "red")
	require.Equal(t, "Colour of soil", at(adm("PATCH", "/lookups/soil_colour", obj{"names": obj{"en": "Colour of soil"}}, 200)["items"], 0)["names"].(map[string]any)["en"])
	adm("PATCH", "/lookups/soil_colour", obj{"names": obj{}}, 422)
	adm("DELETE", "/lookups/soil_colour", nil, 204)
	adm("DELETE", "/lookups/soil_colour", nil, 404)
	require.Equal(t, "built_in", errCode(adm("DELETE", "/lookups/grade", nil, 409)))

	// crop and animal names
	crop := adm("POST", "/catalog", obj{"kind": "crop", "name": "Dragon fruit X"}, 201)
	vr := adm("POST", "/catalog", obj{"kind": "variety", "name": "Red X", "parent_id": id(crop)}, 201)
	out = adm("DELETE", "/catalog/"+id(crop), nil, 409)
	require.Contains(t, out["error"].(map[string]any)["message"], "entries under it")
	adm("DELETE", "/catalog/"+id(vr), nil, 204)
	farm, _, _ := m.place()
	cb := m.req("POST", "/v1/crop-batches", obj{"farm_id": farm, "name": "DF", "crop_id": id(crop), "start_date": m.today}, 201)
	_ = cb
	require.Equal(t, "in_use", errCode(adm("DELETE", "/catalog/"+id(crop), nil, 409)))
}

// The names a farm added itself, and sensor models in the admin panel.
func TestM16NamesAndModels(t *testing.T) {
	m := newM16(t, "m16names")
	farm, _, _ := m.place()
	crop := m.req("POST", "/v1/catalog", obj{"kind": "crop", "name": "Dragon frut"}, 201)
	cp := "/v1/catalog/" + id(crop)
	require.Len(t, m.req("GET", "/v1/catalog?own=1", nil, 200)["items"], 1)
	crop = m.req("PATCH", cp, obj{"name": " Dragon fruit ", "version": crop["version"]}, 200)
	require.Equal(t, "Dragon fruit", crop["name"])
	m.req("PATCH", cp, obj{"name": "x", "version": 1}, 409)
	m.req("PATCH", cp, obj{"name": " ", "version": crop["version"]}, 422)
	batch := m.req("POST", "/v1/crop-batches", obj{"farm_id": farm, "name": "DF", "crop_id": id(crop), "start_date": m.today}, 201)
	require.Equal(t, "in_use", m.refused("DELETE", cp, nil, 409))
	m.req("DELETE", "/v1/crop-batches/"+id(batch), nil, 204)
	// shared names are ours; another farm sees nothing; a viewer may not
	mango := m.one(`SELECT id::text FROM catalog_items WHERE kind='crop' AND name='Mango' AND origin_org_id IS NULL`)
	require.Equal(t, "shared_name", m.refused("PATCH", "/v1/catalog/"+mango, obj{"name": "Mine", "version": 1}, 403))
	require.Equal(t, "shared_name", m.refused("DELETE", "/v1/catalog/"+mango, nil, 403))
	other := m.enrol("m16names2")
	m.as(other, "PATCH", cp, obj{"name": "Mine", "version": crop["version"]}, 404)
	m.as(other, "DELETE", cp, nil, 404)
	m.as(m.member("Vik", "vik", "Viewer"), "DELETE", cp, nil, 403)
	m.req("DELETE", cp, nil, 204) // only a deleted batch named it
	require.Empty(t, m.req("GET", "/v1/catalog?own=1", nil, 200)["items"])
	m.req("DELETE", cp, nil, 404)
	require.Equal(t, 422, statusOf(m, "POST", "/v1/crop-batches", obj{"farm_id": farm, "name": "DF2", "crop_id": id(crop), "start_date": m.today}), "gone from the pickers")

	adm := func(method, path string, body any, want int) map[string]any {
		t.Helper()
		return m.as(m.admin, method, "/v1/admin/sensor-models"+path, body, want)
	}
	model := adm("POST", "", obj{"code": "probe_x", "vendor": "X", "model": "Probe", "transport": "http", "decoder": "json",
		"metrics": []any{obj{"key": "level", "kind": "water_level", "unit": "%", "min": 0, "max": 100}}}, 201)
	dev := m.req("POST", "/v1/devices", obj{"farm_id": farm, "name": "P", "model_id": id(model), "ext_id": "0011223344556688"}, 201)
	require.NotEmpty(t, dev)
	require.Equal(t, "in_use", errCode(adm("DELETE", "/"+id(model), nil, 409)))
	model = adm("PATCH", "/"+id(model), obj{"active": false, "version": model["version"]}, 200)
	require.Equal(t, false, model["active"])
	unused := adm("POST", "", obj{"code": "probe_y", "vendor": "Y", "model": "Probe", "transport": "http", "decoder": "json",
		"metrics": []any{obj{"key": "level", "kind": "water_level", "unit": "%", "min": 0, "max": 100}}}, 201)
	adm("DELETE", "/"+id(unused), nil, 204)
	adm("DELETE", "/"+id(unused), nil, 404)
	require.Equal(t, "built_in", errCode(adm("DELETE", "/"+m.one(`SELECT id::text FROM sensor_models WHERE code='pump_controller'`), nil, 409)))
}
