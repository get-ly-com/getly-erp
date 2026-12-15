-- 8231 Predictive opportunity scoring (CRM gap register #25).
--
-- Every open deal gets a 0-100 "chance to win" score from plain rules, with the reasons listed so anyone can see
-- why (no AI, no outside calls). Report only: no deal is changed.
--   start          the stage's own probability, scaled to 40 points
--   +20 / +10      your past win rate on closed deals at this company (any won before: +10; 50%+ won: +20)
--   +15 / +5 / -10 last activity on the deal within 7 days / within 30 days / nothing for 30+ days
--   +10            a next step is booked (an open activity due today or later)
--   +5             a contact person is attached
--   -15 / -5       expected close date has passed / no close date set
--   -10            stuck: the deal has sat in the same stage for 45+ days
--   +10            the pipeline's base: this stage's historic win rate (deals that passed through it and later won) is 50%+
-- Score is clamped to 0-100 and banded: 70+ likely, 40-69 possible, under 40 at risk.
-- Depends on crm.g8230_member from 8230. Undo: supabase/rollback/8231_crm_deal_scoring_down.sql

create or replace function crm.g8231_compute(p_tenant uuid)
returns table (deal_id uuid, title text, company_id uuid, company text, owner_id uuid, stage text, value numeric,
               expected_close date, score int, band text, why jsonb)
language sql stable security definer set search_path to '' as $$
  with d as (
    select x.id, x.title, x.company_id, c.name company, x.owner_id, s.id stage_id, s.name stage, s.probability, x.value,
           x.expected_close, x.contact_id, x.stage_changed_at
      from crm.deals x join crm.stages s on s.id = x.stage_id left join crm.companies c on c.id = x.company_id
     where x.tenant_id = p_tenant and s.kind = 'open'),
  hist as (
    select x.company_id, count(*) filter (where s.kind = 'won') won, count(*) closed
      from crm.deals x join crm.stages s on s.id = x.stage_id
     where x.tenant_id = p_tenant and s.kind in ('won', 'lost') and x.company_id is not null
     group by x.company_id),
  stage_rate as (
    select h.to_stage_id stage_id,
           count(distinct h.deal_id) filter (where s.kind = 'won')::numeric / nullif(count(distinct h.deal_id) filter (where s.kind in ('won', 'lost')), 0) rate,
           count(distinct h.deal_id) filter (where s.kind in ('won', 'lost')) n
      from crm.deal_history h join crm.deals x on x.id = h.deal_id join crm.stages s on s.id = x.stage_id
     where h.tenant_id = p_tenant group by h.to_stage_id),
  act as (
    select a.deal_id, max(coalesce(a.done_at, a.created_at)) last_at,
           bool_or(a.done_at is null and a.due_on >= current_date) next_step
      from crm.activities a where a.tenant_id = p_tenant and a.deal_id is not null group by a.deal_id),
  parts as (
    select d.*, jsonb_build_array(
        jsonb_build_object('points', round(d.probability * 0.4), 'reason', 'Stage "' || d.stage || '" is set to ' || d.probability || '% likely'),
        case when h.closed > 0 and h.won::numeric / h.closed >= 0.5 then jsonb_build_object('points', 20, 'reason', 'You won ' || h.won || ' of ' || h.closed || ' past deals with this company')
             when h.won > 0 then jsonb_build_object('points', 10, 'reason', 'You have won with this company before') end,
        case when a.last_at > now() - interval '7 days' then jsonb_build_object('points', 15, 'reason', 'Worked on in the last 7 days')
             when a.last_at > now() - interval '30 days' then jsonb_build_object('points', 5, 'reason', 'Worked on in the last 30 days')
             else jsonb_build_object('points', -10, 'reason', 'No activity logged for 30+ days') end,
        case when a.next_step then jsonb_build_object('points', 10, 'reason', 'A next step is booked') end,
        case when d.contact_id is not null then jsonb_build_object('points', 5, 'reason', 'A contact person is attached') end,
        case when d.expected_close < current_date then jsonb_build_object('points', -15, 'reason', 'Expected close date has passed')
             when d.expected_close is null then jsonb_build_object('points', -5, 'reason', 'No expected close date') end,
        case when d.stage_changed_at < now() - interval '45 days' then jsonb_build_object('points', -10,
             'reason', 'In the same stage for ' || (current_date - d.stage_changed_at::date) || ' days') end,
        case when sr.n >= 5 and sr.rate >= 0.5 then jsonb_build_object('points', 10,
             'reason', round(sr.rate * 100) || '% of past deals that reached this stage were won') end
      ) raw
      from d left join hist h on h.company_id = d.company_id left join act a on a.deal_id = d.id
      left join stage_rate sr on sr.stage_id = d.stage_id),
  scored as (
    select p.*, (select coalesce(jsonb_agg(e), '[]'::jsonb) from jsonb_array_elements(p.raw) e where e <> 'null'::jsonb) why_list
      from parts p)
  select s.id, s.title, s.company_id, s.company, s.owner_id, s.stage, s.value, s.expected_close,
         least(100, greatest(0, (select coalesce(sum((e->>'points')::int), 0) from jsonb_array_elements(s.why_list) e)))::int,
         null::text, s.why_list
    from scored s;
$$;

create or replace function crm.g8231_deal_scores(p_tenant uuid, p_limit int default 300)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform crm.g8230_member(p_tenant, false);
  p_limit := least(greatest(coalesce(p_limit, 300), 1), 1000);
  with v as (
    select c.*, case when c.score >= 70 then 'likely' when c.score >= 40 then 'possible' else 'at_risk' end b
      from crm.g8231_compute(p_tenant) c),
  r as (select v.*, row_number() over (order by v.score desc, v.value desc nulls last, v.deal_id) rn from v)
  select jsonb_build_object(
    'totals', jsonb_build_object('open', count(*), 'likely', count(*) filter (where b = 'likely'),
      'possible', count(*) filter (where b = 'possible'), 'at_risk', count(*) filter (where b = 'at_risk'),
      'value', coalesce(sum(value), 0),
      'weighted', coalesce(round(sum(coalesce(value, 0) * score / 100.0), 2), 0)),
    'deals', coalesce(jsonb_agg(jsonb_build_object('id', deal_id, 'title', title, 'company_id', company_id, 'company', company,
      'stage', stage, 'value', value, 'expected_close', expected_close, 'score', score, 'band', b, 'why', why) order by rn)
      filter (where rn <= p_limit), '[]'::jsonb))
  into v_out from r;
  return v_out;
end $$;

revoke all on function crm.g8231_compute(uuid) from public, anon, authenticated;
revoke all on function crm.g8231_deal_scores(uuid, int) from public, anon;
grant execute on function crm.g8231_deal_scores(uuid, int) to authenticated;
