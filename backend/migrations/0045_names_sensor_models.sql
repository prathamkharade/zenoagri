-- 0045: a farm edits and deletes the crop, pest and animal names it added; sensor models can be deleted.

-- 'deleted': a farm's own name taken off its lists. The row stays, so older (deleted) records that name it still read.
ALTER TABLE catalog_items DROP CONSTRAINT catalog_items_status_check;
ALTER TABLE catalog_items ADD CONSTRAINT catalog_items_status_check
  CHECK (status IN ('private','pending','approved','rejected','merged','deleted'));
ALTER TABLE catalog_items DROP CONSTRAINT catalog_items_farm_private;
ALTER TABLE catalog_items ADD CONSTRAINT catalog_items_farm_private
  CHECK (origin_org_id IS NULL OR status IN ('private','merged','deleted'));

-- who may add names may correct them; Partner and Manager (who hold every farm right) may delete them
UPDATE roles SET permissions = array_append(permissions, 'catalog.edit'), version = version + 1
  WHERE NOT is_owner AND 'catalog.create' = ANY(permissions) AND NOT 'catalog.edit' = ANY(permissions);
UPDATE roles SET permissions = array_append(permissions, 'catalog.delete'), version = version + 1
  WHERE NOT is_owner AND name IN ('Partner','Manager') AND 'catalog.edit' = ANY(permissions) AND NOT 'catalog.delete' = ANY(permissions);

-- the models that come with the app (the simulator and the add-sensor forms know them): switched off, never deleted
ALTER TABLE sensor_models ADD COLUMN built_in boolean NOT NULL DEFAULT false;
UPDATE sensor_models SET built_in = true;
