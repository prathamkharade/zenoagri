-- 0044 (M16): what is still missing to correct or delete every record.

-- ---------------------------------------------------------------- goods receipts: which stock entry a line made
-- Correcting or deleting a receipt changes exactly its own stock entries. Old lines are matched by item, quantity and date.
ALTER TABLE purchase_receipt_lines ADD COLUMN stock_move_id uuid REFERENCES stock_moves(id) ON DELETE SET NULL;
UPDATE purchase_receipt_lines rl SET stock_move_id = m.id
  FROM (SELECT l.id, g.purchase_id, pl.item_id, l.qty_received - l.qty_rejected AS q, g.date,
          row_number() OVER (PARTITION BY g.purchase_id, pl.item_id, l.qty_received - l.qty_rejected, g.date ORDER BY g.id, l.id) AS n
        FROM purchase_receipt_lines l JOIN purchase_receipts g ON g.id = l.receipt_id JOIN purchase_lines pl ON pl.id = l.purchase_line_id) x
  JOIN (SELECT id, ref_id, item_id, qty, date, row_number() OVER (PARTITION BY ref_id, item_id, qty, date ORDER BY id) AS n
        FROM stock_moves WHERE ref_entity = 'purchases' AND kind = 'purchase_in') m
    ON m.ref_id = x.purchase_id AND m.item_id = x.item_id AND m.qty = x.q AND m.date = x.date AND m.n = x.n
  WHERE rl.id = x.id AND x.q > 0;
CREATE INDEX purchase_receipt_lines_move ON purchase_receipt_lines(stock_move_id) WHERE stock_move_id IS NOT NULL;

-- ---------------------------------------------------------------- lots: undoing a store change needs the store before it
ALTER TABLE lot_moves ADD COLUMN from_store uuid REFERENCES features(id);
UPDATE lot_moves t SET from_store = x.prev
  FROM (SELECT id, lag(store_id) OVER (PARTITION BY lot_id ORDER BY created_at, id) AS prev FROM lot_moves WHERE kind = 'store') x
  WHERE x.id = t.id AND x.prev IS NOT NULL;

-- a split keeps its parent's stock item (a sale of the split lot must take from the same stock)
UPDATE lots c SET item_id = p.item_id FROM lots p
  WHERE c.item_id IS NULL AND cardinality(c.parent_ids) = 1 AND p.id = c.parent_ids[1] AND p.item_id IS NOT NULL
    AND c.deleted_at IS NULL AND NOT EXISTS (SELECT 1 FROM sale_lines sl WHERE sl.lot_id = c.id)
    AND NOT EXISTS (SELECT 1 FROM lot_moves m WHERE m.lot_id = c.id);

-- ---------------------------------------------------------------- sensor readings: a corrected value keeps what was sent
ALTER TABLE readings ADD COLUMN raw_value numeric;
COMMENT ON COLUMN readings.raw_value IS 'what the sensor sent, when a person corrected the value; null = never corrected';

-- a machine's hour meter follows a corrected reading or task line, when that entry had set it
CREATE FUNCTION asset_hours_fix(p_asset uuid, p_old numeric, p_new numeric) RETURNS void LANGUAGE sql AS $$
  UPDATE assets a SET version = a.version + 1, hour_meter = greatest(p_new,
      (SELECT max(r.value) FROM readings r JOIN meters mt ON mt.id = r.meter_id
        WHERE mt.target_type = 'asset' AND mt.target_id = a.id AND mt.kind = 'machine_hours' AND mt.deleted_at IS NULL
          AND r.org_id = a.org_id AND r.deleted_at IS NULL),
      (SELECT max(x.meter_end) FROM activity_machine x JOIN activities t ON t.id = x.activity_id
        WHERE x.asset_id = a.id AND x.deleted_at IS NULL AND t.deleted_at IS NULL AND t.status = 'done'))
  WHERE a.id = p_asset AND a.hour_meter = p_old AND p_new < p_old
$$;

-- ---------------------------------------------------------------- pump commands: taken off the list, never erased
ALTER TABLE device_commands ADD COLUMN hidden_at timestamptz; -- who: record_history

-- ---------------------------------------------------------------- journals: one that never reached the books can go
CREATE OR REPLACE FUNCTION journal_immutable() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF ledger_purging() THEN
    RETURN coalesce(NEW, OLD);
  END IF;
  IF TG_OP = 'DELETE' THEN
    -- waiting for approval or rejected: it was never in the books
    IF TG_TABLE_NAME = 'journal_entries' THEN
      IF OLD.status IN ('pending','rejected') THEN RETURN OLD; END IF;
    ELSIF EXISTS (SELECT 1 FROM journal_entries e WHERE e.id = OLD.entry_id AND e.status IN ('pending','rejected')) THEN
      RETURN OLD;
    END IF;
    RAISE EXCEPTION 'journal rows are never deleted; post a reversal' USING ERRCODE = 'AN002';
  END IF;
  IF TG_TABLE_NAME = 'journal_lines' THEN
    RAISE EXCEPTION 'journal lines are immutable' USING ERRCODE = 'AN002';
  END IF;
  -- entries: only the reversal link and the approval status of a pending manual journal may change
  IF (NEW.org_id, NEW.no, NEW.date, NEW.narration, NEW.source_entity, NEW.source_id, NEW.source_event, NEW.reverses)
     IS DISTINCT FROM (OLD.org_id, OLD.no, OLD.date, OLD.narration, OLD.source_entity, OLD.source_id, OLD.source_event, OLD.reverses)
     OR (NEW.status IS DISTINCT FROM OLD.status AND OLD.status <> 'pending')
     OR (OLD.reversed_by IS NOT NULL AND NEW.reversed_by IS DISTINCT FROM OLD.reversed_by) THEN
    RAISE EXCEPTION 'journal entries are immutable once posted' USING ERRCODE = 'AN002';
  END IF;
  RETURN NEW;
END $$;

-- ---------------------------------------------------------------- roles: alerts can be removed from the list
UPDATE roles SET permissions = array_append(permissions, 'alerts.delete'), version = version + 1
  WHERE NOT is_owner AND name IN ('Partner','Manager') AND 'alerts.edit' = ANY(permissions) AND NOT 'alerts.delete' = ANY(permissions);

-- ---------------------------------------------------------------- reference data the app's own code reads: never deleted
-- Every list so far fills a field of a form; the values and units below are looked up by code.
ALTER TABLE lookup_lists ADD COLUMN built_in boolean NOT NULL DEFAULT false;
ALTER TABLE lookup_values ADD COLUMN built_in boolean NOT NULL DEFAULT false;
ALTER TABLE units ADD COLUMN built_in boolean NOT NULL DEFAULT false;
UPDATE lookup_lists SET built_in = true WHERE key IN ('field_status','soil_type','irrigation_method','season','feature_type',
  'growth_stage','ownership','slope','drainage','conservation_practice','blocked_reason','activity_type','planting_method',
  'item_category','job','skill','expense_category','grade','asset_type','test_param','document_type','absence_reason',
  'waste_stream','waste_method','cert_type','animal_purpose','animal_exit_reason','visit_purpose');
UPDATE lookup_values SET built_in = true WHERE
     (list_key = 'activity_type' AND code IN ('maintenance','repair','irrigation','harvest','spray','feeding'))
  OR (list_key = 'feature_type' AND code IN ('well','borewell','tank','pond','canal','river','pasture'))
  OR (list_key = 'asset_type' AND code IN ('tool','other')) OR (list_key = 'item_category' AND code = 'tool')
  OR (list_key = 'expense_category' AND code = 'electricity') OR (list_key = 'waste_method' AND code = 'burn') OR list_key = 'test_param';
UPDATE units SET built_in = true WHERE to_base = 1 OR code IN ('g','quintal','t','ml','m3','mm','ha','acre','pack');
