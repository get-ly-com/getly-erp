-- 1603: Country rule check.
-- For every country a company trades in (Countries page) or has installed a pack for, compare the rates the
-- company actually uses with the latest country pack: sales tax rates in the tax engine, withholding rules,
-- and the corporate tax rate. Lists rates that differ, pack rates the company does not have, rules the latest
-- pack no longer lists, rate changes the pack says start later, and packs updated after they were installed.
-- Read only: it never changes a rate. Installing a pack keeps existing rates, so this is how a company sees
-- that a pack was corrected after it installed it. Rules only, no AI, and it reports the pack's own status
-- (verified or starter) and source count; it never marks anything verified.
-- Rebuilt from the Nov 26-27 "autonomous regulatory agents / network intelligence" idea (the drafts made new
-- schemas, fake ML scores and tax-authority auto-filing with no membership checks).
-- Additive only: one new function. Undo: supabase/rollback/1603_country_rule_check_down.sql

create function core.country_rule_check(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_out jsonb := '[]'::jsonb;
  v_home text;
  v_cit_country text;
  v_cit numeric;
  c record;
  v_diffs jsonb;
  v_prefix text;
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid()) then
    raise exception 'Not found';
  end if;

  select t.country into v_home from core.tenant_countries t where t.tenant_id = p_tenant and t.is_home limit 1;
  -- corporate tax is one rate per company: compare it with the home country, or the only installed country
  v_cit_country := coalesce(v_home,
    (select min(tp.code) from accounting.tenant_packs tp where tp.tenant_id = p_tenant and tp.kind = 'country'
      having count(*) = 1));
  select s.corporate_rate into v_cit from accounting.tax_settings s where s.tenant_id = p_tenant;

  for c in
    select x.code,
      coalesce(cp.name, k.name, x.code) as name,
      x.code = v_home as is_home,
      cp.status, cp.verified_by, cp.version, cp.pack, cp.updated_at,
      tp.version as installed_version, tp.installed_at
    from (
      select t.country as code from core.tenant_countries t where t.tenant_id = p_tenant
      union
      select tp2.code from accounting.tenant_packs tp2 where tp2.tenant_id = p_tenant and tp2.kind = 'country'
    ) x
    left join accounting.country_packs cp on cp.country = x.code
    left join core.country_packs k on k.code = x.code
    left join accounting.tenant_packs tp on tp.tenant_id = p_tenant and tp.kind = 'country' and tp.code = x.code
    order by (x.code = v_home) desc nulls last, 2
  loop
    v_diffs := '[]'::jsonb;
    v_prefix := c.code || ' WHT: ';

    if c.pack is not null then
      -- pack corrected after the company installed it
      if c.installed_version is not null and c.installed_version < c.version then
        v_diffs := v_diffs || jsonb_build_array(jsonb_build_object('area', 'pack', 'kind', 'updated',
          'label', 'Pack updated after you installed it', 'yours', 'Version ' || c.installed_version,
          'pack', 'Version ' || c.version));
      end if;

      -- sales tax: main indirect tax rates in the pack that the tax engine does not have
      v_diffs := v_diffs || coalesce((
        select jsonb_agg(jsonb_build_object('area', 'sales_tax',
          'kind', case when pr.starts > current_date then 'upcoming' else 'missing' end,
          'label', pr.tax_name || ' ' || pr.category, 'yours', null,
          'pack', trim_scale(pr.rate)::text || '%', 'from', pr.starts) order by pr.rate desc)
        from (
          select coalesce(t->>'name', 'Sales tax') as tax_name, coalesce(nullif(r->>'category', ''), 'standard') as category,
            (r->>'rate')::numeric as rate, nullif(r->>'from', '')::date as starts
          from jsonb_array_elements(coalesce(c.pack->'taxes', '[]'::jsonb)) t,
               jsonb_array_elements(coalesce(t->'rates', '[]'::jsonb)) r
          where coalesce(t->>'kind', '') in ('vat', 'gst', 'sales_tax')
            and r->>'rate' ~ '^[0-9]+(\.[0-9]+)?$'
            and coalesce(r->>'category', '') not ilike '%exempt%'  -- exempt is not a rate to charge
        ) pr
        where not exists (
          select 1 from accounting.tax_jurisdiction_rates jr
          join accounting.tax_jurisdictions j on j.id = jr.jurisdiction_id
          where j.country = c.code and j.level = 'country' and j.is_active
            and (j.tenant_id is null or j.tenant_id = p_tenant)
            and (jr.tenant_id is null or jr.tenant_id = p_tenant)
            and jr.rate = pr.rate
            and (jr.effective_to is null or jr.effective_to >= greatest(current_date, coalesce(pr.starts, current_date)))
            and (pr.starts is not null and pr.starts > current_date or jr.effective_from <= current_date))
      ), '[]'::jsonb);

      -- sales tax: the company's own current rates that no tax in the latest pack lists
      v_diffs := v_diffs || coalesce((
        select jsonb_agg(jsonb_build_object('area', 'sales_tax', 'kind', 'extra',
          'label', 'Tax engine rate ' || jr.category_code, 'yours', trim_scale(jr.rate)::text || '%',
          'pack', coalesce((
            select string_agg(trim_scale(pr2.rate)::text || '%', ', ' order by pr2.rate desc)
            from (select distinct (r->>'rate')::numeric as rate
                  from jsonb_array_elements(coalesce(c.pack->'taxes', '[]'::jsonb)) t,
                       jsonb_array_elements(coalesce(t->'rates', '[]'::jsonb)) r
                  where r->>'rate' ~ '^[0-9]+(\.[0-9]+)?$') pr2), 'No rates')) order by jr.category_code)
        from accounting.tax_jurisdiction_rates jr
        join accounting.tax_jurisdictions j on j.id = jr.jurisdiction_id
        where jr.tenant_id = p_tenant and j.country = c.code and j.level = 'country' and j.is_active
          and jr.effective_from <= current_date and (jr.effective_to is null or jr.effective_to >= current_date)
          and not exists (
            select 1 from jsonb_array_elements(coalesce(c.pack->'taxes', '[]'::jsonb)) t,
                          jsonb_array_elements(coalesce(t->'rates', '[]'::jsonb)) r
            where r->>'rate' ~ '^[0-9]+(\.[0-9]+)?$' and (r->>'rate')::numeric = jr.rate)
      ), '[]'::jsonb);

      -- withholding: rules the pack installed (named "<CC> WHT: <service>") compared with the latest pack
      v_diffs := v_diffs || coalesce((
        select jsonb_agg(d order by d->>'label')
        from (
          -- different rate, or the pack lists it and the company has no such rule (installed packs only)
          select jsonb_build_object('area', 'withholding',
              'kind', case when w.id is null then 'missing' else 'different' end,
              'label', 'Withholding: ' || replace(pw.service, '_', ' '),
              'yours', case when w.id is null then null else trim_scale(w.rate)::text || '%' end,
              'pack', trim_scale(pw.rate)::text || '%') as d
          from (
            select x->>'service' as service, (x->>'rate')::numeric as rate
            from jsonb_array_elements(coalesce(c.pack->'withholding', '[]'::jsonb)) x
            where x->>'rate' ~ '^[0-9]+(\.[0-9]+)?$' and (x->>'rate')::numeric > 0 and (x->>'rate')::numeric < 100
              and nullif(x->>'service', '') is not null
          ) pw
          left join lateral (
            select r.id, r.rate from accounting.wht_rules r
            where r.tenant_id = p_tenant and r.name = v_prefix || replace(pw.service, '_', ' ')
              and r.is_active and (r.effective_to is null or r.effective_to >= current_date)
            order by r.created_at desc limit 1
          ) w on true
          where (w.id is not null and w.rate <> pw.rate) or (w.id is null and c.installed_version is not null)
          union all
          -- company rules from this pack that the latest pack no longer lists
          select jsonb_build_object('area', 'withholding', 'kind', 'extra',
              'label', 'Withholding: ' || substr(r.name, length(v_prefix) + 1),
              'yours', trim_scale(r.rate)::text || '%', 'pack', 'Not listed')
          from accounting.wht_rules r
          where r.tenant_id = p_tenant and left(r.name, length(v_prefix)) = v_prefix
            and r.is_active and (r.effective_to is null or r.effective_to >= current_date)
            and not exists (
              select 1 from jsonb_array_elements(coalesce(c.pack->'withholding', '[]'::jsonb)) x
              where r.name = v_prefix || replace(coalesce(x->>'service', ''), '_', ' '))
        ) q
      ), '[]'::jsonb);

      -- corporate tax
      if c.code = v_cit_country and v_cit is not null
         and c.pack #>> '{corporate_tax,rate}' ~ '^[0-9]+(\.[0-9]+)?$'
         and (c.pack #>> '{corporate_tax,rate}')::numeric <> v_cit then
        v_diffs := v_diffs || jsonb_build_array(jsonb_build_object('area', 'corporate_tax', 'kind', 'different',
          'label', 'Corporate tax rate', 'yours', trim_scale(v_cit)::text || '%',
          'pack', trim_scale((c.pack #>> '{corporate_tax,rate}')::numeric)::text || '%'));
      end if;
    end if;

    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'code', c.code, 'name', c.name, 'is_home', coalesce(c.is_home, false),
      'has_pack', c.pack is not null, 'status', c.status, 'verified_by', c.verified_by,
      'version', c.version, 'installed_version', c.installed_version,
      'updated_on', c.updated_at::date, 'sources', jsonb_array_length(coalesce(c.pack->'sources', '[]'::jsonb)),
      'diffs', v_diffs));
  end loop;

  return v_out;
end;
$function$;

revoke all on function core.country_rule_check(uuid) from public, anon;
grant execute on function core.country_rule_check(uuid) to authenticated;

notify pgrst, 'reload schema';
