-- 0042: plant grid row numbers and side texts, editable stock entries, farm-added catalogue items stay private.
-- No new personal data.

-- ---------------------------------------------------------------- plant codes
-- prefix-Rrr-ppp. lpad() alone cuts longer numbers ("100" → "10"), so rows from 100 and plants from 1000 got a
-- wrong, repeated code. Even rows count from the other end with snake numbering.
CREATE FUNCTION plant_code(p_prefix text, p_row int, p_pos int, p_len int, p_snake boolean) RETURNS text
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT p_prefix || '-R' || lpad(p_row::text, greatest(2, length(p_row::text)), '0') || '-' ||
         lpad(n::text, greatest(3, length(n::text)), '0')
  FROM (SELECT CASE WHEN p_snake AND p_row % 2 = 0 THEN p_len - p_pos + 1 ELSE p_pos END AS n) x
$$;

UPDATE plants p SET code = plant_code(regexp_replace(p.code, '-R[0-9]+-[0-9]+$', ''), p.row_no, p.pos_no, l.len,
                                      coalesce(t.layout->>'numbering', '') = 'snake')
FROM plots t, (SELECT plot_id, row_no, max(pos_no) AS len FROM plants WHERE deleted_at IS NULL GROUP BY 1, 2) l
WHERE t.id = p.plot_id AND l.plot_id = p.plot_id AND l.row_no = p.row_no AND p.deleted_at IS NULL
  AND (p.row_no >= 100 OR p.pos_no >= 1000 OR l.len >= 1000);

COMMENT ON COLUMN plots.layout IS '{rows, per_row, row_lengths[], row_spacing, plant_spacing, stagger, numbering ltr|snake, code_prefix, row1 top|bottom (where row 1 is drawn, default top), label_top, label_bottom (what is on that side: "Near the bandh")}';

-- ---------------------------------------------------------------- stock entries can be corrected
-- A manual entry (no ref_entity) may be edited or deleted; every change is kept in record_history of the item.
ALTER TABLE stock_moves
  ADD COLUMN version    int NOT NULL DEFAULT 1,
  ADD COLUMN updated_at timestamptz,
  ADD COLUMN updated_by uuid;

-- ---------------------------------------------------------------- catalogue: what a farm adds is its own
-- No more review queue: farms name things their own way, which means nothing to other farms.
UPDATE catalog_items SET status = 'private', version = version + 1
  WHERE origin_org_id IS NOT NULL AND status NOT IN ('private', 'merged');
ALTER TABLE catalog_items ADD CONSTRAINT catalog_items_farm_private
  CHECK (origin_org_id IS NULL OR status IN ('private', 'merged'));
