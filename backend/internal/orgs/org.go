package orgs

import (
	"context"
	"errors"
	"slices"
	"strings"
	"time"

	"github.com/gofiber/fiber/v3"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"app/internal/platform/audit"
	"app/internal/platform/db"
	"app/internal/platform/history"
	"app/internal/platform/httpx"
	"app/internal/platform/kit"
	"app/internal/platform/listquery"
	"app/internal/platform/perm"
)

var (
	errOwnerLocked = httpx.Err(403, "owner_role_locked", "The owner role cannot be changed")
	errOwnerOnly   = httpx.Err(403, "owner_only", "Only an owner can change an owner's access")
	errSelf        = httpx.Err(403, "cannot_change_self", "You cannot change your own role or access")
	errLastOwner   = httpx.Err(409, "last_owner", "A farm needs at least one active owner")
	errRoleInUse   = httpx.Err(409, "role_in_use", "Move the members to another role first")
)

type orgModule struct{ d *kit.Deps }

// Register mounts /v1/org. The group must already run httpx.Auth and perm.Load.
func Register(r fiber.Router, d *kit.Deps) {
	m := &orgModule{d}
	r.Get("/", m.orgInfo)
	r.Patch("/settings", perm.Require("settings.edit"), m.updateSettings)
	r.Get("/access", m.access)
	r.Get("/permissions", m.permissions)
	r.Post("/deletion", m.requestDeletion) // owner only (checked inside)
	r.Delete("/deletion", m.cancelDeletion)

	r.Get("/roles", perm.Require("roles.view"), m.listRoles)
	r.Post("/roles", perm.Require("roles.create"), m.createRole)
	r.Get("/roles/:id", perm.Require("roles.view"), m.getRole)
	r.Patch("/roles/:id", perm.Require("roles.edit"), m.updateRole)
	r.Delete("/roles/:id", perm.Require("roles.delete"), m.deleteRole)

	r.Get("/directory", m.directory)
	r.Get("/members", perm.Require("members.view"), m.listMembers)
	r.Post("/members", perm.Require("members.create"), m.createMember)
	r.Get("/members/:id", perm.Require("members.view"), m.getMember)
	r.Patch("/members/:id", perm.Require("members.edit"), m.updateMember)
	r.Post("/members/:id/reset-password", perm.Require("members.edit"), m.resetMemberPassword)
	r.Delete("/members/:id", perm.Require("members.delete"), m.deleteMember)
}

// ---- org + access -----------------------------------------------------------

// access tells the client what to show. The server enforces it regardless.
func (m *orgModule) access(c fiber.Ctx) error {
	a := perm.FromCtx(c)
	return c.JSON(fiber.Map{"org_id": a.OrgID, "role_id": a.RoleID, "is_owner": a.IsOwner, "see_money": a.SeeMoney,
		"visibility": a.Visibility, "scope": a.Scope, "permissions": a.Codes(),
		"modules_off": a.OffModules(),
		"plan_state":  a.PlanState, "plan_expires_at": a.PlanExpiresAt})
}

func (m *orgModule) permissions(c fiber.Ctx) error {
	c.Set(fiber.HeaderCacheControl, "private, max-age=3600")
	return c.JSON(fiber.Map{"modules": perm.Registry, "optional": perm.Optional,
		"groups": []string{"farm", "work", "stock", "money", "people", "assets", "records", "admin"}})
}

// ---- roles ------------------------------------------------------------------

type Role struct {
	ID          uuid.UUID `json:"id"`
	Name        string    `json:"name"`
	IsOwner     bool      `json:"is_owner"`
	Permissions []string  `json:"permissions"`
	SeeMoney    bool      `json:"see_money"`
	Visibility  string    `json:"visibility"`
	Members     int       `json:"members"`
	Version     int       `json:"version"`
	UpdatedAt   time.Time `json:"updated_at"`
}

const roleCols = `r.id, r.name, r.is_owner, r.permissions, r.see_money, r.visibility,
	(SELECT count(*) FROM memberships m WHERE m.role_id=r.id AND m.deleted_at IS NULL)::int, r.version, r.updated_at`

func scanRole(row pgx.Row) (Role, error) {
	var r Role
	err := row.Scan(&r.ID, &r.Name, &r.IsOwner, &r.Permissions, &r.SeeMoney, &r.Visibility, &r.Members, &r.Version, &r.UpdatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return r, httpx.ErrNotFound
	}
	if r.IsOwner {
		r.Permissions = perm.All()
	}
	return r, err
}

func (m *orgModule) role(ctx context.Context, q db.Querier, org uuid.UUID, rawID string) (Role, error) {
	id, err := uuid.Parse(rawID)
	if err != nil {
		return Role{}, httpx.ErrNotFound
	}
	return scanRole(q.QueryRow(ctx, `SELECT `+roleCols+` FROM roles r WHERE r.id=$1 AND r.org_id=$2 AND r.deleted_at IS NULL`, id, org))
}

func (m *orgModule) listRoles(c fiber.Ctx) error {
	rows, err := m.d.DB.Query(c, `SELECT `+roleCols+` FROM roles r WHERE r.org_id=$1 AND r.deleted_at IS NULL
		ORDER BY r.is_owner DESC, r.created_at`, httpx.OrgID(c))
	if err != nil {
		return err
	}
	items, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (Role, error) { return scanRole(r) })
	if err != nil {
		return err
	}
	return c.JSON(fiber.Map{"items": items})
}

func (m *orgModule) getRole(c fiber.Ctx) error {
	r, err := m.role(c, m.d.DB, httpx.OrgID(c), c.Params("id"))
	if err != nil {
		return err
	}
	return c.JSON(r)
}

type roleInput struct {
	Name        *string   `json:"name" validate:"omitempty,min=1,max=60"`
	Permissions *[]string `json:"permissions" validate:"omitempty,max=400"`
	SeeMoney    *bool     `json:"see_money"`
	Visibility  *string   `json:"visibility" validate:"omitempty,oneof=all assigned"`
	Version     *int      `json:"version"`
}

func checkCodes(codes *[]string) error {
	if codes == nil {
		return nil
	}
	for _, c := range *codes {
		if !perm.Known(c) {
			return &httpx.APIError{Status: 422, Code: "unknown_permission", Message: "Unknown permission: " + c,
				Fields: map[string]string{"permissions": "unknown"}}
		}
	}
	slices.Sort(*codes)
	*codes = slices.Compact(*codes)
	return nil
}

func roleNameErr(err error) error {
	if isUnique(err) {
		return &httpx.APIError{Status: 409, Code: "role_name_taken", Message: "A role with this name exists", Fields: map[string]string{"name": "unique"}}
	}
	return err
}

func (m *orgModule) createRole(c fiber.Ctx) error {
	var in roleInput
	if err := httpx.Bind(c, &in); err != nil {
		return err
	}
	if in.Name == nil || strings.TrimSpace(*in.Name) == "" {
		return &httpx.APIError{Status: 422, Code: "validation_failed", Message: "Name is required", Fields: map[string]string{"name": "required"}}
	}
	if err := checkCodes(in.Permissions); err != nil {
		return err
	}
	org, by := httpx.OrgID(c), httpx.UserID(c)
	perms := deref(in.Permissions, []string{})
	if err := m.within(c, Role{Visibility: "assigned"}, Role{Permissions: perms, SeeMoney: deref(in.SeeMoney, false), Visibility: deref(in.Visibility, "all")}); err != nil {
		return err
	}
	tx, err := m.d.DB.Begin(c)
	if err != nil {
		return err
	}
	defer tx.Rollback(c) //nolint:errcheck
	var id uuid.UUID
	err = tx.QueryRow(c, `INSERT INTO roles(org_id, name, permissions, see_money, visibility, created_by, updated_by)
		VALUES ($1,$2,$3,$4,$5,$6,$6) RETURNING id`, org, strings.TrimSpace(*in.Name), perms,
		deref(in.SeeMoney, false), deref(in.Visibility, "all"), by).Scan(&id)
	if err != nil {
		return roleNameErr(err)
	}
	if err := history.Record(c, tx, history.Entry{OrgID: org, Entity: "roles", EntityID: id, Op: "create", By: by,
		Diff: map[string]any{"name": *in.Name, "permissions": perms, "see_money": deref(in.SeeMoney, false)}}); err != nil {
		return err
	}
	audit.Log(c, tx, m.d.Log, by, audit.RoleChanged, m.d.IPHash(c), map[string]any{"role_id": id, "op": "create"})
	if err := tx.Commit(c); err != nil {
		return err
	}
	r, err := m.role(c, m.d.DB, org, id.String())
	if err != nil {
		return err
	}
	return c.Status(201).JSON(r)
}

func (m *orgModule) updateRole(c fiber.Ctx) error {
	org, by := httpx.OrgID(c), httpx.UserID(c)
	cur, err := m.role(c, m.d.DB, org, c.Params("id"))
	if err != nil {
		return err
	}
	if cur.IsOwner {
		return errOwnerLocked
	}
	var in roleInput
	if err := httpx.Bind(c, &in); err != nil {
		return err
	}
	if in.Version == nil {
		return &httpx.APIError{Status: 422, Code: "validation_failed", Message: "version is required", Fields: map[string]string{"version": "required"}}
	}
	if err := checkCodes(in.Permissions); err != nil {
		return err
	}
	if err := m.within(c, cur, Role{Permissions: deref(in.Permissions, cur.Permissions), SeeMoney: deref(in.SeeMoney, cur.SeeMoney),
		Visibility: deref(in.Visibility, cur.Visibility)}); err != nil {
		return err
	}
	tx, err := m.d.DB.Begin(c)
	if err != nil {
		return err
	}
	defer tx.Rollback(c) //nolint:errcheck
	tag, err := tx.Exec(c, `UPDATE roles SET name=coalesce($4,name), permissions=coalesce($5,permissions),
		see_money=coalesce($6,see_money), visibility=coalesce($7,visibility), version=version+1, updated_by=$8
		WHERE id=$1 AND org_id=$2 AND version=$3 AND NOT is_owner AND deleted_at IS NULL`,
		cur.ID, org, *in.Version, in.Name, in.Permissions, in.SeeMoney, in.Visibility, by)
	if err != nil {
		return roleNameErr(err)
	}
	if tag.RowsAffected() == 0 {
		return c.Status(409).JSON(fiber.Map{"error": httpx.ErrConflict, "current": cur})
	}
	if err := history.Record(c, tx, history.Entry{OrgID: org, Entity: "roles", EntityID: cur.ID, Op: "update", By: by,
		Diff: map[string]any{"name": in.Name, "permissions": in.Permissions, "see_money": in.SeeMoney, "visibility": in.Visibility}}); err != nil {
		return err
	}
	audit.Log(c, tx, m.d.Log, by, audit.RoleChanged, m.d.IPHash(c), map[string]any{"role_id": cur.ID, "op": "update"})
	if err := tx.Commit(c); err != nil {
		return err
	}
	return m.getRole(c)
}

func (m *orgModule) deleteRole(c fiber.Ctx) error {
	org, by := httpx.OrgID(c), httpx.UserID(c)
	cur, err := m.role(c, m.d.DB, org, c.Params("id"))
	if err != nil {
		return err
	}
	if cur.IsOwner {
		return errOwnerLocked
	}
	if cur.Members > 0 {
		return errRoleInUse
	}
	tx, err := m.d.DB.Begin(c)
	if err != nil {
		return err
	}
	defer tx.Rollback(c) //nolint:errcheck
	if _, err := tx.Exec(c, `UPDATE roles SET deleted_at=now(), updated_by=$3, version=version+1 WHERE id=$1 AND org_id=$2`, cur.ID, org, by); err != nil {
		return err
	}
	if err := history.Record(c, tx, history.Entry{OrgID: org, Entity: "roles", EntityID: cur.ID, Op: "delete", By: by}); err != nil {
		return err
	}
	if err := tx.Commit(c); err != nil {
		return err
	}
	return c.SendStatus(204)
}

// ---- members ----------------------------------------------------------------

type Member struct {
	UserID             uuid.UUID   `json:"id"`
	Username           string      `json:"username"`
	Name               string      `json:"name"`
	Title              string      `json:"title"`
	RoleID             uuid.UUID   `json:"role_id"`
	RoleName           string      `json:"role_name"`
	IsOwner            bool        `json:"is_owner"`
	ReportsTo          *uuid.UUID  `json:"reports_to"`
	Scope              *perm.Scope `json:"scope"`
	Active             bool        `json:"active"`
	MustChangePassword bool        `json:"must_change_password"`
	Version            int         `json:"version"`
	CreatedAt          time.Time   `json:"created_at"`
	PersonID           *uuid.UUID  `json:"person_id"` // the worker this login belongs to
}

const memberSelect = `SELECT u.id, u.username, u.name, m.title, m.role_id, r.name, r.is_owner, m.reports_to, m.scope,
	m.active, u.must_change_password, m.version, m.created_at,
	(SELECT p.id FROM people p WHERE p.org_id=m.org_id AND p.user_id=m.user_id AND p.deleted_at IS NULL)
	FROM memberships m JOIN users u ON u.id=m.user_id JOIN roles r ON r.id=m.role_id`

func scanMember(row pgx.Row) (Member, error) {
	var x Member
	err := row.Scan(&x.UserID, &x.Username, &x.Name, &x.Title, &x.RoleID, &x.RoleName, &x.IsOwner, &x.ReportsTo, &x.Scope,
		&x.Active, &x.MustChangePassword, &x.Version, &x.CreatedAt, &x.PersonID)
	if errors.Is(err, pgx.ErrNoRows) {
		return x, httpx.ErrNotFound
	}
	return x, err
}

var memberListSpec = listquery.Spec{
	Filters: map[string]listquery.Field{
		"role_id":    {Column: "m.role_id", Type: listquery.UUID},
		"active":     {Column: "m.active", Type: listquery.Bool},
		"reports_to": {Column: "m.reports_to", Type: listquery.UUID},
	},
	Sorts: map[string]listquery.Field{
		"created_at": {Column: "m.created_at", Type: listquery.Time},
		"name":       {Column: "u.name", Type: listquery.Text},
	},
	DefaultSort: "name",
	FuzzyColumn: "u.name",
	IDColumn:    "u.id",
}

func (m *orgModule) member(ctx context.Context, q db.Querier, org uuid.UUID, rawID string) (Member, error) {
	id, err := uuid.Parse(rawID)
	if err != nil {
		return Member{}, httpx.ErrNotFound
	}
	return scanMember(q.QueryRow(ctx, memberSelect+` WHERE m.user_id=$1 AND m.org_id=$2 AND m.deleted_at IS NULL`, id, org))
}

func (m *orgModule) listMembers(c fiber.Ctx) error {
	q, err := listquery.Parse(c.Query, memberListSpec)
	if err != nil {
		return httpx.Err(400, "invalid_query", err.Error())
	}
	sql, args := q.SQL(memberSelect, "m.org_id = $1 AND m.deleted_at IS NULL", httpx.OrgID(c))
	rows, err := m.d.DB.Query(c, sql, args...)
	if err != nil {
		return err
	}
	items, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (Member, error) { return scanMember(r) })
	if err != nil {
		return err
	}
	return c.JSON(listquery.MakePage(q, items, func(x Member) (any, string) {
		if q.SortColumn() == "m.created_at" {
			return x.CreatedAt, x.UserID.String()
		}
		return x.Name, x.UserID.String()
	}))
}

// directoryCodes may list the org's active members (id, name, title) to pick a person
// (absences, cover plans, task assignees) without the full members module (TODO 29).
var directoryCodes = []string{"members.view", "cover.create", "cover.edit", "tasks_assign.create", "tasks_assign.edit"}

// directory: GET /v1/org/directory — active members, name order, no usernames or roles.
func (m *orgModule) directory(c fiber.Ctx) error {
	a := perm.FromCtx(c)
	if !slices.ContainsFunc(directoryCodes, a.Can) {
		return httpx.ErrNotFound
	}
	rows, err := m.d.DB.Query(c, `SELECT u.id, u.name, m.title FROM memberships m JOIN users u ON u.id=m.user_id
		WHERE m.org_id=$1 AND m.active AND m.deleted_at IS NULL ORDER BY u.name, u.id LIMIT 2000`, httpx.OrgID(c))
	if err != nil {
		return err
	}
	type entry struct {
		ID    uuid.UUID `json:"id"`
		Name  string    `json:"name"`
		Title string    `json:"title"`
	}
	items, err := pgx.CollectRows(rows, pgx.RowToStructByPos[entry])
	if err != nil {
		return err
	}
	return c.JSON(fiber.Map{"items": items})
}

func (m *orgModule) getMember(c fiber.Ctx) error {
	x, err := m.member(c, m.d.DB, httpx.OrgID(c), c.Params("id"))
	if err != nil {
		return err
	}
	return c.JSON(x)
}

type memberInput struct {
	PersonID     *uuid.UUID  `json:"person_id"` // optional when adding: the worker who gets the login
	Name         *string     `json:"name" validate:"omitempty,min=1,max=100"`
	Login        *string     `json:"login"`
	Title        *string     `json:"title" validate:"omitempty,max=60"`
	RoleID       *uuid.UUID  `json:"role_id"`
	ReportsTo    *uuid.UUID  `json:"reports_to"`
	ClearReports bool        `json:"clear_reports_to"` // true = reports to nobody
	Scope        *perm.Scope `json:"scope"`
	ClearScope   bool        `json:"clear_scope"` // true = back to "all farms"
	Active       *bool       `json:"active"`
	AgeConfirmed bool        `json:"age_confirmed"`
	Version      *int        `json:"version"`
}

// checkRole verifies the role belongs to the org and that only owners hand out the owner role.
func (m *orgModule) checkRole(c fiber.Ctx, q db.Querier, roleID uuid.UUID) (bool, error) {
	r, err := m.role(c, q, httpx.OrgID(c), roleID.String())
	if errors.Is(err, httpx.ErrNotFound) {
		return false, &httpx.APIError{Status: 422, Code: "validation_failed", Message: "Unknown role", Fields: map[string]string{"role_id": "invalid"}}
	}
	if err != nil {
		return false, err
	}
	if r.IsOwner && !perm.FromCtx(c).IsOwner {
		return false, errOwnerOnly
	}
	if !perm.FromCtx(c).IsOwner {
		mine, err := m.own(c, q)
		if err != nil {
			return false, err
		}
		if beyond(mine, r) {
			return false, errBeyond
		}
	}
	return r.IsOwner, nil
}

func (m *orgModule) checkReportsTo(c fiber.Ctx, q db.Querier, id *uuid.UUID) error {
	if id == nil {
		return nil
	}
	if _, err := m.member(c, q, httpx.OrgID(c), id.String()); err != nil {
		return &httpx.APIError{Status: 422, Code: "validation_failed", Message: "Unknown member", Fields: map[string]string{"reports_to": "invalid"}}
	}
	return nil
}

func (m *orgModule) createMember(c fiber.Ctx) error {
	var in memberInput
	if err := httpx.Bind(c, &in); err != nil {
		return err
	}
	if (in.Name == nil && in.PersonID == nil) || in.Login == nil || in.RoleID == nil {
		return &httpx.APIError{Status: 422, Code: "validation_failed", Message: "Name, username and role are required",
			Fields: map[string]string{"name": "required", "login": "required", "role_id": "required"}}
	}
	if !in.AgeConfirmed {
		return &httpx.APIError{Status: 422, Code: "age_confirmation_required", Message: "Confirm the person is 18 or older",
			Fields: map[string]string{"age_confirmed": "required"}}
	}
	org, by := httpx.OrgID(c), httpx.UserID(c)
	tx, err := m.d.DB.Begin(c)
	if err != nil {
		return err
	}
	defer tx.Rollback(c) //nolint:errcheck
	if err := checkMemberLimit(c, tx, org); err != nil {
		return err
	}
	var code string
	if err := tx.QueryRow(c, `SELECT code FROM orgs WHERE id=$1`, org).Scan(&code); err != nil {
		return err
	}
	username, err := Username(code, *in.Login)
	if err != nil {
		return err
	}
	if _, err := m.checkRole(c, tx, *in.RoleID); err != nil {
		return err
	}
	if err := m.checkReportsTo(c, tx, in.ReportsTo); err != nil {
		return err
	}
	name := deref(in.Name, "")
	if in.PersonID != nil { // one of the workers: the login carries their name
		if name, err = workerForLogin(c, tx, org, *in.PersonID); err != nil {
			return err
		}
	}
	uid, pw, err := createAccount(c, tx, org, username, name, by)
	if err != nil {
		return err
	}
	if in.PersonID != nil {
		if _, err := tx.Exec(c, `UPDATE people SET user_id=$3, version=version+1, updated_by=$4 WHERE id=$1 AND org_id=$2`, *in.PersonID, org, uid, by); err != nil {
			return err
		}
	}
	if _, err := tx.Exec(c, `INSERT INTO memberships(org_id, user_id, role_id, scope, reports_to, title, created_by, updated_by)
		VALUES ($1,$2,$3,$4,$5,$6,$7,$7)`, org, uid, *in.RoleID, in.Scope, in.ReportsTo, deref(in.Title, ""), by); err != nil {
		return err
	}
	if err := history.Record(c, tx, history.Entry{OrgID: org, Entity: "memberships", EntityID: uid, Op: "create", By: by,
		Diff: map[string]any{"role_id": in.RoleID, "scope": in.Scope, "reports_to": in.ReportsTo}}); err != nil {
		return err
	}
	audit.Log(c, tx, m.d.Log, by, audit.TempPasswordIssued, m.d.IPHash(c), map[string]any{"target": uid})
	if err := tx.Commit(c); err != nil {
		return err
	}
	x, err := m.member(c, m.d.DB, org, uid.String())
	if err != nil {
		return err
	}
	c.Set(fiber.HeaderCacheControl, "no-store")
	return c.Status(201).JSON(fiber.Map{"member": x, "temporary_password": pw})
}

// within refuses a role change that adds a right the caller does not hold; rights the role already had may stay.
func (m *orgModule) within(c fiber.Ctx, was, now Role) error {
	if perm.FromCtx(c).IsOwner {
		return nil
	}
	mine, err := m.own(c, m.d.DB)
	if err != nil {
		return err
	}
	mine.Permissions = slices.Concat(mine.Permissions, was.Permissions)
	mine.SeeMoney = mine.SeeMoney || was.SeeMoney
	if was.Visibility == "all" {
		mine.Visibility = "all"
	}
	if beyond(mine, now) {
		return errBeyond
	}
	return nil
}

// workerForLogin returns the name of a worker who can be given a login: on the farm now, and without one yet.
func workerForLogin(c fiber.Ctx, tx pgx.Tx, org, id uuid.UUID) (string, error) {
	var name string
	var farm *uuid.UUID
	var active, taken bool
	err := tx.QueryRow(c, `SELECT left(p.name, 100), p.farm_id, p.active, EXISTS(SELECT 1 FROM memberships m WHERE m.org_id=p.org_id AND m.user_id=p.user_id AND m.deleted_at IS NULL)
		FROM people p WHERE p.id=$1 AND p.org_id=$2 AND p.deleted_at IS NULL FOR UPDATE OF p`, id, org).Scan(&name, &farm, &active, &taken)
	a := perm.FromCtx(c)
	outside := !a.IsOwner && a.Scope != nil && (farm == nil || !slices.Contains(a.Scope.Farms, *farm))
	if errors.Is(err, pgx.ErrNoRows) || (err == nil && (outside || !active)) {
		return "", &httpx.APIError{Status: 422, Code: "validation_failed", Message: "Choose one of the farm's workers", Fields: map[string]string{"person_id": "invalid"}}
	}
	if err != nil {
		return "", err
	}
	if taken {
		return "", &httpx.APIError{Status: 409, Code: "worker_has_login", Message: "This worker can already sign in", Fields: map[string]string{"person_id": "taken"}}
	}
	return name, nil
}

// errBeyond: nobody but an owner hands out, or manages someone with, more rights than they hold themselves.
var errBeyond = httpx.Err(403, "beyond_your_role", "This role can do more than yours. Ask an owner.")

// own loads the caller's role as stored: optional modules that are switched off still count as held.
func (m *orgModule) own(c fiber.Ctx, q db.Querier) (Role, error) {
	return m.role(c, q, httpx.OrgID(c), perm.FromCtx(c).RoleID.String())
}

// beyond reports whether r holds a right mine does not.
func beyond(mine, r Role) bool {
	if mine.IsOwner {
		return false
	}
	if r.IsOwner || (r.SeeMoney && !mine.SeeMoney) || (r.Visibility == "all" && mine.Visibility != "all") {
		return true
	}
	return slices.ContainsFunc(r.Permissions, func(code string) bool { return !slices.Contains(mine.Permissions, code) })
}

// guard applies the owner rules shared by update, reset and delete.
func (m *orgModule) guard(c fiber.Ctx, target Member) error {
	a := perm.FromCtx(c)
	if target.UserID == a.UserID {
		return errSelf
	}
	if target.IsOwner && !a.IsOwner {
		return errOwnerOnly
	}
	if a.IsOwner {
		return nil
	}
	mine, err := m.own(c, m.d.DB)
	if err != nil {
		return err
	}
	theirs, err := m.role(c, m.d.DB, a.OrgID, target.RoleID.String())
	if err != nil {
		return err
	}
	if beyond(mine, theirs) {
		return errBeyond
	}
	return nil
}

func lastOwner(ctx context.Context, q db.Querier, org, uid uuid.UUID) (bool, error) {
	var others int
	err := q.QueryRow(ctx, `SELECT count(*) FROM memberships m JOIN roles r ON r.id=m.role_id
		WHERE m.org_id=$1 AND m.user_id<>$2 AND r.is_owner AND m.active AND m.deleted_at IS NULL`, org, uid).Scan(&others)
	return others == 0, err
}

func (m *orgModule) updateMember(c fiber.Ctx) error {
	org, by := httpx.OrgID(c), httpx.UserID(c)
	var in memberInput
	if err := httpx.Bind(c, &in); err != nil {
		return err
	}
	if in.Version == nil {
		return &httpx.APIError{Status: 422, Code: "validation_failed", Message: "version is required", Fields: map[string]string{"version": "required"}}
	}
	tx, err := m.d.DB.Begin(c)
	if err != nil {
		return err
	}
	defer tx.Rollback(c) //nolint:errcheck
	cur, err := m.member(c, tx, org, c.Params("id"))
	if err != nil {
		return err
	}
	if err := m.guard(c, cur); err != nil {
		return err
	}
	if in.RoleID != nil {
		toOwner, err := m.checkRole(c, tx, *in.RoleID)
		if err != nil {
			return err
		}
		if cur.IsOwner && !toOwner {
			if last, err := lastOwner(c, tx, org, cur.UserID); err != nil || last {
				return errors.Join(err, errLastOwner)
			}
		}
	}
	if in.Active != nil && !*in.Active && cur.IsOwner {
		if last, err := lastOwner(c, tx, org, cur.UserID); err != nil || last {
			return errors.Join(err, errLastOwner)
		}
	}
	if in.ReportsTo != nil && *in.ReportsTo == cur.UserID {
		return &httpx.APIError{Status: 422, Code: "validation_failed", Message: "A member cannot report to themselves", Fields: map[string]string{"reports_to": "self"}}
	}
	if err := m.checkReportsTo(c, tx, in.ReportsTo); err != nil {
		return err
	}
	tag, err := tx.Exec(c, `UPDATE memberships SET role_id=coalesce($4,role_id), title=coalesce($5,title),
		reports_to=CASE WHEN $11 THEN NULL ELSE coalesce($6,reports_to) END, active=coalesce($7,active),
		scope=CASE WHEN $8 THEN NULL ELSE coalesce($9,scope) END, version=version+1, updated_by=$10
		WHERE user_id=$1 AND org_id=$2 AND version=$3 AND deleted_at IS NULL`,
		cur.UserID, org, *in.Version, in.RoleID, in.Title, in.ReportsTo, in.Active, in.ClearScope, in.Scope, by, in.ClearReports)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return c.Status(409).JSON(fiber.Map{"error": httpx.ErrConflict, "current": cur})
	}
	if in.Name != nil { // a login given to a worker: both carry the same name
		if _, err := tx.Exec(c, `UPDATE users SET name=$2 WHERE id=$1`, cur.UserID, *in.Name); err != nil {
			return err
		}
		if _, err := tx.Exec(c, `UPDATE people SET name=$3, version=version+1, updated_by=$4 WHERE org_id=$1 AND user_id=$2 AND deleted_at IS NULL AND name<>$3`,
			org, cur.UserID, *in.Name, by); err != nil {
			return err
		}
	}
	if in.Login != nil {
		var code string
		if err := tx.QueryRow(c, `SELECT code FROM orgs WHERE id=$1`, org).Scan(&code); err != nil {
			return err
		}
		username, err := Username(code, *in.Login)
		if err != nil {
			return err
		}
		if _, err := tx.Exec(c, `UPDATE users SET username=$2 WHERE id=$1 AND username<>$2`, cur.UserID, username); isUnique(err) {
			return errUsernameTaken
		} else if err != nil {
			return err
		}
	}
	if in.Active != nil && !*in.Active {
		if _, err := tx.Exec(c, `UPDATE sessions SET revoked_at=now() WHERE user_id=$1 AND revoked_at IS NULL`, cur.UserID); err != nil {
			return err
		}
	}
	if err := history.Record(c, tx, history.Entry{OrgID: org, Entity: "memberships", EntityID: cur.UserID, Op: "update", By: by,
		Diff: map[string]any{"role_id": in.RoleID, "title": in.Title, "reports_to": in.ReportsTo, "active": in.Active,
			"scope": in.Scope, "clear_scope": in.ClearScope, "name_changed": in.Name != nil, "login_changed": in.Login != nil}}); err != nil {
		return err
	}
	audit.Log(c, tx, m.d.Log, by, audit.MemberChanged, m.d.IPHash(c), map[string]any{"target": cur.UserID, "op": "update"})
	if err := tx.Commit(c); err != nil {
		return err
	}
	return m.getMember(c)
}

func (m *orgModule) resetMemberPassword(c fiber.Ctx) error {
	cur, err := m.member(c, m.d.DB, httpx.OrgID(c), c.Params("id"))
	if err != nil {
		return err
	}
	if err := m.guard(c, cur); err != nil {
		return err
	}
	pw, err := resetPassword(c, m.d.DB, cur.UserID)
	if err != nil {
		return err
	}
	audit.Log(c, m.d.DB, m.d.Log, httpx.UserID(c), audit.TempPasswordIssued, m.d.IPHash(c), map[string]any{"target": cur.UserID})
	c.Set(fiber.HeaderCacheControl, "no-store")
	return c.JSON(fiber.Map{"temporary_password": pw})
}

// deleteMember removes access. The person's records stay (they belong to the farm); the
// account is suspended and can be erased through the normal deletion flow.
func (m *orgModule) deleteMember(c fiber.Ctx) error {
	org, by := httpx.OrgID(c), httpx.UserID(c)
	tx, err := m.d.DB.Begin(c)
	if err != nil {
		return err
	}
	defer tx.Rollback(c) //nolint:errcheck
	cur, err := m.member(c, tx, org, c.Params("id"))
	if err != nil {
		return err
	}
	if err := m.guard(c, cur); err != nil {
		return err
	}
	if cur.IsOwner {
		if last, err := lastOwner(c, tx, org, cur.UserID); err != nil || last {
			return errors.Join(err, errLastOwner)
		}
	}
	if _, err := tx.Exec(c, `UPDATE memberships SET deleted_at=now(), active=false, version=version+1, updated_by=$3
		WHERE user_id=$1 AND org_id=$2`, cur.UserID, org, by); err != nil {
		return err
	}
	// the worker stays on the farm, free to get a new login later
	if _, err := tx.Exec(c, `UPDATE people SET user_id=NULL, version=version+1, updated_by=$3 WHERE org_id=$1 AND user_id=$2`, org, cur.UserID, by); err != nil {
		return err
	}
	if _, err := tx.Exec(c, `UPDATE users SET status='suspended' WHERE id=$1`, cur.UserID); err != nil {
		return err
	}
	if _, err := tx.Exec(c, `UPDATE sessions SET revoked_at=now() WHERE user_id=$1 AND revoked_at IS NULL`, cur.UserID); err != nil {
		return err
	}
	if err := history.Record(c, tx, history.Entry{OrgID: org, Entity: "memberships", EntityID: cur.UserID, Op: "delete", By: by}); err != nil {
		return err
	}
	audit.Log(c, tx, m.d.Log, by, audit.MemberChanged, m.d.IPHash(c), map[string]any{"target": cur.UserID, "op": "delete"})
	if err := tx.Commit(c); err != nil {
		return err
	}
	return c.SendStatus(204)
}

func deref[T any](p *T, def T) T {
	if p == nil {
		return def
	}
	return *p
}
