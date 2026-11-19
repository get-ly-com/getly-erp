-- 468: shared screens (same code in several of a company's trades) now accept every version's list options,
-- and a field is required only when every version requires it. Found by the full screen test: 120 of 7,928
-- saves were refused because the leading trade's options or required fields overrode the other trade's.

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
      SELECT t, src, grp, row_number() OVER (PARTITION BY t->>'code' ORDER BY src, grp) rn,
        count(*) OVER (PARTITION BY t->>'code') versions FROM src
    ), allf AS (
      SELECT r.t->>'code' code, e.f->>'key' k, e.f, r.rn, e.ord FROM ranked r
      CROSS JOIN LATERAL jsonb_array_elements(r.t->'fields') WITH ORDINALITY e(f, ord) WHERE r.versions > 1
    ), keyinfo AS (
      SELECT a.code, a.k,
        (SELECT jsonb_agg(DISTINCT o) FROM allf a2, jsonb_array_elements(coalesce(a2.f->'options', '[]')) o WHERE a2.code = a.code AND a2.k = a.k) opts,
        count(*) FILTER (WHERE coalesce((a.f->>'required')::boolean, false)) = max(r.versions) all_required
      FROM allf a JOIN ranked r ON r.t->>'code' = a.code AND r.rn = 1 GROUP BY a.code, a.k
    ), extra AS (
      SELECT code, jsonb_agg(f ORDER BY rn, ord) fields, jsonb_agg(DISTINCT pack_name) packs FROM (
        SELECT DISTINCT ON (r.t->>'code', e.f->>'key') r.t->>'code' code, (e.f - 'required') f, r.rn, e.ord, r.t->>'pack_name' pack_name
        FROM ranked r
        JOIN ranked b ON b.rn = 1 AND b.t->>'code' = r.t->>'code'
        CROSS JOIN LATERAL jsonb_array_elements(r.t->'fields') WITH ORDINALITY e(f, ord)
        WHERE r.rn > 1
          AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(b.t->'fields') bf WHERE bf->>'key' = e.f->>'key')
        ORDER BY r.t->>'code', e.f->>'key', r.rn, e.ord) z
      GROUP BY code
    ), basef AS (
      SELECT b.t->>'code' code, jsonb_agg(
        CASE WHEN ki.k IS NULL THEN f
          ELSE (f - 'required' - 'options')
            || CASE WHEN ki.all_required THEN '{"required":true}'::jsonb ELSE '{}'::jsonb END
            || CASE WHEN f ? 'options' THEN jsonb_build_object('options', coalesce(ki.opts, f->'options')) ELSE '{}'::jsonb END END
        ORDER BY ord) fields
      FROM ranked b CROSS JOIN LATERAL jsonb_array_elements(b.t->'fields') WITH ORDINALITY e(f, ord)
      LEFT JOIN keyinfo ki ON ki.code = b.t->>'code' AND ki.k = f->>'key'
      WHERE b.rn = 1 AND b.versions > 1 GROUP BY b.t->>'code'
    )
    SELECT jsonb_agg(
      CASE WHEN b.versions = 1 THEN b.t
        ELSE b.t || jsonb_build_object('fields', bf.fields || coalesce(x.fields, '[]'), 'merged_from', coalesce(x.packs, '[]')) END
      ORDER BY b.src, b.grp, b.t->>'name')
    FROM ranked b LEFT JOIN extra x ON x.code = b.t->>'code' LEFT JOIN basef bf ON bf.code = b.t->>'code'
    WHERE b.rn = 1), '[]');
END $function$;
