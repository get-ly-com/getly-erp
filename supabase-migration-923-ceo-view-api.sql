-- 923: CEO view API (Analytics → CEO view, /saas/analytics/ceo)
--
-- The engine lives in schema `intelligence` and was applied on 2026-11-21 as database migrations
-- 838_ceo_reports_schema_and_tables, 839_ceo_intelligence_system_core_v2 and
-- 840_ceo_intelligence_phase1_real_data (that 840 is NOT the repo's 840-proforma-invoices file).
-- It computes company metrics from the general ledger, invoices, bills and headcount
-- (intelligence.compute_metrics), keeps 12 month-end snapshots plus today, raises RED/YELLOW alerts
-- (intelligence.evaluate_alerts) and refreshes every company nightly at 02:15 UTC (cron job
-- intelligence-daily-refresh).
--
-- `intelligence` is not exposed to the API, so the app reads it through these functions in
-- `analytics` (exposed), following the ERP's p_tenant convention.
-- Who sees it: owner, admin and accountant of that company, unless an Access Brain rule denies
-- accounting.view. Acknowledging alerts and refreshing: owner and admin only.

create or replace function analytics.ceo_role(p_tenant uuid)
returns text language plpgsql stable security definer set search_path = '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null or r not in ('owner','admin','accountant') or access.gate(p_tenant, 'accounting.view') = 'deny' then
    raise exception 'Only the owner, admins and accountants can open the CEO view' using errcode = '42501';
  end if;
  return r;
end $$;

create or replace function analytics.ceo_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  return jsonb_build_object(
    'role', v_role,
    'can_act', v_role in ('owner','admin'),
    'base', accounting.base_currency(p_tenant),
    'as_of', (select max(snapshot_date) from intelligence.company_snapshots where company_id = p_tenant),
    'computed_at', (select max((calculated_metrics->>'computed_at')::timestamptz) from intelligence.company_snapshots where company_id = p_tenant),
    'metrics', (select metrics from intelligence.company_snapshots where company_id = p_tenant order by snapshot_date desc limit 1),
    'prev', (select metrics from intelligence.company_snapshots where company_id = p_tenant
               and snapshot_date < (select max(snapshot_date) from intelligence.company_snapshots where company_id = p_tenant)
             order by snapshot_date desc limit 1),
    'trend', coalesce((select jsonb_agg(jsonb_build_object(
               'date', snapshot_date,
               'revenue', metrics->'revenue_30d', 'expenses', metrics->'expenses_30d',
               'profit', metrics->'net_profit_30d', 'cash', metrics->'cash_balance') order by snapshot_date)
             from intelligence.company_snapshots where company_id = p_tenant), '[]'::jsonb),
    'forecast', coalesce((select jsonb_object_agg(metric_name, jsonb_build_object('next', predicted_next_month, 'direction', trend_direction, 'change', trend_percent_change))
             from (select distinct on (metric_name) metric_name, predicted_next_month, trend_direction, trend_percent_change
                   from intelligence.metric_history where company_id = p_tenant order by metric_name, recorded_date desc) h), '{}'::jsonb),
    'alerts', coalesce((select jsonb_agg(jsonb_build_object(
               'id', id, 'level', alert_level, 'metric', metric_name, 'issue', threshold_violated,
               'value', current_value, 'target', target_value, 'impact', financial_impact,
               'action', recommended_action, 'status', status, 'since', triggered_at, 'acknowledged_at', acknowledged_at)
             order by case alert_level when 'RED' then 0 else 1 end, financial_impact desc nulls last)
             from intelligence.real_time_alerts where company_id = p_tenant and status in ('active','acknowledged')), '[]'::jsonb),
    'resolved', coalesce((select jsonb_agg(x order by x->>'resolved_at' desc) from (
               select jsonb_build_object('id', id, 'level', alert_level, 'metric', metric_name, 'issue', threshold_violated, 'resolved_at', resolved_at) x
               from intelligence.real_time_alerts where company_id = p_tenant and status = 'resolved'
               order by resolved_at desc limit 10) r), '[]'::jsonb)
  );
end $$;

create or replace function analytics.ceo_alert_status(p_tenant uuid, p_alert uuid, p_status text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant);
begin
  if v_role not in ('owner','admin') then
    raise exception 'Only the owner and admins can change alerts' using errcode = '42501';
  end if;
  if p_status not in ('acknowledged','active') then
    raise exception 'Status must be acknowledged or active';
  end if;
  update intelligence.real_time_alerts
     set status = p_status,
         acknowledged_at = case when p_status = 'acknowledged' then now() end
   where id = p_alert and company_id = p_tenant and status in ('active','acknowledged');
  if not found then raise exception 'That alert is no longer open'; end if;
  return jsonb_build_object('success', true);
end $$;

-- Recompute now instead of waiting for the nightly run (at most once every 5 minutes per company)
create or replace function analytics.ceo_refresh(p_tenant uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); v_last timestamptz;
begin
  if v_role not in ('owner','admin') then
    raise exception 'Only the owner and admins can refresh the CEO view' using errcode = '42501';
  end if;
  select max((calculated_metrics->>'computed_at')::timestamptz) into v_last
    from intelligence.company_snapshots where company_id = p_tenant and snapshot_date = current_date;
  if v_last > now() - interval '5 minutes' then
    return jsonb_build_object('success', true, 'skipped', true);
  end if;
  return intelligence.refresh_company(p_tenant) || jsonb_build_object('success', true);
end $$;

revoke all on function analytics.ceo_role(uuid), analytics.ceo_overview(uuid),
  analytics.ceo_alert_status(uuid, uuid, text), analytics.ceo_refresh(uuid) from public, anon;
grant execute on function analytics.ceo_overview(uuid), analytics.ceo_alert_status(uuid, uuid, text),
  analytics.ceo_refresh(uuid) to authenticated;

-- The engine's earlier helper bypassed tenant checks when called directly; nobody should call it
revoke all on function intelligence.get_ceo_dashboard(uuid) from public, anon, authenticated;
