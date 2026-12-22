package server

// Today on a farm that leaves old tasks open: only the most recently due overdue tasks are sent (each ~1 KB;
// hundreds made the home screen heavy), with overdue_total counting them all.

import (
	"context"
	"net/http"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
)

func TestTodayOverdueCap(t *testing.T) {
	app, d := setup(t)
	ctx := context.Background()
	admin := adminLogin(t, app, "rootadmin", "admin-password-123", createTestAdmin(t, d, "rootadmin", "admin-password-123"))
	var state, spray string
	require.NoError(t, d.DB.QueryRow(ctx, `SELECT id::text FROM regions WHERE code='IN-MH'`).Scan(&state))
	require.NoError(t, d.DB.QueryRow(ctx, `SELECT id::text FROM lookup_values WHERE list_key='activity_type' AND code='spray'`).Scan(&spray))
	st, out := call(t, app, "POST", "/v1/admin/orgs", admin, map[string]any{
		"code": "todaycap", "name": "Farm todaycap", "country_code": "IN", "region_id": state,
		"owner": map[string]any{"name": "Owner", "login": "own"}, "age_confirmed": true})
	require.Equal(t, http.StatusCreated, st, out)
	o := out["owner"].(map[string]any)
	a := signInFirstTime(t, app, o["username"].(string), o["temporary_password"].(string))
	post := func(path string, body map[string]any) map[string]any {
		t.Helper()
		st, out := call(t, app, "POST", path, a, body)
		require.Equal(t, http.StatusCreated, st, out)
		return out
	}
	farm := post("/v1/farms", map[string]any{"name": "Home"})
	block := post("/v1/blocks", map[string]any{"farm_id": farm["id"], "name": "B1"})
	field := post("/v1/fields", map[string]any{"block_id": block["id"], "name": "F1"})

	// 55 overdue tasks (created by the owner, unassigned → theirs), task i due i+1 days ago
	var newest string
	for i := range 55 {
		x := post("/v1/activities", map[string]any{"field_id": field["id"], "type": spray, "title": "Old task",
			"due_at": time.Now().Add(-time.Duration(24*(i+1)) * time.Hour).Format(time.RFC3339)})
		if i == 0 {
			newest = x["id"].(string)
		}
	}
	st, today := call(t, app, "GET", "/v1/today", a, nil)
	require.Equal(t, http.StatusOK, st, today)
	require.Len(t, today["overdue"], 50)
	require.Equal(t, 55.0, today["overdue_total"])
	items := today["overdue"].([]any)
	require.Equal(t, newest, items[len(items)-1].(map[string]any)["id"], "the most recently due are kept, still in due order")
}
