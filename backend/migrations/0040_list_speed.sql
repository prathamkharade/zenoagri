-- 0040: list pages stay fast on a large farm (tested with ~8 years of history: 44k activities, 24k market prices).
-- late(j) returns j unchanged. Its high COST tells the planner to build each row's JSON only after ORDER BY …
-- LIMIT has picked the page: without it, a list whose order no index gives (shared + own market prices, filtered
-- lists) built the JSON, and ran its per-row subqueries, for every matching row before sorting (550 ms → 27 ms).
-- plpgsql so it is not inlined (an inlined SQL function would lose the cost).
CREATE FUNCTION late(j jsonb) RETURNS jsonb LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE COST 100000 AS $$
BEGIN
  RETURN j;
END $$;

-- loans list: "payments allocated to this loan" (allocations @> [{"loan_id": …}]) scanned every payment per loan
CREATE INDEX payments_allocations ON payments USING gin (allocations jsonb_path_ops) WHERE deleted_at IS NULL;

-- meter_use (0038) read every reading of the meter up to the end of the range, so each bill or solar month cost
-- more as the meter's history grew (≈ 6 ms a call after years of readings; the bills list 0.5 s, all bills 27 s).
-- Same result, reading only the range plus the one latest point before it (cumulative meters): raw readings still
-- win over the daily rollup of the same day. Uses readings_meter (org_id, meter_id, ts DESC) and reading_daily_pkey.
CREATE OR REPLACE FUNCTION meter_use(p_meter uuid, p_from date, p_to date) RETURNS numeric LANGUAGE plpgsql STABLE AS $$
DECLARE
  v_org uuid; v_cum boolean; v_z text; t0 timestamptz; t1 timestamptz;
  v_any boolean; v_last numeric; v_first numeric; v_sum numeric;
  rp_ts timestamptz; rp_v numeric; dp_day date; dp_v numeric;
BEGIN
  SELECT mt.org_id, mt.cumulative, co.timezone INTO v_org, v_cum, v_z
    FROM meters mt JOIN orgs o ON o.id = mt.org_id JOIN countries co ON co.code = o.country_code WHERE mt.id = p_meter;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  t0 := p_from::timestamp AT TIME ZONE v_z;
  t1 := (p_to + 1)::timestamp AT TIME ZONE v_z;
  -- the range: raw readings per org-local day, else that day's rollup
  WITH raw AS (SELECT (r.ts AT TIME ZONE v_z)::date AS day, (array_agg(r.value ORDER BY r.ts DESC))[1] AS last,
                      (array_agg(r.value ORDER BY r.ts))[1] AS first, sum(r.value) AS sum
                 FROM readings r WHERE r.org_id = v_org AND r.meter_id = p_meter AND r.deleted_at IS NULL
                  AND r.ts >= t0 AND r.ts < t1 GROUP BY 1),
  pts AS (SELECT * FROM raw
          UNION ALL
          SELECT d.day, d.last, d.first, d.sum FROM reading_daily d
           WHERE d.org_id = v_org AND d.meter_id = p_meter AND d.day BETWEEN p_from AND p_to
             AND NOT EXISTS (SELECT 1 FROM raw WHERE raw.day = d.day))
  SELECT count(*) > 0, (SELECT last FROM pts ORDER BY day DESC LIMIT 1), (SELECT first FROM pts ORDER BY day LIMIT 1), sum(sum)
    INTO v_any, v_last, v_first, v_sum FROM pts;
  IF NOT v_any THEN
    RETURN NULL;
  END IF;
  IF NOT v_cum THEN
    RETURN v_sum;
  END IF;
  -- cumulative: minus the last point before the range (latest raw reading or rollup, raw first on the same day),
  -- the raw one looked for in the 62 days before the range first, the whole history only if there is none
  SELECT r.ts, r.value INTO rp_ts, rp_v FROM readings r WHERE r.org_id = v_org AND r.meter_id = p_meter
     AND r.deleted_at IS NULL AND r.ts < t0 AND r.ts >= t0 - interval '62 days' ORDER BY r.ts DESC LIMIT 1;
  IF NOT FOUND THEN
    SELECT r.ts, r.value INTO rp_ts, rp_v FROM readings r WHERE r.org_id = v_org AND r.meter_id = p_meter
       AND r.deleted_at IS NULL AND r.ts < t0 ORDER BY r.ts DESC LIMIT 1;
  END IF;
  SELECT d.day, d.last INTO dp_day, dp_v FROM reading_daily d WHERE d.org_id = v_org AND d.meter_id = p_meter
     AND d.day < p_from ORDER BY d.day DESC LIMIT 1;
  IF rp_ts IS NOT NULL AND (dp_day IS NULL OR (rp_ts AT TIME ZONE v_z)::date >= dp_day) THEN
    RETURN v_last - rp_v;
  END IF;
  RETURN v_last - coalesce(dp_v, v_first);
END $$;
