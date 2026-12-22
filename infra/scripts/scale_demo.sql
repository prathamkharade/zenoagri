-- Large-farm timing data (docs/TESTING.md): clones the demo org's records `copies` times (default 400, about 8 years:
-- ~44k activities, 35k lots, 22k sales, 171k journal lines, 426k history rows) so list/report endpoints can be timed
-- against years of history. THROWAWAY DATABASES ONLY: it turns triggers and FK checks off while copying.
--   copy k: new ids (md5 of old id + k, references between copied rows stay consistent), dates moved back by the
--   table's own date span x k (at least 7 days), unique text columns suffixed '-k'. Farm structure, people, items,
--   meters, accounts and settings are kept (one big farm with a long history, not 400 farms).
-- Note: cloned meter readings can share a timestamp (so "last reading" is ambiguous) and crop_batches.year is not
-- shifted (every cloned batch counts as this year): read the insights summary and meter numbers with that in mind.
-- Run: docker exec -i <db container> psql -U app -d <db> -q < infra/scripts/scale_demo.sql
\set ON_ERROR_STOP on
SET session_replication_role = replica;
SET maintenance_work_mem = '256MB';
CREATE TEMP TABLE kept_tables(t text PRIMARY KEY);
INSERT INTO kept_tables VALUES ('accounts'),('approval_rules'),('ask_usage'),('blocks'),('doc_counters'),('farms'),('features'),
 ('fields'),('fiscal_periods'),('ingest_counters'),('ingest_keys'),('interlocks'),('ledger_counters'),('memberships'),('roles'),
 ('users'),('people'),('parties'),('items'),('assets'),('devices'),('meters'),('animals'),('animal_groups'),('plots'),('plants'),
 ('vendor_connections'),('cover_plans'),('device_commands'),
 ('metric_facts'); -- a cache: POST /v1/insights/recompute rebuilds it
CREATE TEMP TABLE demo AS SELECT org_id AS id FROM activities GROUP BY 1 ORDER BY count(*) DESC LIMIT 1;
-- every id of a row that will be copied
CREATE TEMP TABLE cp(id uuid PRIMARY KEY);
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT c.relname FROM pg_class c JOIN pg_attribute a ON a.attrelid=c.oid AND a.attname='org_id'
      JOIN pg_attribute i ON i.attrelid=c.oid AND i.attname='id' AND i.atttypid='uuid'::regtype
      WHERE c.relkind IN ('r','p') AND c.relnamespace='public'::regnamespace AND NOT c.relispartition
        AND c.relname NOT IN (SELECT t FROM kept_tables) LOOP
    EXECUTE format('INSERT INTO cp SELECT id FROM %I WHERE org_id=(SELECT id FROM demo) ON CONFLICT DO NOTHING', r.relname);
  END LOOP;
END $$;
CREATE OR REPLACE FUNCTION pg_temp.m(v uuid, k int) RETURNS uuid LANGUAGE sql STABLE AS
  $f$ SELECT CASE WHEN v IS NOT NULL AND EXISTS (SELECT 1 FROM cp WHERE id=v) THEN md5(v::text || k)::uuid ELSE v END $f$;
DO $$
DECLARE r record; col record; cols text; exprs text; e text; n bigint; t0 timestamptz; uq text[];
  copies int := 400; sh int;
BEGIN
  FOR r IN SELECT c.relname FROM pg_class c JOIN pg_attribute a ON a.attrelid=c.oid AND a.attname='org_id'
      WHERE c.relkind IN ('r','p') AND c.relnamespace='public'::regnamespace AND NOT c.relispartition
        AND c.relname NOT IN (SELECT t FROM kept_tables) ORDER BY 1 LOOP
    -- text columns in a unique index get a -k suffix
    SELECT coalesce(array_agg(DISTINCT a.attname), '{}') INTO uq FROM pg_index x JOIN pg_attribute a ON a.attrelid=x.indrelid AND a.attnum = ANY(x.indkey)
      WHERE x.indrelid = r.relname::regclass AND x.indisunique AND a.atttypid IN ('text'::regtype, 'varchar'::regtype)
        AND NOT EXISTS (SELECT 1 FROM pg_constraint k WHERE k.conrelid = x.indrelid AND k.contype = 'c' AND a.attnum = ANY(k.conkey)
          AND pg_get_constraintdef(k.oid) !~ '^CHECK \(\(\(length');
    -- shift by the table's own date span (at least a week) so copies never collide on (thing, day)
    sh := 7;
    FOR col IN SELECT a.attname FROM pg_attribute a WHERE a.attrelid = r.relname::regclass AND a.attnum > 0 AND NOT a.attisdropped
        AND a.atttypid IN ('date'::regtype, 'timestamptz'::regtype) ORDER BY a.atttypid = 'date'::regtype DESC, a.attnum LIMIT 1 LOOP
      EXECUTE format('SELECT greatest(7, coalesce(ceil(extract(epoch FROM max(%1$I)::timestamptz - min(%1$I)::timestamptz) / 86400)::int + 1, 7)) FROM %2$I WHERE org_id = (SELECT id FROM demo)',
        col.attname, r.relname) INTO sh;
    END LOOP;
    cols := ''; exprs := '';
    FOR col IN SELECT a.attname, a.atttypid::regtype::text AS ty FROM pg_attribute a
        WHERE a.attrelid = r.relname::regclass AND a.attnum > 0 AND NOT a.attisdropped AND a.attgenerated = '' ORDER BY a.attnum LOOP
      e := CASE
        WHEN col.attname = 'org_id' THEN 'org_id'
        WHEN col.ty = 'uuid' THEN format('pg_temp.m(%I, k)', col.attname)
        WHEN col.ty = 'uuid[]' THEN format('coalesce((SELECT array_agg(pg_temp.m(x, k)) FROM unnest(%I) x), ''{}'')', col.attname)
        WHEN col.ty = 'date' THEN format('%I - %s*k', col.attname, sh)
        WHEN col.ty IN ('timestamp with time zone', 'timestamp without time zone') THEN format('%I - make_interval(days => %s*k)', col.attname, sh)
        WHEN col.attname = ANY(uq) THEN format('%I || ''-'' || k', col.attname)
        ELSE quote_ident(col.attname) END;
      cols := cols || CASE WHEN cols = '' THEN '' ELSE ', ' END || quote_ident(col.attname);
      exprs := exprs || CASE WHEN exprs = '' THEN '' ELSE ', ' END || e;
    END LOOP;
    t0 := clock_timestamp();
    BEGIN
      EXECUTE format('INSERT INTO %I (%s) SELECT %s FROM %I, generate_series(1, %s) k WHERE org_id = (SELECT id FROM demo)',
        r.relname, cols, exprs, r.relname, copies);
      GET DIAGNOSTICS n = ROW_COUNT;
      RAISE NOTICE '% +% rows (% s)', r.relname, n, round(extract(epoch FROM clock_timestamp() - t0)::numeric, 1);
    EXCEPTION WHEN others THEN
      RAISE NOTICE '% SKIPPED: %', r.relname, SQLERRM;
    END;
  END LOOP;
END $$;
SET session_replication_role = origin;
ANALYZE;
