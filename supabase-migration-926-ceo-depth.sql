-- 926: CEO view depth: root causes, peer benchmarks, more industry KPIs
--
-- 1. Root causes. analytics.ceo_drivers(p_tenant, p_metric) breaks a red/yellow metric down into what moved it,
--    from the books: account changes (last 30 days against the 30 before), customers whose buying changed,
--    the overdue invoices behind receivables, the cash going out. Migration 927 turns that into plain words by
--    rules and drops the AI note storage below (no AI inside the ERP for now). 927b fixed the cash-out ordering.
-- 2. Peer benchmarks. intelligence.peer_stats holds quartiles per metric for the company's industry, its sector,
--    and all Get-ly companies, refreshed nightly. A group is stored only with 5 or more active companies, and no
--    company is ever named. analytics.ceo_benchmarks(p_tenant) picks the closest group that has enough peers.
-- 3. More industry KPIs. Packs list ~4 KPIs each. intelligence.pack_kpis adds measures that already exist
--    (core.kpi_measures): 6 universal finance measures plus those its sister industries in the same sector use,
--    up to 14 per pack. core.industry_kpis (Today page) is unchanged; the CEO view uses intelligence.industry_kpis_full.

-- ---------- 1. Root causes ----------
create table if not exists intelligence.alert_notes (
  alert_id uuid primary key references intelligence.real_time_alerts(id) on delete cascade,
  company_id uuid not null,
  note jsonb not null,
  model text,
  created_by uuid,
  created_at timestamptz not null default now()
);
alter table intelligence.alert_notes enable row level security;

create or replace function analytics.ceo_drivers(p_tenant uuid, p_metric text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := analytics.ceo_role(p_tenant);
  m jsonb := (select metrics from intelligence.company_snapshots where company_id = p_tenant order by snapshot_date desc limit 1);
  accts jsonb; custs jsonb; items jsonb; extra jsonb := '{}'::jsonb;
begin
  -- Account movements, last 30 days against the 30 before
  select jsonb_agg(x order by abs((x->>'change')::numeric) desc) into accts from (
    select jsonb_build_object('account', a.name, 'type', a.type,
             'now', round(sum(case when je.entry_date > current_date-30 then (case when a.type='revenue' then l.credit-l.debit else l.debit-l.credit end) else 0 end),2),
             'before', round(sum(case when je.entry_date <= current_date-30 then (case when a.type='revenue' then l.credit-l.debit else l.debit-l.credit end) else 0 end),2),
             'change', round(sum(case when je.entry_date > current_date-30 then 1 else -1 end * (case when a.type='revenue' then l.credit-l.debit else l.debit-l.credit end)),2)) x
    from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id
    join accounting.accounts a on a.id = l.account_id
    where l.tenant_id = p_tenant and a.type in ('revenue','expense') and je.entry_date > current_date-60 and je.entry_date <= current_date
    group by a.id, a.name, a.type
    having sum(case when je.entry_date > current_date-30 then 1 else -1 end * (case when a.type='revenue' then l.credit-l.debit else l.debit-l.credit end)) <> 0
    order by abs(sum(case when je.entry_date > current_date-30 then 1 else -1 end * (case when a.type='revenue' then l.credit-l.debit else l.debit-l.credit end))) desc
    limit 8) q;

  if p_metric in ('revenue_growth_pct','top_customer_share_pct','net_margin_pct') then
    -- Customers whose invoiced sales moved most, last 30 days against the 30 before
    select jsonb_agg(x order by abs((x->>'change')::numeric) desc) into custs from (
      select jsonb_build_object('customer', coalesce(c.name, i.customer_name, 'Unnamed'),
               'now', round(sum(case when coalesce(i.invoice_date, i.created_at::date) > current_date-30 then coalesce(i.base_amount, i.amount) else 0 end),2),
               'before', round(sum(case when coalesce(i.invoice_date, i.created_at::date) <= current_date-30 then coalesce(i.base_amount, i.amount) else 0 end),2),
               'change', round(sum(case when coalesce(i.invoice_date, i.created_at::date) > current_date-30 then 1 else -1 end * coalesce(i.base_amount, i.amount)),2)) x
      from accounting.invoices i left join accounting.customers c on c.id = i.customer_id
      where i.tenant_id = p_tenant and i.status not in ('void','draft')
        and coalesce(i.invoice_date, i.created_at::date) > current_date-60 and coalesce(i.invoice_date, i.created_at::date) <= current_date
      group by coalesce(i.customer_id::text, i.customer_name), coalesce(c.name, i.customer_name, 'Unnamed')
      order by abs(sum(case when coalesce(i.invoice_date, i.created_at::date) > current_date-30 then 1 else -1 end * coalesce(i.base_amount, i.amount))) desc
      limit 6) q;
  end if;

  if p_metric in ('ar_overdue_pct','dso_days','cash_runway_months') then
    -- The overdue invoices themselves
    select jsonb_agg(x order by (x->>'amount')::numeric desc) into items from (
      select jsonb_build_object('invoice', i.invoice_number, 'customer', coalesce(c.name, i.customer_name, 'Unnamed'),
               'amount', round(greatest(i.amount-coalesce(i.amount_paid,0)-coalesce(i.amount_credited,0),0),2),
               'due', i.due_date, 'days_late', current_date - i.due_date) x
      from accounting.invoices i left join accounting.customers c on c.id = i.customer_id
      where i.tenant_id = p_tenant and i.status in ('sent','partial') and i.due_date < current_date
        and greatest(i.amount-coalesce(i.amount_paid,0)-coalesce(i.amount_credited,0),0) > 0
      order by greatest(i.amount-coalesce(i.amount_paid,0)-coalesce(i.amount_credited,0),0) desc limit 8) q;
  end if;

  if p_metric = 'cash_runway_months' then
    -- Where cash went in the last 90 days: the other side of every cash movement out
    select jsonb_build_object('cash_out_90d', coalesce(jsonb_agg(x order by (x->>'amount')::numeric desc), '[]'::jsonb)) into extra from (
      select jsonb_build_object('account', a.name, 'amount', round(sum(l.debit - l.credit),2)) x
      from accounting.journal_lines l join accounting.accounts a on a.id = l.account_id
      join accounting.journal_entries je on je.id = l.entry_id
      where l.tenant_id = p_tenant and not a.is_cash and je.entry_date > current_date-90 and je.entry_date <= current_date
        and exists (select 1 from accounting.journal_lines cl join accounting.accounts ca on ca.id = cl.account_id
                    where cl.entry_id = l.entry_id and ca.is_cash and cl.credit > cl.debit)
      group by a.name having sum(l.debit - l.credit) > 0 order by sum(l.debit - l.credit) desc limit 8) q;
  end if;

  return jsonb_build_object('metric', p_metric, 'metrics', m, 'accounts', coalesce(accts,'[]'::jsonb),
    'customers', coalesce(custs,'[]'::jsonb), 'overdue_invoices', coalesce(items,'[]'::jsonb)) || extra;
end $$;

create or replace function analytics.ceo_save_note(p_tenant uuid, p_alert uuid, p_note jsonb, p_model text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  if not exists (select 1 from intelligence.real_time_alerts where id = p_alert and company_id = p_tenant) then
    raise exception 'That alert is gone';
  end if;
  if octet_length(p_note::text) > 20000 then raise exception 'Note too long'; end if;
  insert into intelligence.alert_notes(alert_id, company_id, note, model, created_by)
  values (p_alert, p_tenant, p_note, left(p_model, 60), (select auth.uid()))
  on conflict (alert_id) do update set note = excluded.note, model = excluded.model, created_by = excluded.created_by, created_at = now();
  return jsonb_build_object('success', true);
end $$;

create or replace function analytics.ceo_notes(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return coalesce((select jsonb_object_agg(alert_id, jsonb_build_object('note', note, 'created_at', created_at))
                   from intelligence.alert_notes where company_id = p_tenant), '{}'::jsonb);
end $$;

-- ---------- 2. Peer benchmarks ----------
create table if not exists intelligence.peer_stats (
  group_type text not null,          -- industry | sector | all
  group_key text not null,           -- pack code, sector name, or 'all'
  metric text not null,
  n int not null,
  p25 numeric, p50 numeric, p75 numeric,
  computed_at timestamptz not null default now(),
  primary key (group_type, group_key, metric)
);
alter table intelligence.peer_stats enable row level security;

create or replace function intelligence.refresh_peer_stats()
returns int language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  delete from intelligence.peer_stats where true;
  with latest as (
    select distinct on (s.company_id) s.company_id, s.metrics
    from intelligence.company_snapshots s
    where s.snapshot_date > current_date - 7
    order by s.company_id, s.snapshot_date desc),
  active as (   -- only companies that actually traded in the last 90 days
    select l.* from latest l
    where exists (select 1 from accounting.journal_lines jl join accounting.journal_entries je on je.id = jl.entry_id
                  join accounting.accounts a on a.id = jl.account_id
                  where jl.tenant_id = l.company_id and a.type = 'revenue' and je.entry_date > current_date - 90)),
  tagged as (
    select a.company_id, a.metrics, t.code, i.pack->>'sector' sector
    from active a left join core.tenant_industry t on t.tenant_id = a.company_id
    left join accounting.industry_packs i on i.code = t.code),
  vals as (
    select g.group_type, g.group_key, k.metric, (tg.metrics->>k.metric)::numeric v
    from tagged tg
    cross join (values ('net_margin_pct'),('revenue_growth_pct'),('cash_runway_months'),('dso_days'),('ar_overdue_pct'),
                       ('top_customer_share_pct'),('revenue_per_employee_annual')) k(metric)
    cross join lateral (values ('all','all'), ('sector', tg.sector), ('industry', tg.code)) g(group_type, group_key)
    where g.group_key is not null and tg.metrics ? k.metric)
  insert into intelligence.peer_stats(group_type, group_key, metric, n, p25, p50, p75)
  select group_type, group_key, metric, count(*),
         percentile_cont(0.25) within group (order by v), percentile_cont(0.5) within group (order by v), percentile_cont(0.75) within group (order by v)
  from vals where v is not null
  group by group_type, group_key, metric
  having count(*) >= 5;
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function analytics.ceo_benchmarks(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := analytics.ceo_role(p_tenant);
  m jsonb := (select metrics from intelligence.company_snapshots where company_id = p_tenant order by snapshot_date desc limit 1);
  v_code text := (select code from core.tenant_industry where tenant_id = p_tenant);
  v_sector text := (select i.pack->>'sector' from accounting.industry_packs i where i.code = v_code);
begin
  return jsonb_build_object(
    'industry', v_code, 'sector', v_sector,
    'computed_at', (select max(computed_at) from intelligence.peer_stats),
    'metrics', coalesce((
      select jsonb_agg(jsonb_build_object('metric', k.metric, 'higher_is_better', k.up, 'you', (m->>k.metric)::numeric,
               'group', ps.group_type, 'group_key', ps.group_key, 'n', ps.n,
               'p25', round(ps.p25, 1), 'p50', round(ps.p50, 1), 'p75', round(ps.p75, 1),
               'quartile', case when (m->>k.metric) is null or ps.n is null then null
                                when k.up then case when (m->>k.metric)::numeric >= ps.p75 then 'top' when (m->>k.metric)::numeric >= ps.p50 then 'upper' when (m->>k.metric)::numeric >= ps.p25 then 'lower' else 'bottom' end
                                else case when (m->>k.metric)::numeric <= ps.p25 then 'top' when (m->>k.metric)::numeric <= ps.p50 then 'upper' when (m->>k.metric)::numeric <= ps.p75 then 'lower' else 'bottom' end end)
             order by k.n)
      from (values (1,'net_margin_pct',true),(2,'revenue_growth_pct',true),(3,'cash_runway_months',true),(4,'dso_days',false),
                   (5,'ar_overdue_pct',false),(6,'top_customer_share_pct',false),(7,'revenue_per_employee_annual',true)) k(n, metric, up)
      left join lateral (
        select * from intelligence.peer_stats s
        where s.metric = k.metric and ((s.group_type = 'industry' and s.group_key = v_code) or (s.group_type = 'sector' and s.group_key = v_sector) or s.group_type = 'all')
        order by case s.group_type when 'industry' then 0 when 'sector' then 1 else 2 end limit 1) ps on true), '[]'::jsonb));
end $$;

-- ---------- 3. More industry KPIs ----------
create table if not exists intelligence.pack_kpis (
  pack text not null,
  measure text not null,
  source text not null,              -- pack | universal | sector
  rank int not null,
  primary key (pack, measure)
);
alter table intelligence.pack_kpis enable row level security;

create or replace function intelligence.rebuild_pack_kpis()
returns int language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  delete from intelligence.pack_kpis where true;
  with own as (   -- what each pack already lists, mapped to measures
    select i.code pack, i.pack->>'sector' sector, lm.measure, k.n
    from accounting.industry_packs i
    cross join lateral jsonb_array_elements_text(coalesce(i.pack->'kpis','[]')) with ordinality k(label, n)
    join lateral (select measure from core.kpi_label_map x where x.label_key = lower(btrim(k.label)) and x.pack in (i.code,'') and x.measure is not null
                  order by x.pack desc limit 1) lm on true),
  universal as (
    select u.measure, u.n from (values ('gross_margin_pct',1),('dso_days',2),('collection_rate_pct',3),('overdue_receivables',4),
                                       ('repeat_customers_pct',5),('sv_staff_cost_pct_12m',6)) u(measure, n)
    where exists (select 1 from core.kpi_measures m where m.key = u.measure)),
  sector_pop as (  -- measures used by sister packs in the same sector, most used first
    select o.sector, o.measure, count(distinct o.pack) uses from own o where o.sector is not null group by 1, 2),
  cand as (
    select o.pack, o.measure, 'pack' source, o.n rank from own o
    union all
    select i.code, u.measure, 'universal', 100 + u.n from accounting.industry_packs i cross join universal u
    union all
    select i.code, sp.measure, 'sector', 200 + row_number() over (partition by i.code order by sp.uses desc, sp.measure)::int
    from accounting.industry_packs i join sector_pop sp on sp.sector = i.pack->>'sector'),
  dedup as (select distinct on (pack, measure) pack, measure, source, rank from cand order by pack, measure, rank),
  ranked as (select *, row_number() over (partition by pack order by rank) rn from dedup)
  insert into intelligence.pack_kpis(pack, measure, source, rank)
  select pack, measure, source, rn from ranked where rn <= 14;
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function intelligence.industry_kpis_full(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_code text := (select code from core.tenant_industry where tenant_id = p_tenant);
begin
  if v_code is null then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('label', m.label, 'measure', m.key, 'unit', m.unit, 'period', m.period,
            'higher_is_better', m.higher_is_better, 'description', m.description, 'source', pk.source, 'tracked', true,
            'value', core.kpi_run(p_tenant, m.fn)) order by pk.rank)
    from intelligence.pack_kpis pk join core.kpi_measures m on m.key = pk.measure where pk.pack = v_code), '[]'::jsonb);
end $$;

select intelligence.rebuild_pack_kpis();

-- Nightly: peer stats after every company is refreshed
create or replace function intelligence.refresh_all()
returns int language plpgsql security definer set search_path = '' as $$
declare t uuid; n int := 0;
begin
  for t in select distinct tenant_id from accounting.journal_lines loop
    begin perform intelligence.refresh_company(t); n := n+1;
    exception when others then raise warning 'intelligence refresh failed for %: %', t, sqlerrm; end;
  end loop;
  perform intelligence.refresh_peer_stats();
  return n;
end $$;
select intelligence.refresh_peer_stats();

-- The industry report in the CEO view uses the fuller list
do $mig$
declare src text;
begin
  src := pg_get_functiondef('analytics.ceo_report(uuid,text)'::regprocedure);
  src := replace(src, 'k := core.industry_kpis(p_tenant);', 'k := intelligence.industry_kpis_full(p_tenant);');
  src := replace(src, '''tracked'', case when (x->>''tracked'')::boolean then ''Yes'' else ''Not tracked yet'' end))',
                      '''tracked'', case x->>''source'' when ''pack'' then ''Your industry'' when ''sector'' then ''Similar industries'' else ''Every business'' end))');
  src := replace(src, '{"key":"tracked","label":"Tracked","type":"text"}', '{"key":"tracked","label":"From","type":"text"}');
  if position('industry_kpis_full' in src) = 0 or position('Similar industries' in src) = 0 then raise exception 'ceo_report patch did not apply'; end if;
  execute src;
end $mig$;

revoke all on function intelligence.refresh_peer_stats(), intelligence.rebuild_pack_kpis(), intelligence.industry_kpis_full(uuid),
  intelligence.refresh_all() from public, anon, authenticated;
revoke all on function analytics.ceo_drivers(uuid, text), analytics.ceo_save_note(uuid, uuid, jsonb, text), analytics.ceo_notes(uuid),
  analytics.ceo_benchmarks(uuid), analytics.ceo_report(uuid, text) from public, anon;
grant execute on function analytics.ceo_drivers(uuid, text), analytics.ceo_save_note(uuid, uuid, jsonb, text), analytics.ceo_notes(uuid),
  analytics.ceo_benchmarks(uuid), analytics.ceo_report(uuid, text) to authenticated;
