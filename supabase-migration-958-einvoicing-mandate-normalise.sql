-- 958: One spelling for e-invoicing mandates across the 214 country packs.
-- The pack validator (116) allows live | phased | planned | none | unknown, but the data held ten spellings,
-- and seven packs (FI, GT, ID, PY, RO, SG, TR) stored einvoicing as a broken JSON string (trailing comma), so
-- their mandate, system and format were invisible to every reader. This repairs those seven and maps the rest:
--   none_confirmed, none known -> none;  mandatory -> live;  missing/null -> unknown;
--   free text (TJ) -> unknown, with the text kept in einvoicing.mandate_note.
-- No mandate is guessed: anything not stated in the pack becomes unknown.

-- 1. Repair the packs whose einvoicing is a JSON string
UPDATE accounting.country_packs
SET pack = jsonb_set(pack, '{einvoicing}',
      regexp_replace(regexp_replace(pack->>'einvoicing', ',\s*"\s*\}\s*\]?\s*$', '}'), '\]\s*$', '')::jsonb),
    updated_at = now()
WHERE jsonb_typeof(pack->'einvoicing') = 'string';

-- 2. Map every spelling onto the five allowed values
UPDATE accounting.country_packs
SET pack = jsonb_set(
      CASE WHEN pack #>> '{einvoicing,mandate}' IS NOT NULL
             AND pack #>> '{einvoicing,mandate}' NOT IN ('live', 'phased', 'planned', 'none', 'unknown',
                                                        'none_confirmed', 'none known', 'mandatory')
           THEN jsonb_set(pack, '{einvoicing,mandate_note}', to_jsonb(pack #>> '{einvoicing,mandate}'))
           ELSE pack END,
      '{einvoicing,mandate}',
      to_jsonb(CASE
        WHEN pack #>> '{einvoicing,mandate}' IN ('live', 'phased', 'planned', 'none', 'unknown') THEN pack #>> '{einvoicing,mandate}'
        WHEN pack #>> '{einvoicing,mandate}' IN ('none_confirmed', 'none known') THEN 'none'
        WHEN pack #>> '{einvoicing,mandate}' = 'mandatory' THEN 'live'
        ELSE 'unknown' END)),
    updated_at = now()
WHERE jsonb_typeof(pack->'einvoicing') = 'object'
  AND (pack #>> '{einvoicing,mandate}' IS NULL
       OR pack #>> '{einvoicing,mandate}' NOT IN ('live', 'phased', 'planned', 'none', 'unknown'));

-- 3. Packs with no einvoicing object at all get an explicit unknown
UPDATE accounting.country_packs
SET pack = jsonb_set(pack, '{einvoicing}', '{"mandate": "unknown", "system": null, "format": null, "from": null, "aggregator_supported": null}'::jsonb),
    updated_at = now()
WHERE pack->'einvoicing' IS NULL OR jsonb_typeof(pack->'einvoicing') NOT IN ('object');

-- 4. Keep it that way: new or edited packs must use one of the five values
ALTER TABLE accounting.country_packs DROP CONSTRAINT IF EXISTS country_packs_einvoicing_mandate_check;
ALTER TABLE accounting.country_packs ADD CONSTRAINT country_packs_einvoicing_mandate_check
  CHECK (jsonb_typeof(pack->'einvoicing') = 'object'
         AND coalesce(pack #>> '{einvoicing,mandate}', 'unknown') IN ('live', 'phased', 'planned', 'none', 'unknown'));
