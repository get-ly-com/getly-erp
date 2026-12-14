-- 5500 Decision diary.
--
-- The CEO view already checks its own plan items against a target (intelligence.ceo_plan_items -> plan_results) and
-- lets the owner pick an option on system-made decisions (analytics.ceo_decide). What it can't hold is the owner's
-- own calls: "hire a second cleaner", "drop the night shift", "raise prices 5%". The diary records each one with
-- why, what else was on the table, what you expect (optionally one of the daily snapshot numbers, up or down, by
-- how much) and how sure you are. The number on the day is kept. On the review date the diary reads the same number
-- again, marks it worked / didn't, asks the owner what they learned, and keeps a track record, including whether
-- their confidence matches how often they are right. Rules only, no AI.

create table if not exists analytics.decision_diary (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  title text not null check (length(btrim(title)) between 3 and 200),
  why text,
  alternatives text,
  expect text,
  metric text,
  direction text check (direction in ('up', 'down')),
  expect_pct numeric check (expect_pct is null or expect_pct between 0 and 1000),
  confidence int check (confidence between 1 and 5),
  review_on date not null,
  baseline numeric, baseline_on date,
  result numeric, result_on date, met boolean,
  status text not null default 'open' check (status in ('open', 'due', 'reviewed', 'dropped')),
  outcome text, lesson text,
  created_by uuid not null, created_at timestamptz not null default now(),
  reviewed_by uuid, reviewed_at timestamptz,
  check ((metric is null) = (direction is null))
);
create index if not exists decision_diary_idx on analytics.decision_diary (tenant_id, created_at desc);
create index if not exists decision_diary_due_idx on analytics.decision_diary (review_on) where status = 'open';
alter table analytics.decision_diary enable row level security;
revoke all on analytics.decision_diary from public, anon, authenticated;

-- The numbers a decision can be checked against: the keys of intelligence.company_snapshots.metrics
create or replace function analytics.diary_metrics()
returns jsonb language sql immutable set search_path to '' as $$
  select '[
    {"key":"revenue_30d","label":"Sales, last 30 days","money":true,"good":"up"},
    {"key":"net_profit_30d","label":"Profit, last 30 days","money":true,"good":"up"},
    {"key":"net_margin_pct","label":"Profit margin %","money":false,"good":"up"},
    {"key":"expenses_30d","label":"Costs, last 30 days","money":true,"good":"down"},
    {"key":"cash_balance","label":"Cash in the bank","money":true,"good":"up"},
    {"key":"cash_runway_months","label":"Months of cash left","money":false,"good":"up"},
    {"key":"dso_days","label":"Days to get paid","money":false,"good":"down"},
    {"key":"ar_overdue","label":"Overdue from customers","money":true,"good":"down"},
    {"key":"ap_overdue","label":"Overdue to suppliers","money":true,"good":"down"},
    {"key":"top_customer_share_pct","label":"Biggest customer''s share %","money":false,"good":"down"},
    {"key":"headcount","label":"People on payroll","money":false,"good":null},
    {"key":"revenue_per_employee_annual","label":"Sales per person, a year","money":true,"good":"up"}
  ]'::jsonb
$$;

create or replace function analytics.diary_metric_now(p_tenant uuid, p_metric text)
returns table (val numeric, on_date date) language sql stable security definer set search_path to '' as $$
  select (s.metrics->>p_metric)::numeric, s.snapshot_date
  from intelligence.company_snapshots s
  where s.company_id = p_tenant and s.metrics ? p_metric
  order by s.snapshot_date desc limit 1
$$;

-- Did the number move the way you expected? null when there is nothing to compare.
create or replace function analytics.diary_met(p_dir text, p_pct numeric, p_base numeric, p_result numeric)
returns boolean language sql immutable set search_path to '' as $$
  select case
    when p_dir is null or p_base is null or p_result is null then null
    when p_dir = 'up' then p_result > p_base + abs(p_base) * coalesce(p_pct, 0) / 100
    else p_result < p_base - abs(p_base) * coalesce(p_pct, 0) / 100 end
$$;

create or replace function analytics.diary_add(p_tenant uuid, p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid; v_metric text := nullif(p->>'metric', ''); v_base numeric; v_on date; v_review date := (p->>'review_on')::date;
begin
  perform analytics.ceo_role(p_tenant);
  if length(btrim(coalesce(p->>'title', ''))) < 3 then raise exception 'Say what you decided' using errcode = '22023'; end if;
  if v_review is null or v_review <= current_date or v_review > current_date + 730 then
    raise exception 'Pick a review date between tomorrow and two years from now' using errcode = '22023';
  end if;
  if v_metric is not null then
    if not exists (select 1 from jsonb_array_elements(analytics.diary_metrics()) m where m->>'key' = v_metric) then
      raise exception 'Unknown number to check' using errcode = '22023';
    end if;
    if coalesce(p->>'direction', '') not in ('up', 'down') then raise exception 'Say whether it should go up or down' using errcode = '22023'; end if;
    select val, on_date into v_base, v_on from analytics.diary_metric_now(p_tenant, v_metric);
  end if;
  insert into analytics.decision_diary (tenant_id, title, why, alternatives, expect, metric, direction, expect_pct, confidence,
    review_on, baseline, baseline_on, created_by)
  values (p_tenant, left(btrim(p->>'title'), 200), left(nullif(btrim(p->>'why'), ''), 2000), left(nullif(btrim(p->>'alternatives'), ''), 2000),
    left(nullif(btrim(p->>'expect'), ''), 1000), v_metric, case when v_metric is not null then p->>'direction' end,
    case when v_metric is not null then nullif(p->>'expect_pct', '')::numeric end,
    nullif(p->>'confidence', '')::int, v_review, v_base, v_on, (select auth.uid()))
  returning id into v_id;
  return analytics.diary_view(p_tenant);
end $$;

-- Look back: write what happened and what you learned. The number is read again now (or kept from the due-date check).
create or replace function analytics.diary_review(p_tenant uuid, p_id uuid, p_outcome text, p_lesson text, p_worked boolean default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare d analytics.decision_diary; v_res numeric; v_on date;
begin
  perform analytics.ceo_role(p_tenant);
  select * into d from analytics.decision_diary where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Not found' using errcode = 'P0002'; end if;
  if d.status in ('reviewed', 'dropped') then raise exception 'Already closed' using errcode = '22023'; end if;
  if d.metric is not null and d.result is null then
    select val, on_date into v_res, v_on from analytics.diary_metric_now(p_tenant, d.metric);
  end if;
  update analytics.decision_diary set
    result = coalesce(d.result, v_res), result_on = coalesce(d.result_on, v_on),
    -- the number decides when there is one; otherwise the owner's own yes/no
    met = coalesce(analytics.diary_met(d.direction, d.expect_pct, d.baseline, coalesce(d.result, v_res)), p_worked),
    outcome = left(nullif(btrim(p_outcome), ''), 2000), lesson = left(nullif(btrim(p_lesson), ''), 2000),
    status = 'reviewed', reviewed_by = (select auth.uid()), reviewed_at = now()
  where id = d.id;
  return analytics.diary_view(p_tenant);
end $$;

create or replace function analytics.diary_drop(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  update analytics.decision_diary set status = 'dropped', reviewed_by = (select auth.uid()), reviewed_at = now()
   where id = p_id and tenant_id = p_tenant and status in ('open', 'due');
  if not found then raise exception 'Not found or already closed' using errcode = 'P0002'; end if;
  return analytics.diary_view(p_tenant);
end $$;

create or replace function analytics.diary_view(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return jsonb_build_object(
    'base', accounting.base_currency(p_tenant),
    'metrics', (select jsonb_agg(m || jsonb_build_object('now', (select val from analytics.diary_metric_now(p_tenant, m->>'key'))))
                  from jsonb_array_elements(analytics.diary_metrics()) m),
    'entries', coalesce((select jsonb_agg(jsonb_build_object(
        'id', d.id, 'title', d.title, 'why', d.why, 'alternatives', d.alternatives, 'expect', d.expect,
        'metric', d.metric, 'direction', d.direction, 'expect_pct', d.expect_pct, 'confidence', d.confidence,
        'review_on', d.review_on, 'baseline', d.baseline, 'baseline_on', d.baseline_on,
        'result', d.result, 'result_on', d.result_on, 'met', d.met, 'status', d.status,
        'outcome', d.outcome, 'lesson', d.lesson, 'created_at', d.created_at, 'reviewed_at', d.reviewed_at,
        'now', case when d.metric is not null and d.status in ('open', 'due') then (select val from analytics.diary_metric_now(p_tenant, d.metric)) end,
        'by', (select coalesce(u.raw_user_meta_data->>'full_name', u.email) from auth.users u where u.id = d.created_by))
      order by case d.status when 'due' then 0 when 'open' then 1 else 2 end, d.review_on, d.created_at desc)
      from analytics.decision_diary d where d.tenant_id = p_tenant), '[]'::jsonb),
    'record', (select jsonb_build_object(
        'reviewed', count(*) filter (where status = 'reviewed'),
        'worked', count(*) filter (where status = 'reviewed' and met),
        'missed', count(*) filter (where status = 'reviewed' and met = false),
        'open', count(*) filter (where status in ('open', 'due')),
        'due', count(*) filter (where status = 'due'),
        -- calibration: how often you were right at each confidence level
        'by_confidence', (select coalesce(jsonb_agg(jsonb_build_object('confidence', c, 'n', n, 'worked', w) order by c), '[]'::jsonb)
                            from (select confidence c, count(*) n, count(*) filter (where met) w from analytics.decision_diary
                                  where tenant_id = p_tenant and status = 'reviewed' and met is not null and confidence is not null group by confidence) z))
      from analytics.decision_diary where tenant_id = p_tenant));
end $$;

-- Daily: decisions whose review date has come get their number read and the person who made them is asked to look back
create or replace function analytics.diary_due_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare d analytics.decision_diary; v_res numeric; v_on date; n int := 0; m jsonb;
begin
  for d in select * from analytics.decision_diary where status = 'open' and review_on <= current_date for update skip locked loop
    v_res := null; v_on := null;
    if d.metric is not null then
      select val, on_date into v_res, v_on from analytics.diary_metric_now(d.tenant_id, d.metric);
    end if;
    update analytics.decision_diary set status = 'due', result = v_res, result_on = v_on,
      met = analytics.diary_met(d.direction, d.expect_pct, d.baseline, v_res) where id = d.id;
    select x into m from jsonb_array_elements(analytics.diary_metrics()) x where x->>'key' = d.metric;
    insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
    values (d.tenant_id, d.created_by, 'Look back: ' || left(d.title, 150),
      left('You decided this on ' || to_char(d.created_at, 'FMDD Mon YYYY') || '.'
        || coalesce(' You expected: ' || d.expect, '')
        || case when m is not null and d.baseline is not null and v_res is not null
                then E'\n' || (m->>'label') || ' was ' || round(d.baseline, 2) || ', now ' || round(v_res, 2)
                     || case when analytics.diary_met(d.direction, d.expect_pct, d.baseline, v_res) then ': it moved the way you expected.' else ': it did not move the way you expected.' end
                else '' end
        || E'\nWrite down what happened and what you learned.', 2000),
      '/dashboard/analytics/ceo#diary', 'diary:' || d.id, 'insights')
    on conflict do nothing;
    n := n + 1;
  end loop;
  return n;
end $$;

revoke all on function analytics.diary_metrics(), analytics.diary_metric_now(uuid, text), analytics.diary_met(text, numeric, numeric, numeric),
  analytics.diary_due_tick() from public, anon, authenticated;
revoke all on function analytics.diary_add(uuid, jsonb), analytics.diary_review(uuid, uuid, text, text, boolean),
  analytics.diary_drop(uuid, uuid), analytics.diary_view(uuid) from public, anon;
grant execute on function analytics.diary_add(uuid, jsonb), analytics.diary_review(uuid, uuid, text, text, boolean),
  analytics.diary_drop(uuid, uuid), analytics.diary_view(uuid) to authenticated;

select cron.schedule('decision-diary-daily', '0 6 * * *', 'select analytics.diary_due_tick()')
 where not exists (select 1 from cron.job where jobname = 'decision-diary-daily');
