-- 952: nightly email when benchmarks or strategy turn worse (rules, no AI)
--
-- intelligence.ceo_watch_tick() runs at 02:50 UTC (after the 02:15 intelligence refresh). For every company with a
-- snapshot this week it works out what is currently flagged:
--   bench:<metric>:act        a measure is on the wrong side of its rule-of-thumb "act" line
--   peer:<metric>:bottom      a measure is in the bottom quarter of its peer group (groups of 5 or more)
--   strategy:<title>          a strategy finding with tone 'warn' (numbers stripped from the title so it stays stable)
-- Keys not seen before -> one in-app notification per owner/admin listing them (category 'strategy', email right away
-- unless switched off). Keys that clear are forgotten, so a problem that comes back is reported again.
-- The first run for a company records what is already flagged without notifying, so nobody gets a backlog email.
--
-- The benchmark and strategy rules move into intelligence.benchmarks_core / strategy_core (no role check) so the job
-- can run them without a signed-in user; analytics.ceo_benchmarks / ceo_strategy keep the role check and wrap them.

-- ---------------------------------------------------------------- 1. rules without the role check
do $$
declare d text; n text;
begin
  d := pg_get_functiondef('analytics.ceo_benchmarks(uuid)'::regprocedure);
  n := replace(d, 'FUNCTION analytics.ceo_benchmarks(p_tenant uuid)', 'FUNCTION intelligence.benchmarks_core(p_tenant uuid)');
  n := replace(n, 'v_role text := analytics.ceo_role(p_tenant);', 'v_role text := null;');
  if n = d or position('v_role text := null;' in n) = 0 then raise exception '952: anchor missing in ceo_benchmarks'; end if;
  execute n;

  d := pg_get_functiondef('analytics.ceo_strategy(uuid)'::regprocedure);
  n := replace(d, 'FUNCTION analytics.ceo_strategy(p_tenant uuid)', 'FUNCTION intelligence.strategy_core(p_tenant uuid)');
  n := replace(n, 'v_role text := analytics.ceo_role(p_tenant);', 'v_role text := null;');
  if n = d or position('v_role text := null;' in n) = 0 then raise exception '952: anchor missing in ceo_strategy'; end if;
  execute n;
end $$;

create or replace function analytics.ceo_benchmarks(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return intelligence.benchmarks_core(p_tenant);
end $$;

create or replace function analytics.ceo_strategy(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return intelligence.strategy_core(p_tenant) || jsonb_build_object('can_edit', v_role in ('owner','admin'));
end $$;

-- ---------------------------------------------------------------- 2. what is flagged now, and what was flagged before
create table if not exists intelligence.watch_state (
  tenant_id uuid not null, key text not null, text text not null,
  first_seen timestamptz not null default now(), last_seen timestamptz not null default now(),
  primary key (tenant_id, key));
create table if not exists intelligence.watch_runs (tenant_id uuid primary key, last_run timestamptz not null default now(), last_notified int not null default 0);
alter table intelligence.watch_state enable row level security;
alter table intelligence.watch_runs enable row level security;

create or replace function intelligence.watch_flags(p_tenant uuid)
returns table(key text, text text) language plpgsql stable security definer set search_path = '' as $$
declare b jsonb := intelligence.benchmarks_core(p_tenant); s jsonb := intelligence.strategy_core(p_tenant); x jsonb;
  label text; unit text; v text;
begin
  for x in select * from jsonb_array_elements(coalesce(b->'metrics', '[]')) loop
    label := case x->>'metric' when 'net_margin_pct' then 'Net margin' when 'revenue_growth_pct' then 'Sales growth'
      when 'cash_runway_months' then 'Cash runway' when 'dso_days' then 'Days to get paid' when 'ar_overdue_pct' then 'Overdue receivables'
      when 'top_customer_share_pct' then 'Biggest customer share' when 'revenue_per_employee_annual' then 'Sales per employee' else x->>'metric' end;
    unit := case when x->>'metric' like '%_pct' then '%' when x->>'metric' = 'dso_days' then ' days' when x->>'metric' = 'cash_runway_months' then ' months' else '' end;
    v := coalesce((x->>'you') || unit, '?');
    if x->'reference'->>'verdict' = 'act' then
      key := 'bench:' || (x->>'metric') || ':act';
      text := label || ' is ' || v || ', past the line where action is needed ('
        || case when (x->>'higher_is_better')::boolean then 'below ' else 'above ' end || (x->'reference'->>'act') || unit || '; healthy is '
        || case when (x->>'higher_is_better')::boolean then 'at least ' else 'at most ' end || (x->'reference'->>'good') || unit || ').';
      return next;
    end if;
    if x->>'quartile' = 'bottom' then
      key := 'peer:' || (x->>'metric') || ':bottom';
      text := label || ' is in the bottom quarter of ' || (x->>'n') || ' similar Get-ly companies (you ' || v || ', middle ' || coalesce(x->>'p50', '?') || unit || ').';
      return next;
    end if;
  end loop;
  for x in select * from jsonb_array_elements(coalesce(s->'findings', '[]')) loop
    if x->>'tone' = 'warn' then
      key := 'strategy:' || left(regexp_replace(lower(x->>'title'), '[-0-9.,%]+', '#', 'g'), 200);
      text := (x->>'title') || '. ' || (x->>'text');
      return next;
    end if;
  end loop;
end $$;

-- ---------------------------------------------------------------- 3. the nightly job
create or replace function intelligence.ceo_watch_tick(p_only uuid default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare t uuid; first_run boolean; now_rows jsonb; new_rows jsonb; n_new int; companies int := 0; notified int := 0; seeded int := 0; failed int := 0;
  v_body text; m record;
begin
  for t in select distinct s.company_id from intelligence.company_snapshots s
           join public.tenants tn on tn.id = s.company_id
           where s.snapshot_date > current_date - 7 and (p_only is null or s.company_id = p_only) loop
    begin
      companies := companies + 1;
      first_run := not exists (select 1 from intelligence.watch_runs where tenant_id = t);

      select coalesce(jsonb_agg(jsonb_build_object('key', f.key, 'text', f.text)), '[]'::jsonb) into now_rows
        from (select distinct on (f0.key) f0.key, f0.text from intelligence.watch_flags(t) f0 order by f0.key) f;

      select coalesce(jsonb_agg(e order by e->>'key'), '[]'::jsonb), count(*) into new_rows, n_new
        from jsonb_array_elements(now_rows) e
        where not exists (select 1 from intelligence.watch_state st where st.tenant_id = t and st.key = e->>'key');

      delete from intelligence.watch_state st where st.tenant_id = t
        and not exists (select 1 from jsonb_array_elements(now_rows) e where e->>'key' = st.key);
      insert into intelligence.watch_state(tenant_id, key, text)
        select t, e->>'key', e->>'text' from jsonb_array_elements(now_rows) e
        on conflict (tenant_id, key) do update set last_seen = now(), text = excluded.text;

      if first_run then
        seeded := seeded + 1;
      elsif n_new > 0 then
        select string_agg('- ' || (e->>'text'), E'\n') into v_body from jsonb_array_elements(new_rows) e;
        for m in select tm.user_id from public.tenant_members tm
                 where tm.tenant_id = t and access.base_role(t, tm.user_id) in ('owner','admin') loop
          insert into crm.notifications(tenant_id, user_id, title, body, link, dedupe_key, category, created_at)
          values (t, m.user_id,
                  case when n_new = 1 then 'New on your CEO view: 1 thing got worse' else 'New on your CEO view: ' || n_new || ' things got worse' end,
                  left(v_body, 1000), '/saas/analytics/ceo', 'ceo-watch:' || t || ':' || current_date, 'strategy', now());
          notified := notified + 1;
        end loop;
      end if;

      insert into intelligence.watch_runs(tenant_id, last_run, last_notified) values (t, now(), case when first_run then 0 else n_new end)
        on conflict (tenant_id) do update set last_run = now(), last_notified = excluded.last_notified;
    exception when others then
      failed := failed + 1;
      raise warning 'ceo_watch_tick skipped %: %', t, sqlerrm;
    end;
  end loop;
  return jsonb_build_object('companies', companies, 'first_runs', seeded, 'notifications', notified, 'failed', failed);
end $$;

-- ---------------------------------------------------------------- 4. email category, on by default
create or replace function core.notification_categories()
returns table(key text, label text, hint text, locked boolean, sort integer)
language sql immutable set search_path = '' as $function$
  VALUES
    ('questions', 'Questions for you', 'When someone asks you why a number moved, and the answers to your questions. Email is on unless you turn it off', false, -1),
    ('strategy', 'Benchmarks and strategy', 'At most one note a night when a measure crosses its rule-of-thumb line, falls to the bottom quarter of similar companies, or a new strategy warning appears. Email is on unless you turn it off', false, 0),
    ('sales', 'Sales and customers', 'Deals, quotes, leads, customer health and partners', false, 1),
    ('finance', 'Money', 'Invoices, bills, payments, spend and travel', false, 2),
    ('people', 'People and HR', 'Leave, overtime, loans, rota, reviews and contractors', false, 3),
    ('operations', 'Stock and operations', 'Stock, orders, the shop, field jobs and devices', false, 4),
    ('projects', 'Projects and calendar', 'Projects, tasks, time and bookings', false, 5),
    ('documents', 'Documents and contracts', 'Contracts, signatures and shared files', false, 6),
    ('governance', 'Governance and risk', 'Policies, risks, incidents and speak-up cases', false, 7),
    ('messages', 'Messages and social', 'Chat, the team inbox, discussions and social posts', false, 8),
    ('marketing', 'Marketing', 'Campaigns, events and journeys', false, 9),
    ('system', 'Assistant and connections', 'Suggestions from the assistant, connected apps and reports', false, 10),
    ('security', 'Security and access', 'Access changes and account alerts. These always show in the app', true, 11),
    ('general', 'Everything else', 'Alerts that don''t belong to one area', false, 12)
$function$;

do $$
declare d text; n text;
begin
  d := pg_get_functiondef('core.notification_route()'::regprocedure);
  n := replace(d, 'IF NEW.category = ''questions'' THEN', 'IF NEW.category IN (''questions'', ''strategy'') THEN');
  if n = d then raise exception '952: anchor missing in core.notification_route'; end if;
  execute n;

  d := pg_get_functiondef('core.notification_prefs_get(uuid)'::regprocedure);
  n := replace(d, 'CASE WHEN c.key = ''questions'' THEN', 'CASE WHEN c.key IN (''questions'', ''strategy'') THEN');
  if n = d then raise exception '952: anchor missing in core.notification_prefs_get'; end if;
  execute n;
end $$;

-- ---------------------------------------------------------------- 5. grants and schedule
revoke all on function intelligence.benchmarks_core(uuid) from public, anon, authenticated;
revoke all on function intelligence.strategy_core(uuid) from public, anon, authenticated;
revoke all on function intelligence.watch_flags(uuid) from public, anon, authenticated;
revoke all on function intelligence.ceo_watch_tick(uuid) from public, anon, authenticated;
revoke all on function analytics.ceo_benchmarks(uuid) from public, anon;
revoke all on function analytics.ceo_strategy(uuid) from public, anon;
grant execute on function analytics.ceo_benchmarks(uuid) to authenticated;
grant execute on function analytics.ceo_strategy(uuid) to authenticated;

select cron.unschedule('ceo-watch-nightly') where exists (select 1 from cron.job where jobname = 'ceo-watch-nightly');
select cron.schedule('ceo-watch-nightly', '50 2 * * *', 'select intelligence.ceo_watch_tick()');
