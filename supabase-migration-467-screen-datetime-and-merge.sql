-- 467: (1) a "datetime" field type for screens that record a time of day (bookings, kick-offs, check-ins).
-- (2) When a company's trades share a screen code with different fields (506 codes, e.g. safety_incident),
-- the screen now carries every field: the first trade's version leads, other versions' extra fields are
-- appended as optional. Before, the other trades' fields were silently hidden.

CREATE OR REPLACE FUNCTION commerce.ir_clean(p_type jsonb, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $function$
DECLARE f jsonb; k text; v jsonb; out jsonb := '{}';
BEGIN
  FOR f IN SELECT * FROM jsonb_array_elements(coalesce(p_type->'fields', '[]')) LOOP
    k := f->>'key'; v := coalesce(p_data, '{}')->k;
    IF v IS NULL OR v = 'null'::jsonb OR v = '""'::jsonb THEN
      IF coalesce((f->>'required')::boolean, false) THEN RAISE EXCEPTION 'Fill in %', f->>'label'; END IF;
      CONTINUE;
    END IF;
    CASE f->>'type'
      WHEN 'number' THEN
        IF jsonb_typeof(v) = 'string' AND (v #>> '{}') ~ '^-?[0-9]+(\.[0-9]+)?$' THEN v := to_jsonb((v #>> '{}')::numeric); END IF;
        IF jsonb_typeof(v) <> 'number' THEN RAISE EXCEPTION '% must be a number', f->>'label'; END IF;
      WHEN 'check' THEN
        IF jsonb_typeof(v) = 'string' THEN v := to_jsonb(lower(v #>> '{}') IN ('true','yes','1','y','pass')); END IF;
        IF jsonb_typeof(v) <> 'boolean' THEN RAISE EXCEPTION '% must be yes or no', f->>'label'; END IF;
      WHEN 'date' THEN
        BEGIN v := to_jsonb(((v #>> '{}')::date)::text); EXCEPTION WHEN others THEN RAISE EXCEPTION '% must be a date', f->>'label'; END;
      WHEN 'datetime' THEN
        BEGIN v := to_jsonb(to_char((v #>> '{}')::timestamp, 'YYYY-MM-DD"T"HH24:MI'));
        EXCEPTION WHEN others THEN RAISE EXCEPTION '% must be a date and time', f->>'label'; END;
      WHEN 'select' THEN
        IF NOT (f->'options') ? (v #>> '{}') THEN RAISE EXCEPTION 'Choose a listed value for %', f->>'label'; END IF;
      ELSE
        v := to_jsonb(left(v #>> '{}', CASE WHEN f->>'type' = 'longtext' THEN 8000 ELSE 500 END));
    END CASE;
    out := out || jsonb_build_object(k, v);
  END LOOP;
  RETURN out;
END $function$;

CREATE OR REPLACE FUNCTION commerce.ir_types(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
BEGIN
  PERFORM commerce.ind3_reader(p_tenant);
  RETURN coalesce((
    WITH src AS (
      SELECT rt || jsonb_build_object('pack', x.code, 'pack_name', x.name, 'screen', true) t, c.ord src, x.name grp
      FROM core.tenant_classification tc
      CROSS JOIN LATERAL unnest(ARRAY[tc.primary_code] || coalesce(tc.secondary, '{}') || coalesce(tc.specializations, '{}'))
        WITH ORDINALITY c(code, ord)
      JOIN core.industry_taxonomy x ON x.code = c.code
      JOIN core.industry_screens s ON s.code = c.code
      CROSS JOIN LATERAL jsonb_array_elements(s.screens) rt
      WHERE tc.tenant_id = p_tenant
      UNION ALL
      SELECT rt || jsonb_build_object('pack', ip.code, 'pack_name', ip.name), 100000, ip.name
      FROM accounting.industry_packs ip
      CROSS JOIN LATERAL jsonb_array_elements(coalesce(ip.pack->'record_types', '[]')) rt
      WHERE ip.code IN (SELECT code FROM accounting.tenant_packs WHERE tenant_id = p_tenant AND kind = 'industry'
                        UNION SELECT code FROM core.tenant_industry WHERE tenant_id = p_tenant)
    ), ranked AS (
      SELECT t, src, grp, row_number() OVER (PARTITION BY t->>'code' ORDER BY src, grp) rn FROM src
    ), extra AS (
      -- fields that later versions of the same screen have and the leading version lacks
      SELECT code, jsonb_agg(f ORDER BY rn, ord) fields, jsonb_agg(DISTINCT pack_name) packs FROM (
        SELECT DISTINCT ON (r.t->>'code', e.f->>'key') r.t->>'code' code, (e.f - 'required') f, r.rn, e.ord, r.t->>'pack_name' pack_name
        FROM ranked r
        JOIN ranked b ON b.rn = 1 AND b.t->>'code' = r.t->>'code'
        CROSS JOIN LATERAL jsonb_array_elements(r.t->'fields') WITH ORDINALITY e(f, ord)
        WHERE r.rn > 1
          AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(b.t->'fields') bf WHERE bf->>'key' = e.f->>'key')
        ORDER BY r.t->>'code', e.f->>'key', r.rn, e.ord) z
      GROUP BY code
    )
    SELECT jsonb_agg(
      CASE WHEN x.code IS NULL THEN b.t
        ELSE b.t || jsonb_build_object('fields', (b.t->'fields') || x.fields, 'merged_from', x.packs) END
      ORDER BY b.src, b.grp, b.t->>'name')
    FROM ranked b LEFT JOIN extra x ON x.code = b.t->>'code'
    WHERE b.rn = 1), '[]');
END $function$;
