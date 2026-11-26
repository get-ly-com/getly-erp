-- 930: CEO view Reports, one department report per ERP module
--
-- The ERP has 41 real modules in the sidebar (lib/nav.ts; 16 more entries are shortcuts). Their data lives in
-- ~1,000 company tables across 35 schemas. intelligence.departments maps each module that keeps its own records
-- to its schema(s). Report key 'dept:<module>' lists every record type that department keeps, read live from its
-- tables: all time, last 30 days, last 90 days, the 90 days before that, and the last activity.
-- Settings-only modules (setup, countries, industries, mobile, morning, team, security, import, developer API,
-- assistant) keep no business records of their own and have no department report.

create table if not exists intelligence.departments (
  module text primary key,
  name text not null,
  schemas text[] not null,
  link text not null,
  sort int not null
);
alter table intelligence.departments enable row level security;

insert into intelligence.departments(module, name, schemas, link, sort) values
  ('accounting',    'Accounting',                 array['accounting','einvoice'], '/saas/accounting', 1),
  ('finance',       'Finance and treasury',       array['treasury'],              '/saas/finance', 2),
  ('revenue',       'Revenue and contracts',      array['revenue'],               '/saas/revenue', 3),
  ('subscriptions', 'Subscriptions and billing',  array['billing'],               '/saas/subscriptions', 4),
  ('spend',         'Spend and travel',           array['spend'],                 '/saas/spend', 5),
  ('crm',           'Sales and CRM',              array['crm'],                   '/saas/crm', 6),
  ('marketing',     'Marketing',                  array['marketing'],             '/saas/marketing', 7),
  ('social',        'Social media',               array['social'],                '/saas/social', 8),
  ('discovery',     'Discovery and prospecting',  array['discovery'],             '/saas/discovery', 9),
  ('partners',      'Partners and marketplace',   array['market'],                '/saas/partners', 10),
  ('shop',          'Shop and point of sale',     array['commerce','pos'],        '/saas/shop', 11),
  ('inventory',     'Inventory and purchasing',   array['inventory','procure'],   '/saas/inventory', 12),
  ('manufacturing', 'Manufacturing',              array['mfg'],                   '/saas/manufacturing', 13),
  ('projects',      'Projects',                   array['projects'],              '/saas/projects', 14),
  ('field',         'Field service and fleet',    array['field'],                 '/saas/field', 15),
  ('scheduler',     'Bookings and scheduling',    array['scheduler'],             '/saas/scheduler', 16),
  ('hr',            'People and HR',              array['hr'],                    '/saas/hr', 17),
  ('compensation',  'Pay and benefits',           array['comp'],                  '/saas/compensation', 18),
  ('workforce',     'Contractors',                array['workforce'],             '/saas/workforce', 19),
  ('school',        'Learning and school',        array['learning'],              '/saas/school', 20),
  ('chat',          'Support and inbox',          array['chat'],                  '/saas/chat', 21),
  ('docs',          'Documents and signatures',   array['docs'],                  '/saas/docs', 22),
  ('discuss',       'Team chat',                  array['discuss'],               '/saas/discuss', 23),
  ('governance',    'Governance, risk and compliance', array['grc'],              '/saas/governance', 24),
  ('access',        'Access and permissions',     array['access'],                '/saas/access', 25),
  ('planning',      'Planning and budgets',       array['planning'],              '/saas/analytics/plans', 26),
  ('analytics',     'Analytics',                  array['analytics'],             '/saas/analytics', 27),
  ('integrations',  'Integrations and API',       array['integrations'],          '/saas/integrations', 28),
  ('iot',           'Devices and IoT',            array['iot'],                   '/saas/iot', 29),
  ('brain',         'Brain and automation',       array['brain','core'],          '/saas/brain', 30)
on conflict (module) do update set name = excluded.name, schemas = excluded.schemas, link = excluded.link, sort = excluded.sort;

-- Live counts for one department: every company table in its schemas that has tenant_id and created_at
create or replace function intelligence.department_activity(p_tenant uuid, p_module text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare q text; result jsonb; v_schemas text[] := (select schemas from intelligence.departments where module = p_module);
begin
  if v_schemas is null then return '[]'::jsonb; end if;
  select string_agg(format(
    'select %L s, %L t, count(*) total, count(*) filter (where created_at > now() - interval ''30 days'') d30, '
    'count(*) filter (where created_at > now() - interval ''90 days'') d90, '
    'count(*) filter (where created_at <= now() - interval ''90 days'' and created_at > now() - interval ''180 days'') p90, '
    'max(created_at)::date last_at from %I.%I where tenant_id = $1',
    c.table_schema, c.table_name, c.table_schema, c.table_name), ' union all ')
    into q
  from information_schema.columns c
  join information_schema.columns d on d.table_schema = c.table_schema and d.table_name = c.table_name and d.column_name = 'created_at'
  join information_schema.tables t on t.table_schema = c.table_schema and t.table_name = c.table_name and t.table_type = 'BASE TABLE'
  where c.column_name = 'tenant_id' and c.table_schema::text = any(v_schemas);
  if q is null then return '[]'::jsonb; end if;
  execute 'select coalesce(jsonb_agg(to_jsonb(x) order by x.total desc, x.t), ''[]''::jsonb) from (' || q || ') x' into result using p_tenant;
  return result;
end $$;

-- Add the department reports to ceo_report (3-arg) and to the catalogue
do $mig$
declare src text;
begin
  src := pg_get_functiondef('analytics.ceo_report(uuid,text,text)'::regprocedure);
  src := replace(src, $a$  if p_key like 'module:%' then$a$, $a$  if p_key like 'dept:%' then
    select name into title from intelligence.departments where module = substr(p_key, 6);
    if title is null then raise exception 'Unknown department'; end if;
    declare acts jsonb := intelligence.department_activity(p_tenant, substr(p_key, 6));
    begin
      select jsonb_agg(jsonb_build_object(
               'record', initcap(replace(regexp_replace(a->>'t', '^(fin|ins|ps|og|en|mn|res|sg|oo|jw|pk|cw|cc|isp|hosp|fn|aqua|fish|crop|media|air|dealer|ro|pb)_', ''), '_', ' ')),
               'area', a->>'s', 'total', (a->>'total')::int, 'd30', (a->>'d30')::int, 'd90', (a->>'d90')::int,
               'change', case when (a->>'p90')::int > 0 then round(((a->>'d90')::numeric - (a->>'p90')::numeric) / (a->>'p90')::numeric * 100, 0)
                              when (a->>'d90')::int > 0 then null end,
               'last', a->>'last_at') order by (a->>'total')::int desc, a->>'t')
        into rows from jsonb_array_elements(acts) a where (a->>'total')::int > 0;
      select count(*), count(*) filter (where (a->>'total')::int > 0), coalesce(sum((a->>'d30')::int),0)
        into v, w, x from jsonb_array_elements(acts) a;
      summary := title||': '||intelligence.fmt(w)||' of '||intelligence.fmt(v)||' record types in use, '||intelligence.fmt(x)||' records in the last 30 days'
        ||case when w = 0 then '. Nothing recorded here yet.' else '.' end;
    end;
    cols := '[{"key":"record","label":"Record","type":"text"},{"key":"total","label":"All time","type":"num"},{"key":"d30","label":"Last 30 days","type":"num"},{"key":"d90","label":"Last 90 days","type":"num"},{"key":"change","label":"Change vs 90 days before","type":"pct"},{"key":"last","label":"Last activity","type":"date"}]';
    return jsonb_build_object('key', p_key, 'title', title, 'summary', summary, 'columns', cols, 'rows', coalesce(rows,'[]'::jsonb), 'base', base, 'generated_at', now());
  end if;

  if p_key like 'module:%' then$a$);
  if position('dept:%' in src) = 0 then raise exception 'ceo_report patch did not apply'; end if;
  execute src;

  src := pg_get_functiondef('analytics.ceo_reports(uuid)'::regprocedure);
  src := replace(src, $a$      from (select area, area_name, count(*) n from intelligence.module_measures group by area, area_name) z), '[]'::jsonb));$a$,
$a$      from (select area, area_name, count(*) n from intelligence.module_measures group by area, area_name) z), '[]'::jsonb)
    || coalesce((select jsonb_agg(jsonb_build_object('key', 'dept:'||module, 'group', 'Every department', 'title', name,
        'question', 'Every record this department keeps: how much, how recent, rising or falling.', 'available', true) order by sort)
      from intelligence.departments), '[]'::jsonb));$a$);
  src := replace(src, $a$      'module_areas', (select count(distinct area) from intelligence.module_measures),$a$,
                      $a$      'module_areas', (select count(distinct area) from intelligence.module_measures),
      'departments', (select count(*) from intelligence.departments),
      'modules', 41,$a$);
  if position('Every department' in src) = 0 or position('''departments''' in src) = 0 then raise exception 'ceo_reports patch did not apply'; end if;
  execute src;
end $mig$;

revoke all on function intelligence.department_activity(uuid, text) from public, anon, authenticated;
revoke all on function analytics.ceo_report(uuid, text, text), analytics.ceo_reports(uuid) from public, anon;
grant execute on function analytics.ceo_report(uuid, text, text), analytics.ceo_reports(uuid) to authenticated;

-- 930b (applied): department_activity matches schemas through a text[] variable (sql_identifier = text[] error).
-- 930c (applied): table list cached in intelligence.department_tables (rebuild_department_tables, also run nightly
-- from intelligence.refresh_all) so a report only counts rows; Accounting went from 7.4 s to about 2 s.
-- See the database for the final function bodies: department_activity reads intelligence.department_tables and
-- skips tables that no longer exist (to_regclass).
