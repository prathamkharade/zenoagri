-- ---------------------------------------------------------------- input products leave the shared catalogue
-- Farmers record what they spray or spread from their own store items (activity inputs). The separate list of
-- input products (and what hung on it: label PHI/REI, maximum dose, registration status) is gone.

-- keep what old spray records said: the name and dose move into the task's notes
UPDATE activities a SET notes = left(concat_ws(E'\n', nullif(a.notes, ''),
    'Sprayed: ' || ci.name || CASE WHEN jsonb_typeof(a.chem->'dose') = 'number'
      THEN ', ' || concat_ws(' ', a.chem->>'dose', a.chem->>'dose_unit') ELSE '' END), 4000)
  FROM catalog_items ci
  WHERE a.chem ? 'product_id' AND ci.id::text = a.chem->>'product_id';
UPDATE activities SET chem = CASE WHEN chem->'ppe_confirmed' = 'true' THEN '{"ppe_confirmed": true}'::jsonb ELSE '{}'::jsonb END
  WHERE chem <> '{}' AND chem <> '{"ppe_confirmed": true}';
DROP INDEX activities_chem;
COMMENT ON COLUMN activities.chem IS '{ppe_confirmed}: protective gear confirmed when a spray was marked done';

UPDATE alerts SET status = 'resolved', resolved_at = now(), version = version + 1
  WHERE rule IN ('phi_window', 'rei_active') AND status <> 'resolved';

ALTER TABLE items DROP COLUMN catalog_id;
UPDATE catalog_items SET merged_into = NULL, parent_id = NULL, status = CASE WHEN origin_org_id IS NULL THEN 'approved' ELSE 'private' END
  WHERE kind IN ('fertilizer','pesticide','fungicide','herbicide','bio_input','seed');
DELETE FROM catalog_items WHERE kind IN ('fertilizer','pesticide','fungicide','herbicide','bio_input','seed');
ALTER TABLE catalog_items DROP CONSTRAINT catalog_items_kind_check;
ALTER TABLE catalog_items ADD CONSTRAINT catalog_items_kind_check CHECK (kind IN ('crop','variety','rootstock',
  'machine_model','equipment','pest','disease','weed','pollinator','species','breed'));
ALTER TABLE catalog_items DROP COLUMN reg_status;

-- ---------------------------------------------------------------- worker money entries can be corrected
-- An entry may be edited or deleted; every change is kept in record_history and the books re-post it.
ALTER TABLE worker_ledger ADD COLUMN deleted_at timestamptz;
CREATE OR REPLACE VIEW worker_balance AS
  SELECT person_id, org_id, sum(effect) AS balance
  FROM worker_ledger WHERE status = 'posted' AND deleted_at IS NULL GROUP BY person_id, org_id;

CREATE OR REPLACE FUNCTION ledger_sync_worker_ledger(p_id uuid) RETURNS int LANGUAGE plpgsql AS $$
DECLARE w worker_ledger; v_other text; v_amt numeric; v_lines jsonb := '[]';
BEGIN
  SELECT * INTO w FROM worker_ledger WHERE id = p_id;
  IF w.id IS NULL THEN RETURN 0; END IF;
  IF w.deleted_at IS NULL AND w.status = 'posted' AND w.effect <> 0 THEN
    v_other := CASE WHEN w.kind IN ('wage_earned','bonus') THEN 'wages'
                    WHEN w.kind IN ('wage_paid','advance','loan','repayment') THEN ledger_cash_key(w.method)
                    ELSE 'worker_adjust' END;
    v_amt := abs(w.effect);
    IF w.effect > 0 THEN
      v_lines := jsonb_build_array(ledger_line('workers', v_amt, 0, NULL, w.person_id), ledger_line(v_other, 0, v_amt));
    ELSE
      v_lines := jsonb_build_array(ledger_line(v_other, v_amt, 0), ledger_line('workers', 0, v_amt, NULL, w.person_id));
    END IF;
  END IF;
  RETURN ledger_post(w.org_id, 'worker_ledger', w.id, 'posted', w.date, 'Worker: ' || replace(w.kind, '_', ' '), v_lines);
END $$;

-- ---------------------------------------------------------------- roles: only permissions that do something
-- Exports exist for activities, harvest, sales, expenses, livestock, the books and reports; approvals are decided with
-- approvals.approve alone. The other export/approve codes were never checked anywhere.
UPDATE roles r SET permissions = x.p, version = version + 1
  FROM (SELECT id, coalesce(array_agg(c ORDER BY o) FILTER (WHERE NOT (
          (c LIKE '%.export' AND c NOT IN ('activities.export','harvest.export','sales.export','expenses.export','livestock.export','ledger.export','reports.export'))
          OR (c LIKE '%.approve' AND c NOT IN ('approvals.approve','ledger.approve')))), '{}') AS p
        FROM roles, unnest(permissions) WITH ORDINALITY AS u(c, o) GROUP BY id) x
  WHERE x.id = r.id AND x.p <> r.permissions;
