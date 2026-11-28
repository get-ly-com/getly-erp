-- 1600: Cost of waiting on the CEO view.
-- For opportunities and decisions the intelligence engine already raised (intelligence.opportunities,
-- intelligence.decision_engine) and that are still open after a week, show how long each has been waiting
-- and, where the opportunity has a monthly value, roughly how much has gone by unclaimed so far
-- (monthly value x days open / 30) and what each further week costs. Rules only, no AI, no new tables.
-- Read-only: it changes nothing. Same access as the CEO view (analytics.ceo_role).

create or replace function analytics.ceo_waiting(p_tenant uuid, p_min_days integer default 7)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_role text := analytics.ceo_role(p_tenant);
  v_min int := least(greatest(coalesce(p_min_days, 7), 0), 365);
  v_opps jsonb;
  v_decisions jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', x.id, 'title', x.title, 'status', x.status, 'link', x.link, 'since', x.created_at,
           'days', x.days, 'monthly', x.monthly, 'cash', x.cash,
           'missed', case when x.monthly > 0 then round(x.monthly * x.days / 30.0, 2) end,
           'per_week', case when x.monthly > 0 then round(x.monthly * 7 / 30.0, 2) end)
         order by coalesce(x.monthly * x.days / 30.0, 0) desc, coalesce(x.cash, 0) desc, x.days desc), '[]'::jsonb)
    into v_opps
  from (select o.id, o.title, o.status, o.link, o.created_at,
               (current_date - o.created_at::date) days,
               nullif(round(coalesce(o.monthly_impact, o.annual_impact / 12.0), 2), 0) monthly,
               nullif(o.cash_impact, 0) cash
          from intelligence.opportunities o
         where o.company_id = p_tenant and o.status in ('open', 'in_progress')
           and (current_date - o.created_at::date) >= v_min
           and (coalesce(o.monthly_impact, o.annual_impact, 0) > 0 or coalesce(o.cash_impact, 0) > 0)) x;

  select coalesce(jsonb_agg(jsonb_build_object(
           'id', d.id, 'question', d.decision_question, 'since', d.created_at,
           'days', current_date - d.created_at::date) order by d.created_at), '[]'::jsonb)
    into v_decisions
  from intelligence.decision_engine d
  where d.company_id = p_tenant and d.status = 'open'
    and (current_date - d.created_at::date) >= v_min;

  return jsonb_build_object(
    'min_days', v_min,
    'opportunities', v_opps,
    'decisions', v_decisions,
    'missed', coalesce((select sum((e->>'missed')::numeric) from jsonb_array_elements(v_opps) e), 0),
    'per_week', coalesce((select sum((e->>'per_week')::numeric) from jsonb_array_elements(v_opps) e), 0),
    'cash_waiting', coalesce((select sum((e->>'cash')::numeric) from jsonb_array_elements(v_opps) e), 0));
end;
$$;

revoke all on function analytics.ceo_waiting(uuid, integer) from public, anon;
grant execute on function analytics.ceo_waiting(uuid, integer) to authenticated;

notify pgrst, 'reload schema';
