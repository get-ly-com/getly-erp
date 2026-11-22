-- 1113: Report actions go into the 90-day CEO plan (migration 937), so the plan is the one tracker for everything.
-- The six consulting reports (Cash and profit diagnostic, Customer profit, Cost cut, Pricing, Staff, Growth) get an
-- "Add to plan" button. Items keep source 'report' and a key 'rep:<report>:<finding>', so adding twice updates the
-- open item instead of making a second one. Where a finding maps to a figure the daily snapshot tracks, the item gets
-- that figure as its measure, today's value as the baseline and a target, so progress is measured from the books.
-- 1. intelligence.build_plan no longer auto-closes report items (their cause is not one build_plan looks for).
-- 2. analytics.ceo_plan_add(p_tenant, p_item) for owners and admins (same people who can build the plan).

DO $do$
DECLARE d TEXT := pg_get_functiondef('intelligence.build_plan(uuid)'::regprocedure);
BEGIN
  IF position($q$source <> 'report' and not (key = any(keys))$q$ IN d) = 0 THEN
    IF position($q$and not (key = any(keys))$q$ IN d) = 0 THEN RAISE EXCEPTION '1113: auto-close rule not found in build_plan'; END IF;
    d := replace(d, $q$and not (key = any(keys))$q$, $q$and source <> 'report' and not (key = any(keys))$q$);
    EXECUTE d;
  END IF;
END
$do$;

create or replace function analytics.ceo_plan_add(p_tenant uuid, p_item jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_role text := analytics.ceo_role(p_tenant);
  rep text := p_item->>'report';
  fkey text := p_item->>'key';
  k text;
  v_title text := left(btrim(coalesce(p_item->>'title', '')), 200);
  v_metric text := p_item->>'metric';
  v_dir text := p_item->>'direction';
  v_base numeric; v_target numeric; v_impact numeric; v_days int; v_link text := p_item->>'link';
  m jsonb; v_id uuid; existed boolean;
begin
  if v_role not in ('owner', 'admin') then raise exception 'Only the owner and admins can change the plan' using errcode = '42501'; end if;
  if rep not in ('diagnostic', 'customer_profit', 'cost_cut', 'pricing', 'staff', 'growth') then raise exception 'Unknown report' using errcode = '22023'; end if;
  if coalesce(fkey, '') !~ '^[a-z0-9_]{1,40}$' then raise exception 'Unknown finding' using errcode = '22023'; end if;
  if v_title = '' then raise exception 'The action needs a title' using errcode = '22023'; end if;
  if v_link is not null and v_link !~ '^/saas/[A-Za-z0-9/_?=&-]{0,200}$' then v_link := null; end if;
  if v_metric is not null and v_metric not in ('ar_overdue', 'ar_overdue_pct', 'dso_days', 'top_customer_share_pct', 'revenue_growth_pct', 'net_margin_pct', 'expenses_30d', 'ap_overdue') then v_metric := null; end if;
  if v_dir not in ('up', 'down') then v_dir := null; end if;
  if v_metric is null then v_dir := null; end if;
  v_impact := case when (p_item->>'impact') ~ '^-?[0-9]+(\.[0-9]+)?$' then round((p_item->>'impact')::numeric, 2) end;
  v_days := least(greatest(coalesce(case when (p_item->>'days') ~ '^[0-9]{1,3}$' then (p_item->>'days')::int end, 30), 7), 100);
  k := 'rep:' || rep || ':' || fkey;

  if v_metric is not null then
    select metrics into m from intelligence.company_snapshots where company_id = p_tenant order by snapshot_date desc limit 1;
    v_base := (m->>v_metric)::numeric;
    v_target := case when (p_item->>'target') ~ '^-?[0-9]+(\.[0-9]+)?$' then (p_item->>'target')::numeric
                     when v_base is null then null
                     when v_dir = 'down' then round(v_base / 2, 2) else round(v_base * 1.1, 2) end;
  end if;

  select exists (select 1 from intelligence.ceo_plan_items where company_id = p_tenant and key = k and status in ('open', 'in_progress')) into existed;
  insert into intelligence.ceo_plan_items as p (company_id, key, source, title, why, steps, metric, direction, baseline, target, impact, priority, due_on, link)
  values (p_tenant, k, 'report', v_title, left(p_item->>'why', 1000),
          coalesce((select jsonb_agg(left(s, 300)) from (select jsonb_array_elements_text(case when jsonb_typeof(p_item->'steps') = 'array' then p_item->'steps' else '[]'::jsonb end) s limit 6) z), '[]'::jsonb),
          v_metric, v_dir, v_base, v_target, v_impact,
          case when coalesce(v_impact, 0) >= 10000 then 20 when coalesce(v_impact, 0) >= 1000 then 40 else 70 end,
          current_date + v_days, v_link)
  on conflict (company_id, key) where status in ('open', 'in_progress')
  do update set title = excluded.title, why = excluded.why, steps = excluded.steps, impact = excluded.impact, link = excluded.link, updated_at = now()
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'updated', existed, 'measured', v_metric is not null and v_base is not null);
end $$;
revoke all on function analytics.ceo_plan_add(uuid, jsonb) from public, anon;
grant execute on function analytics.ceo_plan_add(uuid, jsonb) to authenticated;

notify pgrst, 'reload schema';
