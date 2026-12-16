-- 8271 Contract insights: analytics, risk score, signature tracker and obligations due.
--
-- One read-only report over the contracts already kept in revenue.contracts (070).
--
-- Risk score (0-100, capped), each point with its reason so "Why?" is always answered:
--   +20 renews on its own and the notice deadline (end date minus notice days) is within 30 days
--   +15 ends within 30 days and does not renew on its own
--   +15 per overdue obligation we owe, at most +30
--   +10 active with no end date
--   +10 active but no signed date recorded
--   +10 no owner
--   +10 no contract text saved
--   +10 value is more than twice the company's average contract value
--   +10 out for signature for more than 14 days
--   +15 per failed or overdue compliance check (8270), at most +30
--   band: high 50+, medium 25-49, low under 25
-- Only contracts that are draft, in review, approved, out for signature or active are scored.
-- Analytics: counts and value by status and kind, value ending in the next 90 days, and the average days from
-- created to signed over the last 12 months. Rules only, no AI. Nothing is written.
-- Needs 8270. Undo: supabase/rollback/8271_contract_insights_down.sql

create or replace function revenue.ci8271_risk(p_tenant uuid)
returns table (contract_id uuid, score int, band text, reasons jsonb)
language plpgsql stable security definer set search_path to '' as $$
declare
  v_avg numeric;
begin
  select avg(value) into v_avg from revenue.contracts where tenant_id = p_tenant and value > 0;
  return query
  with base as (
    select c.*,
      case when c.end_date is not null then c.end_date - c.notice_days end as notice_on,
      (select count(*) from revenue.contract_obligations o where o.contract_id = c.id and o.status = 'open' and o.party = 'us' and o.due_date < current_date)::int as late_obl,
      (select count(*) from revenue.contract_requirements q where q.contract_id = c.id
        and (q.status = 'failed' or (q.status = 'open' and q.due_date < current_date)))::int as bad_checks,
      (select r.sent_at from docs.sign_requests r where r.id = c.sign_request_id) as sent_at
    from revenue.contracts c
    where c.tenant_id = p_tenant and c.status in ('draft', 'in_review', 'approved', 'out_for_signature', 'active')
  ), parts as (
    select b.id, x.pts, x.why from base b cross join lateral (values
      (case when b.status = 'active' and b.auto_renew and b.notice_on between current_date and current_date + 30 then 20 end,
        'Renews on its own; the last day to give notice is ' || to_char(b.notice_on, 'DD Mon YYYY')),
      (case when b.status = 'active' and not b.auto_renew and b.end_date between current_date and current_date + 30 then 15 end,
        'Ends on ' || to_char(b.end_date, 'DD Mon YYYY') || ' and will not renew on its own'),
      (case when b.late_obl > 0 then least(b.late_obl * 15, 30) end, b.late_obl || ' thing(s) we owe under it are overdue'),
      (case when b.status = 'active' and b.end_date is null then 10 end, 'Active with no end date'),
      (case when b.status = 'active' and b.signed_at is null then 10 end, 'Active but no signed date is recorded'),
      (case when b.owner_id is null then 10 end, 'Nobody owns it'),
      (case when btrim(b.body) = '' then 10 end, 'No contract text is saved'),
      (case when v_avg > 0 and b.value > v_avg * 2 then 10 end, 'Worth more than twice your average contract'),
      (case when b.status = 'out_for_signature' and b.sent_at < now() - interval '14 days' then 10 end,
        'Waiting for signatures for ' || (current_date - b.sent_at::date) || ' days'),
      (case when b.bad_checks > 0 then least(b.bad_checks * 15, 30) end, b.bad_checks || ' compliance check(s) failed or overdue')
    ) as x(pts, why)
    where x.pts is not null
  )
  select b.id,
    least(coalesce(sum(p.pts), 0), 100)::int,
    case when coalesce(sum(p.pts), 0) >= 50 then 'high' when coalesce(sum(p.pts), 0) >= 25 then 'medium' else 'low' end,
    coalesce(jsonb_agg(jsonb_build_object('points', p.pts, 'why', p.why) order by p.pts desc) filter (where p.id is not null), '[]'::jsonb)
  from base b left join parts p on p.id = b.id
  group by b.id;
end;
$$;

create or replace function revenue.ci8271_insights(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform revenue.require_reader(p_tenant);
  return json_build_object(
    'base_currency', (select coalesce(max(c.currency), 'USD') from revenue.contracts c where c.tenant_id = p_tenant),
    'by_status', coalesce((select json_agg(json_build_object('status', status, 'count', n, 'value', v) order by n desc)
      from (select status, count(*) n, coalesce(sum(value), 0) v from revenue.contracts where tenant_id = p_tenant group by status) s), '[]'::json),
    'by_kind', coalesce((select json_agg(json_build_object('kind', kind, 'count', n, 'value', v) order by v desc)
      from (select kind, count(*) n, coalesce(sum(value), 0) v from revenue.contracts where tenant_id = p_tenant and status = 'active' group by kind) s), '[]'::json),
    'totals', (select json_build_object(
        'active', count(*) filter (where status = 'active'),
        'active_value', coalesce(sum(value) filter (where status = 'active'), 0),
        'ending_90', count(*) filter (where status = 'active' and end_date between current_date and current_date + 90),
        'ending_90_value', coalesce(sum(value) filter (where status = 'active' and end_date between current_date and current_date + 90), 0),
        'auto_renew', count(*) filter (where status = 'active' and auto_renew),
        'avg_days_to_sign', round(avg(signed_at::date - created_at::date) filter (where signed_at > now() - interval '12 months'), 1))
      from revenue.contracts where tenant_id = p_tenant),
    'risk', coalesce((select json_agg(json_build_object('id', c.id, 'number', c.number, 'title', c.title, 'counterparty', c.counterparty,
        'status', c.status, 'value', c.value, 'currency', c.currency, 'score', k.score, 'band', k.band, 'reasons', k.reasons) order by k.score desc, c.number)
      from revenue.ci8271_risk(p_tenant) k join revenue.contracts c on c.id = k.contract_id), '[]'::json),
    'signatures', coalesce((select json_agg(json_build_object('id', c.id, 'number', c.number, 'title', c.title, 'counterparty', c.counterparty,
        'request_status', r.status, 'sent_at', r.sent_at, 'days_waiting', case when r.sent_at is not null then current_date - r.sent_at::date end,
        'signed', (select count(*) from docs.sign_signers s where s.request_id = r.id and s.status = 'signed'),
        'signers', (select count(*) from docs.sign_signers s where s.request_id = r.id),
        'waiting_on', (select string_agg(s.name, ', ' order by s.position) from docs.sign_signers s where s.request_id = r.id and s.status <> 'signed'))
        order by r.sent_at nulls last)
      from revenue.contracts c left join docs.sign_requests r on r.id = c.sign_request_id
      where c.tenant_id = p_tenant and c.status = 'out_for_signature'), '[]'::json),
    'obligations', coalesce((select json_agg(json_build_object('id', o.id, 'contract_id', c.id, 'number', c.number, 'counterparty', c.counterparty,
        'title', o.title, 'party', o.party, 'due_date', o.due_date, 'overdue', o.due_date < current_date,
        'owner', (select coalesce(u.raw_user_meta_data->>'full_name', u.email) from auth.users u where u.id = o.owner_id)) order by o.due_date)
      from revenue.contract_obligations o join revenue.contracts c on c.id = o.contract_id
      where o.tenant_id = p_tenant and o.status = 'open' and o.due_date <= current_date + 30), '[]'::json));
end;
$$;

revoke all on function revenue.ci8271_risk(uuid) from public, anon, authenticated;
revoke all on function revenue.ci8271_insights(uuid) from public, anon;
grant execute on function revenue.ci8271_insights(uuid) to authenticated;
