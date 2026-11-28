-- 1636: Country pack change history and company notices.
-- Country packs (accounting.country_packs: 214 detailed packs with a version number; core.country_packs: 105
-- basic packs with no version) had no history, so a company was never told when a rule it relies on changed.
--   1. core.country_pack_changes: one row each time a pack row's rules change, written by new AFTER UPDATE
--      triggers on both pack tables. The row lists what changed, compared section by section: sales tax rates,
--      tax thresholds and filing frequency, withholding, corporate tax, e-invoicing mandate and dates, payroll
--      (income tax, social security lines, end of service) and pack status; other sections are named only.
--      One baseline row per pack marks where tracking started (no made-up history).
--   2. core.country_pack_notices: for the calling company, rule changes since it last acknowledged, only for
--      countries it uses (Countries page + installed packs) and only changes made after it started using that
--      country, with the matching lines from core.country_rule_check (1603).
--      core.country_pack_history: recent changes for the Countries page. core.country_pack_acknowledge: owners
--      and admins mark them as seen.
--   3. Effective dates come only from the pack's own date fields (a tax rate's "from", e-invoicing "from" and
--      "phase2_from"). None are guessed, and free-text notes are not parsed.
-- Read only towards pack data: nothing here changes a pack or marks one verified. Rules only, no AI.
-- Additive only: 2 tables, 2 triggers, 7 functions. Undo: supabase/rollback/1636_country_pack_changelog_down.sql

-- History of pack changes (shared reference data, not per company)
create table core.country_pack_changes (
  id bigint generated always as identity primary key,
  pack_table text not null check (pack_table in ('accounting', 'core')),
  code text not null,
  old_version integer,
  new_version integer,
  changed_at timestamptz not null default now(),
  changed_by uuid,
  source text,
  changes jsonb not null default '[]'::jsonb,
  is_baseline boolean not null default false
);
create index country_pack_changes_code_idx on core.country_pack_changes (code, id);

-- How far each company has acknowledged
create table core.country_pack_acks (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  through_id bigint not null default 0,
  acked_at timestamptz,
  acked_by uuid
);

alter table core.country_pack_changes enable row level security;
alter table core.country_pack_acks enable row level security;
revoke all on core.country_pack_changes from public, anon, authenticated;
revoke all on core.country_pack_acks from public, anon, authenticated;

-- Display text for a pack value: rates get a %, objects and arrays are summarised
create function core.country_pack_show(p_val jsonb, p_pct boolean default false)
returns text
language sql
immutable
set search_path to ''
as $function$
  select case
    when p_val is null or jsonb_typeof(p_val) = 'null' then null
    when jsonb_typeof(p_val) = 'number' and p_pct then (p_val #>> '{}') || '%'
    when jsonb_typeof(p_val) = 'string' and p_pct and (p_val #>> '{}') ~ '^[0-9]+(\.[0-9]+)?$' then (p_val #>> '{}') || '%'
    when jsonb_typeof(p_val) in ('string', 'number', 'boolean') then left(p_val #>> '{}', 160)
    else 'See pack'
  end
$function$;

-- Compares two maps of {key: {label, cmp, val, from}} and lists the keys whose cmp differs
create function core.country_pack_map_diff(p_area text, p_old jsonb, p_new jsonb)
returns jsonb
language sql
immutable
set search_path to ''
as $function$
  select coalesce(jsonb_agg(jsonb_build_object(
      'area', p_area,
      'kind', case when o.v is null then 'added' when n.v is null then 'removed' else 'changed' end,
      'label', coalesce(n.v->>'label', o.v->>'label', k.key),
      'old', o.v->>'val',
      'new', n.v->>'val',
      'from', case when n.v is not null then n.v->>'from' end) order by coalesce(n.v->>'label', o.v->>'label', k.key)), '[]'::jsonb)
  from (select jsonb_object_keys(coalesce(p_old, '{}'::jsonb)) as key
        union select jsonb_object_keys(coalesce(p_new, '{}'::jsonb))) k
  left join lateral (select coalesce(p_old, '{}'::jsonb) -> k.key as v) o on true
  left join lateral (select coalesce(p_new, '{}'::jsonb) -> k.key as v) n on true
  where (o.v -> 'cmp') is distinct from (n.v -> 'cmp')
$function$;

-- What changed between two versions of a detailed (accounting) pack
create function core.country_pack_diff(p_old jsonb, p_new jsonb)
returns jsonb
language plpgsql
immutable
set search_path to ''
as $function$
declare
  v_out jsonb := '[]'::jsonb;
  v_maps jsonb[] := array[]::jsonb[];
  v_known_ein text[] := array['mandate', 'from', 'phase2_from', 'format', 'format_version', 'scope', 'b2c_in_scope',
                              'clearance', 'threshold', 'system'];
  v_section text;
  s jsonb;
begin
  p_old := coalesce(p_old, '{}'::jsonb);
  p_new := coalesce(p_new, '{}'::jsonb);
  if p_old = p_new then return v_out; end if;

  foreach s in array array[p_old, p_new] loop
    v_maps := v_maps || jsonb_build_object(
      -- sales tax rates: one entry per tax and category
      'rates', (
        select coalesce(jsonb_object_agg(g.key, jsonb_build_object('label', g.label, 'cmp', g.cmp, 'val', g.val, 'from', g.starts)), '{}'::jsonb)
        from (
          select lower(r.tax || ' / ' || r.category) as key, min(r.tax || ' ' || r.category) as label,
            jsonb_agg(r.rate order by r.rate #>> '{}') as cmp,
            string_agg(core.country_pack_show(r.rate, true), ', ' order by r.rate #>> '{}') as val,
            max(r.starts) as starts
          from (
            select coalesce(nullif(t->>'name', ''), nullif(t->>'code', ''), 'Tax') as tax,
              coalesce(nullif(x->>'category', ''), 'standard') as category,
              x->'rate' as rate,
              case when x->>'from' ~ '^\d{4}-\d{2}-\d{2}$' then x->>'from' end as starts
            from jsonb_array_elements(case when jsonb_typeof(s->'taxes') = 'array' then s->'taxes' else '[]'::jsonb end) t,
                 jsonb_array_elements(case when jsonb_typeof(t->'rates') = 'array' then t->'rates' else '[]'::jsonb end) x
          ) r
          group by lower(r.tax || ' / ' || r.category)
        ) g),
      -- tax-level facts: registration threshold, filing frequency, reverse charge
      'taxfacts', (
        select coalesce(jsonb_object_agg(f.key, jsonb_build_object('label', f.label, 'cmp', f.v, 'val', core.country_pack_show(f.v))), '{}'::jsonb)
        from (
          select lower(coalesce(nullif(t->>'name', ''), nullif(t->>'code', ''), 'Tax') || ' / ' || p.k) as key,
            coalesce(nullif(t->>'name', ''), nullif(t->>'code', ''), 'Tax') || ' ' || p.lbl as label,
            t->p.k as v
          from jsonb_array_elements(case when jsonb_typeof(s->'taxes') = 'array' then s->'taxes' else '[]'::jsonb end) t,
               (values ('registration_threshold', 'registration threshold'), ('filing_frequency', 'filing frequency'),
                       ('reverse_charge_b2b', 'reverse charge (B2B)')) p(k, lbl)
          where t ? p.k
        ) f),
      'wht', (
        select coalesce(jsonb_object_agg(w.key, jsonb_build_object('label', w.label, 'cmp', w.cmp, 'val', w.val)), '{}'::jsonb)
        from (
          select lower(coalesce(x->>'service', '') || '/' || coalesce(x->>'type', '')) as key,
            min('Withholding: ' || replace(coalesce(nullif(x->>'service', ''), 'other'), '_', ' ')
                || coalesce(' (' || nullif(x->>'type', '') || ')', '')) as label,
            jsonb_agg(x->'rate' order by x->>'rate') as cmp,
            string_agg(core.country_pack_show(x->'rate', true), ', ' order by x->>'rate') as val
          from jsonb_array_elements(case when jsonb_typeof(s->'withholding') = 'array' then s->'withholding' else '[]'::jsonb end) x
          group by 1
        ) w),
      'cit', (
        select coalesce(jsonb_object_agg(p.k, jsonb_build_object('label', p.lbl, 'cmp', s->'corporate_tax'->p.k,
                 'val', core.country_pack_show(s->'corporate_tax'->p.k, p.k = 'rate'))), '{}'::jsonb)
        from (values ('rate', 'Corporate tax rate'), ('threshold', 'Corporate tax threshold')) p(k, lbl)
        where jsonb_typeof(s->'corporate_tax') = 'object' and s->'corporate_tax' ? p.k),
      'ein', (
        select coalesce(jsonb_object_agg(p.k, jsonb_build_object('label', p.lbl, 'cmp', s->'einvoicing'->p.k,
                 'val', core.country_pack_show(s->'einvoicing'->p.k),
                 'from', case when p.k = 'phase2_from' then nullif(s#>>'{einvoicing,phase2_from}', '')
                              else nullif(s#>>'{einvoicing,from}', '') end)), '{}'::jsonb)
        from (values ('mandate', 'E-invoicing mandate'), ('from', 'E-invoicing start date'), ('phase2_from', 'E-invoicing phase 2 date'),
                     ('format', 'E-invoicing format'), ('format_version', 'E-invoicing format version'), ('scope', 'E-invoicing scope'),
                     ('b2c_in_scope', 'E-invoicing covers consumer sales'), ('clearance', 'E-invoicing clearance'),
                     ('threshold', 'E-invoicing threshold'), ('system', 'E-invoicing system')) p(k, lbl)
        where jsonb_typeof(s->'einvoicing') = 'object' and s->'einvoicing' ? p.k),
      'pay', (
        select coalesce(jsonb_object_agg(q.key, jsonb_build_object('label', q.label, 'cmp', q.cmp, 'val', q.val)), '{}'::jsonb)
        from (
          select 'income_tax' as key, 'Payroll income tax' as label, s#>'{payroll,income_tax}' as cmp,
            core.country_pack_show(s#>'{payroll,income_tax}') as val
          where s#>'{payroll,income_tax}' is not null
          union all
          select 'end_of_service', 'End of service rules', s#>'{payroll,end_of_service}', core.country_pack_show(s#>'{payroll,end_of_service}')
          where s#>'{payroll,end_of_service}' is not null
          union all
          select 'ss:' || lower(coalesce(x->>'name', '')), min('Social security: ' || coalesce(nullif(x->>'name', ''), 'line')),
            jsonb_agg(x - 'note' order by x::text),
            string_agg(concat_ws(', ',
              'employee ' || core.country_pack_show(x->'employee_pct', true),
              'employer ' || core.country_pack_show(x->'employer_pct', true),
              'from ' || core.country_pack_show(x->'threshold_annual') || ' a year',
              'up to ' || core.country_pack_show(x->'upper_limit_annual') || ' a year'), '; ' order by x::text)
          from jsonb_array_elements(case when jsonb_typeof(s#>'{payroll,social_security}') = 'array' then s#>'{payroll,social_security}' else '[]'::jsonb end) x
          group by lower(coalesce(x->>'name', ''))
        ) q)
    );
  end loop;

  v_out := v_out
    || core.country_pack_map_diff('sales_tax', v_maps[1]->'rates', v_maps[2]->'rates')
    || core.country_pack_map_diff('sales_tax', v_maps[1]->'taxfacts', v_maps[2]->'taxfacts')
    || core.country_pack_map_diff('withholding', v_maps[1]->'wht', v_maps[2]->'wht')
    || core.country_pack_map_diff('corporate_tax', v_maps[1]->'cit', v_maps[2]->'cit')
    || core.country_pack_map_diff('einvoicing', v_maps[1]->'ein', v_maps[2]->'ein')
    || core.country_pack_map_diff('payroll', v_maps[1]->'pay', v_maps[2]->'pay');

  -- e-invoicing details not compared one by one
  if (coalesce(p_old->'einvoicing', '{}'::jsonb) - v_known_ein) is distinct from (coalesce(p_new->'einvoicing', '{}'::jsonb) - v_known_ein) then
    v_out := v_out || jsonb_build_array(jsonb_build_object('area', 'einvoicing', 'kind', 'changed',
      'label', 'Other e-invoicing details', 'old', null, 'new', null, 'from', null));
  end if;

  -- other sections are named only
  foreach v_section in array array['holidays', 'invoice_requirements', 'coa', 'gaap', 'banking', 'locale', 'sources'] loop
    if (p_old->v_section) is distinct from (p_new->v_section) then
      v_out := v_out || jsonb_build_array(jsonb_build_object('area', 'other', 'kind', 'changed',
        'label', case v_section when 'holidays' then 'Public holidays' when 'invoice_requirements' then 'Invoice requirements'
                   when 'coa' then 'Chart of accounts' when 'gaap' then 'Accounting standards' when 'banking' then 'Banking details'
                   when 'locale' then 'Locale settings' else 'Sources' end,
        'old', null, 'new', null, 'from', null));
    end if;
  end loop;

  return v_out;
end;
$function$;

-- Who or what made the change. Scripts can name themselves with: set local getly.pack_change_source = '...'
create function core.country_pack_source()
returns text
language sql
stable
set search_path to ''
as $function$
  select coalesce(nullif(current_setting('getly.pack_change_source', true), ''),
    case when auth.uid() is not null then 'Signed-in user' else 'Database update (' || session_user || ')' end)
$function$;

-- Trigger: detailed packs
create function core.country_pack_log_accounting()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_changes jsonb;
begin
  begin
    v_changes := core.country_pack_diff(
      old.pack - array['generated_at', 'verify_notes', 'schema_version', 'status', 'verified_by', 'name', 'country'],
      new.pack - array['generated_at', 'verify_notes', 'schema_version', 'status', 'verified_by', 'name', 'country']);
  exception when others then
    -- never block a pack update because the comparison failed
    v_changes := jsonb_build_array(jsonb_build_object('area', 'other', 'kind', 'changed',
      'label', 'Pack updated; details could not be compared', 'old', null, 'new', null, 'from', null));
  end;
  if old.status is distinct from new.status or old.verified_by is distinct from new.verified_by then
    v_changes := v_changes || jsonb_build_array(jsonb_build_object('area', 'status', 'kind', 'changed',
      'label', 'Pack status', 'old', concat_ws(', ', old.status, old.verified_by), 'new', concat_ws(', ', new.status, new.verified_by), 'from', null));
  end if;
  if jsonb_array_length(v_changes) > 0 or old.version is distinct from new.version then
    insert into core.country_pack_changes (pack_table, code, old_version, new_version, changed_by, source, changes)
    values ('accounting', new.country, old.version, new.version, auth.uid(), core.country_pack_source(), v_changes);
  end if;
  return null;
end;
$function$;

-- Trigger: basic packs (no version number; the "Rates checked" date alone is not a rule change)
create function core.country_pack_log_core()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_old jsonb;
  v_new jsonb;
  v_changes jsonb;
begin
  begin
    select jsonb_object_agg(f.col, jsonb_build_object('label', f.lbl, 'cmp', to_jsonb(old) -> f.col,
             'val', core.country_pack_show(to_jsonb(old) -> f.col, f.col = 'tax_standard'))),
           jsonb_object_agg(f.col, jsonb_build_object('label', f.lbl, 'cmp', to_jsonb(new) -> f.col,
             'val', core.country_pack_show(to_jsonb(new) -> f.col, f.col = 'tax_standard')))
      into v_old, v_new
    from (values ('tax_name', 'Sales tax name'), ('tax_standard', 'Standard sales tax rate'),
                 ('tax_reduced', 'Reduced sales tax rates'), ('tax_note', 'Sales tax note'),
                 ('tax_return_every', 'Tax return frequency'), ('tax_return_due_days', 'Tax return due (days after period)')) f(col, lbl);
    v_changes := core.country_pack_map_diff('sales_tax', v_old, v_new);

    select jsonb_object_agg(f.col, jsonb_build_object('label', f.lbl, 'cmp', to_jsonb(old) -> f.col, 'val', core.country_pack_show(to_jsonb(old) -> f.col))),
           jsonb_object_agg(f.col, jsonb_build_object('label', f.lbl, 'cmp', to_jsonb(new) -> f.col, 'val', core.country_pack_show(to_jsonb(new) -> f.col)))
      into v_old, v_new
    from (values ('name', 'Country name'), ('currency', 'Currency'), ('fiscal_year_start', 'Fiscal year start'),
                 ('week_starts', 'Week start'), ('weekend', 'Weekend days'), ('date_format', 'Date format'),
                 ('languages', 'Languages'), ('phone_prefix', 'Phone prefix'), ('region', 'Region')) f(col, lbl);
    v_changes := v_changes || core.country_pack_map_diff('other', v_old, v_new);
  exception when others then
    v_changes := jsonb_build_array(jsonb_build_object('area', 'other', 'kind', 'changed',
      'label', 'Pack updated; details could not be compared', 'old', null, 'new', null, 'from', null));
  end;
  if jsonb_array_length(v_changes) > 0 then
    insert into core.country_pack_changes (pack_table, code, old_version, new_version, changed_by, source, changes)
    values ('core', new.code, null, null, auth.uid(), core.country_pack_source(), v_changes);
  end if;
  return null;
end;
$function$;

create trigger country_pack_changelog
  after update on accounting.country_packs
  for each row
  when (old.pack is distinct from new.pack or old.version is distinct from new.version
        or old.status is distinct from new.status or old.verified_by is distinct from new.verified_by)
  execute function core.country_pack_log_accounting();

create trigger country_pack_changelog
  after update on core.country_packs
  for each row
  when (old.* is distinct from new.*)
  execute function core.country_pack_log_core();

-- Baseline: where tracking starts for every pack (no earlier history exists)
insert into core.country_pack_changes (pack_table, code, old_version, new_version, changed_at, source, is_baseline)
select 'accounting', p.country, null, p.version, now(), 'Change tracking started', true from accounting.country_packs p;
insert into core.country_pack_changes (pack_table, code, old_version, new_version, changed_at, source, is_baseline)
select 'core', p.code, null, null, now(), 'Change tracking started', true from core.country_packs p;

-- Countries a company uses, and since when (changes before that are not news to it)
create function core.country_pack_tenant_codes(p_tenant uuid)
returns table (code text, since timestamptz)
language sql
stable
set search_path to ''
as $function$
  select x.code, min(x.since)
  from (
    select t.country as code, t.added_at as since from core.tenant_countries t where t.tenant_id = p_tenant
    union all
    select tp.code, tp.installed_at from accounting.tenant_packs tp where tp.tenant_id = p_tenant and tp.kind = 'country'
  ) x
  group by x.code
$function$;

-- One change row as the company sees it
create function core.country_pack_change_json(c core.country_pack_changes)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  select jsonb_build_object(
    'id', c.id, 'code', c.code,
    'name', coalesce((select a.name from accounting.country_packs a where a.country = c.code),
                     (select k.name from core.country_packs k where k.code = c.code), c.code),
    'pack', case c.pack_table when 'accounting' then 'Detailed pack' else 'Basic pack' end,
    'old_version', c.old_version, 'new_version', c.new_version,
    'changed_at', c.changed_at, 'source', c.source, 'changes', c.changes,
    'effective', (select coalesce(jsonb_agg(distinct e->>'from' order by e->>'from'), '[]'::jsonb)
                  from jsonb_array_elements(c.changes) e where e->>'from' ~ '^\d{4}-\d{2}-\d{2}$'))
$function$;

-- Notice for the company: rule changes since it last acknowledged, for its own countries only
create function core.country_pack_notices(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_role text;
  v_ack core.country_pack_acks;
  v_changes jsonb;
  v_codes text[];
  v_total integer;
  v_check jsonb := '[]'::jsonb;
begin
  select m.role into v_role from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid();
  if v_role is null then
    raise exception 'Not found';
  end if;
  select * into v_ack from core.country_pack_acks a where a.tenant_id = p_tenant;

  with v as (
    select c as ch
    from core.country_pack_changes c
    join core.country_pack_tenant_codes(p_tenant) u on u.code = c.code
    where not c.is_baseline and jsonb_array_length(c.changes) > 0
      and c.id > coalesce(v_ack.through_id, 0) and c.changed_at >= u.since
  )
  select (select count(*) from v), (select array_agg(distinct (v.ch).code) from v),
         (select jsonb_agg(core.country_pack_change_json(w.ch) order by (w.ch).id desc)
          from (select v.ch from v order by (v.ch).id desc limit 50) w)
    into v_total, v_codes, v_changes;

  if v_total > 0 then
    begin
      select coalesce(jsonb_agg(jsonb_build_object('code', r->>'code', 'name', r->>'name', 'diffs', r->'diffs')), '[]'::jsonb)
        into v_check
      from jsonb_array_elements(core.country_rule_check(p_tenant)) r
      where r->>'code' = any(v_codes) and jsonb_array_length(coalesce(r->'diffs', '[]'::jsonb)) > 0;
    exception when undefined_function then
      v_check := '[]'::jsonb;
    end;
  end if;

  return jsonb_build_object(
    'can_acknowledge', v_role in ('owner', 'admin'),
    'acknowledged_at', v_ack.acked_at,
    'total', v_total,
    'through_id', (select max((x->>'id')::bigint) from jsonb_array_elements(coalesce(v_changes, '[]'::jsonb)) x),
    'changes', coalesce(v_changes, '[]'::jsonb),
    'rule_check', v_check);
end;
$function$;

-- Recent changes for the company's countries (acknowledged or not), for the Countries page
create function core.country_pack_history(p_tenant uuid, p_limit integer default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_through bigint;
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid()) then
    raise exception 'Not found';
  end if;
  select a.through_id into v_through from core.country_pack_acks a where a.tenant_id = p_tenant;

  return jsonb_build_object(
    'tracked_since', (select min(c.changed_at) from core.country_pack_changes c where c.is_baseline),
    'changes', coalesce((
      select jsonb_agg(core.country_pack_change_json(q.ch) || jsonb_build_object('is_new', (q.ch).id > coalesce(v_through, 0) and (q.ch).changed_at >= q.since)
                       order by (q.ch).id desc)
      from (
        select c as ch, u.since
        from core.country_pack_changes c
        join core.country_pack_tenant_codes(p_tenant) u on u.code = c.code
        where not c.is_baseline and jsonb_array_length(c.changes) > 0
        order by c.id desc
        limit least(greatest(coalesce(p_limit, 30), 1), 100)
      ) q), '[]'::jsonb));
end;
$function$;

-- Owners and admins mark changes as seen, up to a change id (default: everything so far)
create function core.country_pack_acknowledge(p_tenant uuid, p_through bigint default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_max bigint;
  v_row core.country_pack_acks;
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid()
                 and m.role in ('owner', 'admin')) then
    raise exception 'Only owners and admins can acknowledge country pack changes';
  end if;
  select coalesce(max(c.id), 0) into v_max from core.country_pack_changes c;
  v_max := least(coalesce(p_through, v_max), v_max);

  insert into core.country_pack_acks (tenant_id, through_id, acked_at, acked_by)
  values (p_tenant, v_max, now(), auth.uid())
  on conflict (tenant_id) do update
    set through_id = greatest(core.country_pack_acks.through_id, excluded.through_id),
        acked_at = excluded.acked_at, acked_by = excluded.acked_by
  returning * into v_row;

  return jsonb_build_object('through_id', v_row.through_id, 'acknowledged_at', v_row.acked_at);
end;
$function$;

-- Internal helpers and trigger functions: no direct calls
revoke all on function core.country_pack_show(jsonb, boolean) from public, anon, authenticated;
revoke all on function core.country_pack_map_diff(text, jsonb, jsonb) from public, anon, authenticated;
revoke all on function core.country_pack_diff(jsonb, jsonb) from public, anon, authenticated;
revoke all on function core.country_pack_source() from public, anon, authenticated;
revoke all on function core.country_pack_log_accounting() from public, anon, authenticated;
revoke all on function core.country_pack_log_core() from public, anon, authenticated;
revoke all on function core.country_pack_tenant_codes(uuid) from public, anon, authenticated;
revoke all on function core.country_pack_change_json(core.country_pack_changes) from public, anon, authenticated;

revoke all on function core.country_pack_notices(uuid) from public, anon;
revoke all on function core.country_pack_history(uuid, integer) from public, anon;
revoke all on function core.country_pack_acknowledge(uuid, bigint) from public, anon;
grant execute on function core.country_pack_notices(uuid) to authenticated;
grant execute on function core.country_pack_history(uuid, integer) to authenticated;
grant execute on function core.country_pack_acknowledge(uuid, bigint) to authenticated;

notify pgrst, 'reload schema';
