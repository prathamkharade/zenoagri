-- 0041_places: exact places (farm → block → field → plot) for machines, meters, sensors and records.
-- A machine keeps its own place (a pump may serve one field; a tractor stays empty = the whole farm). Meters and
-- sensors keep their single target, which may now also be a block; one fitted on a machine or a well takes that
-- machine's or well's place, so moving the pump moves its meter too. Incidents, waste and ecology records gain
-- block and plot next to farm and field. No personal data.

ALTER TABLE assets ADD COLUMN block_id uuid REFERENCES blocks(id),
                   ADD COLUMN field_id uuid REFERENCES fields(id),
                   ADD COLUMN plot_id  uuid REFERENCES plots(id);
CREATE INDEX assets_block ON assets(org_id, block_id) WHERE block_id IS NOT NULL AND deleted_at IS NULL;

ALTER TABLE devices DROP CONSTRAINT devices_target_type_check;
ALTER TABLE devices ADD CONSTRAINT devices_target_type_check
  CHECK (target_type IN ('feature','block','field','plot','asset','animal','animal_group','trip'));
ALTER TABLE meters DROP CONSTRAINT meters_target_type_check;
ALTER TABLE meters ADD CONSTRAINT meters_target_type_check
  CHECK (target_type IN ('feature','block','field','plot','asset','animal','animal_group','trip'));

ALTER TABLE incidents       ADD COLUMN block_id uuid REFERENCES blocks(id), ADD COLUMN plot_id uuid REFERENCES plots(id);
ALTER TABLE waste_records   ADD COLUMN block_id uuid REFERENCES blocks(id), ADD COLUMN plot_id uuid REFERENCES plots(id);
ALTER TABLE ecology_records ADD COLUMN block_id uuid REFERENCES blocks(id), ADD COLUMN plot_id uuid REFERENCES plots(id);
UPDATE incidents t       SET block_id = f.block_id FROM fields f WHERE f.id = t.field_id;
UPDATE waste_records t   SET block_id = f.block_id FROM fields f WHERE f.id = t.field_id;
UPDATE ecology_records t SET block_id = f.block_id FROM fields f WHERE f.id = t.field_id;

-- "Home farm › North › Field 2 › Plot A": only live places are named; NULL without any.
CREATE FUNCTION place_name(p_farm uuid, p_block uuid, p_field uuid, p_plot uuid) RETURNS text LANGUAGE sql STABLE PARALLEL SAFE AS $$
  SELECT nullif(concat_ws(' › ',
    (SELECT name FROM farms  WHERE id = p_farm  AND deleted_at IS NULL),
    (SELECT name FROM blocks WHERE id = p_block AND deleted_at IS NULL),
    (SELECT name FROM fields WHERE id = p_field AND deleted_at IS NULL),
    (SELECT name FROM plots  WHERE id = p_plot  AND deleted_at IS NULL)), '')
$$;

-- The block/field/plot of a meter's or sensor's target; no row for animals, trips or no target (= the whole farm).
CREATE FUNCTION target_place(p_type text, p_id uuid) RETURNS TABLE(block_id uuid, field_id uuid, plot_id uuid)
LANGUAGE sql STABLE PARALLEL SAFE AS $$
  SELECT x.id, NULL::uuid, NULL::uuid        FROM blocks x   WHERE p_type = 'block'   AND x.id = p_id
  UNION ALL SELECT x.block_id, x.id, NULL    FROM fields x   WHERE p_type = 'field'   AND x.id = p_id
  UNION ALL SELECT x.block_id, x.field_id, x.id       FROM plots x    WHERE p_type = 'plot'    AND x.id = p_id
  UNION ALL SELECT x.block_id, x.field_id, x.plot_id  FROM features x WHERE p_type = 'feature' AND x.id = p_id
  UNION ALL SELECT x.block_id, x.field_id, x.plot_id  FROM assets x   WHERE p_type = 'asset'   AND x.id = p_id
$$;

-- What the API adds to a meter or sensor: its place ids, place_name, and target_name when it is fitted on something.
CREATE FUNCTION target_info(p_farm uuid, p_type text, p_id uuid) RETURNS jsonb LANGUAGE sql STABLE PARALLEL SAFE AS $$
  SELECT jsonb_build_object('block_id', p.block_id, 'field_id', p.field_id, 'plot_id', p.plot_id,
    'place_name', place_name(p_farm, p.block_id, p.field_id, p.plot_id),
    'target_name', CASE p_type
      WHEN 'feature' THEN (SELECT name FROM features WHERE id = p_id)
      WHEN 'asset' THEN (SELECT name FROM assets WHERE id = p_id)
      WHEN 'animal' THEN (SELECT tag FROM animals WHERE id = p_id)
      WHEN 'animal_group' THEN (SELECT name FROM animal_groups WHERE id = p_id)
      WHEN 'trip' THEN (SELECT code FROM trips WHERE id = p_id) END)
  FROM (SELECT 1) one LEFT JOIN target_place(p_type, p_id) p ON true
$$;
