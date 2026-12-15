-- 7070 Contract renewal radar: customer and supplier contracts ending in the next 60 days with no renewal decision.
--
-- Reused, not duplicated:
--   revenue.contracts          the contract register (kind, customer_id / vendor_id, end_date, notice_days, auto_renew, value)
--   revenue.contract_events    the contract history. A decision is written there as kind 'renewal_decided', the same kind
--                              planning.contract_renewals (the renewal agent) already reads, so a decision made here also
--                              quietens the agent, and an agent decision or an automatic 'renewed' / 'terminated' event
--                              counts as a decision here.
--   analytics.ceo_role         owners, admins and accountants, like the CEO view.
-- Not duplicated:
--   revenue.daily_contracts    already reminds the contract OWNER on each key date inside the contract's own alert_days. This
--                              answers a different question for the company owner: which renewals has nobody decided yet.
--   5840 contract radar        (build/contract-radar, not on this base) is the money view: annual value, price rises,
--                              missed notice dates. It has no decision record; this build adds one.
--   6330 lease clock           leases live in their own register; nothing here reads them.
--   6100 warranty, 6370 cert   different registers (warranties, staff certificates).
--
-- Rules, no AI:
--   in scope   status 'active', kind customer or vendor (or a customer_id / vendor_id), end_date from today to today + 60
--   decide by  end_date - notice_days when notice_days > 0, else end_date
--   decided    any revenue.contract_events row of kind renewal_decided, renewed or terminated made in the 180 days before
--              the current end_date (so last year's decision does not count for this year's renewal)
--   state      notice_passed  the decide-by date has passed (auto-renewing contracts are now locked in)
--              urgent         decide-by within 14 days
--              soon           everything else in the window

create or replace function analytics.cr7070_scan(p_tenant uuid, p_today date)
returns table (contract_id uuid, number int, title text, side text, counterparty text, value numeric, currency text,
  end_date date, decide_by date, days_left int, auto_renew boolean, renewal_months int, state text)
language sql stable security definer set search_path to '' as $$
  select c.id, c.number, c.title,
    case when c.kind = 'vendor' or (c.kind <> 'customer' and c.vendor_id is not null) then 'supplier' else 'customer' end,
    coalesce(nullif(btrim(c.counterparty), ''), 'Unknown party'), coalesce(c.value, 0), c.currency,
    c.end_date, d.by, (d.by - p_today)::int, coalesce(c.auto_renew, false), c.renewal_months,
    case when d.by < p_today then 'notice_passed' when d.by - p_today <= 14 then 'urgent' else 'soon' end
  from revenue.contracts c
  cross join lateral (select case when coalesce(c.notice_days, 0) > 0 then c.end_date - c.notice_days else c.end_date end as by) d
  where c.tenant_id = p_tenant and c.status = 'active'
    and (c.kind in ('customer', 'vendor') or c.customer_id is not null or c.vendor_id is not null)
    and c.end_date between p_today and p_today + 60
    and not exists (select 1 from revenue.contract_events e
      where e.contract_id = c.id and e.kind in ('renewal_decided', 'renewed', 'terminated')
        and e.created_at >= (c.end_date - 180)::timestamptz)
$$;

-- What the card calls
create or replace function analytics.contract_renewal_radar(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  select jsonb_build_object(
    'count', count(*),
    'customers', count(*) filter (where s.side = 'customer'),
    'suppliers', count(*) filter (where s.side = 'supplier'),
    'notice_passed', count(*) filter (where s.state = 'notice_passed'),
    'urgent', count(*) filter (where s.state = 'urgent'),
    'customer_value', coalesce(sum(s.value) filter (where s.side = 'customer'), 0),
    'supplier_value', coalesce(sum(s.value) filter (where s.side = 'supplier'), 0),
    'currency', (select t.currency from analytics.cr7070_scan(p_tenant, current_date) t where t.currency is not null
                  group by t.currency order by count(*) desc limit 1),
    'items', coalesce((select jsonb_agg(to_jsonb(x) order by x.decide_by, x.value desc) from (
        select * from analytics.cr7070_scan(p_tenant, current_date) order by decide_by, value desc limit 25) x), '[]'::jsonb))
  into v
  from analytics.cr7070_scan(p_tenant, current_date) s;
  return v;
end $$;

-- Record the decision: renew, renegotiate or end. Written to the contract history.
create or replace function analytics.contract_renewal_decide(p_tenant uuid, p_contract uuid, p_choice text, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare c revenue.contracts;
begin
  perform analytics.ceo_role(p_tenant);
  if p_choice is null or p_choice not in ('renew', 'renegotiate', 'end') then
    raise exception 'Choose renew, renegotiate or end' using errcode = '22023';
  end if;
  select * into c from revenue.contracts where id = p_contract and tenant_id = p_tenant;
  if not found then raise exception 'Contract not found' using errcode = 'P0002'; end if;
  insert into revenue.contract_events (tenant_id, contract_id, kind, detail, actor)
  values (p_tenant, c.id, 'renewal_decided',
    left('Renewal decision: ' || case p_choice when 'renew' then 'renew' when 'renegotiate' then 'renegotiate' else 'let it end' end
      || coalesce('. ' || nullif(btrim(p_note), ''), ''), 1000),
    (select auth.uid()));
  return jsonb_build_object('ok', true, 'contract_id', c.id, 'choice', p_choice);
end $$;

-- Daily at 13:51 UTC: tell each owner once per contract and end date when a renewal is undecided and the decide-by date is
-- 14 days away or has passed. Five contracts per company per day at most, the nearest first.
create or replace function analytics.cr7070_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; x record; n int := 0;
begin
  for t in
    select distinct c.tenant_id from revenue.contracts c
     where c.status = 'active' and c.end_date between current_date and current_date + 60
  loop
    begin
      for x in
        select * from analytics.cr7070_scan(t.tenant_id, current_date) s
         where s.state in ('notice_passed', 'urgent')
           and not exists (select 1 from crm.notifications nn where nn.tenant_id = t.tenant_id
                 and nn.dedupe_key = 'renewal-radar:' || s.contract_id || ':' || s.end_date)
         order by s.decide_by, s.value desc limit 5
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
          case when x.state = 'notice_passed' then 'Renewal undecided, notice date passed: ' else 'Renewal to decide: ' end || x.title,
          initcap(x.side) || ' contract with ' || x.counterparty || ' ends ' || to_char(x.end_date, 'FMDD Mon YYYY')
            || case when x.state = 'notice_passed' then '. The notice date was ' || to_char(x.decide_by, 'FMDD Mon YYYY')
                    else '. Decide by ' || to_char(x.decide_by, 'FMDD Mon YYYY') || ' (' || x.days_left || ' days)' end
            || case when x.auto_renew then '. It renews by itself.' else '. It will lapse.' end,
          '/dashboard/docs/contracts/renewals#renewal-radar',
          'renewal-radar:' || x.contract_id || ':' || x.end_date, 'insights'
        from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.cr7070_scan(uuid, date), analytics.cr7070_tick() from public, anon, authenticated;
revoke all on function analytics.contract_renewal_radar(uuid), analytics.contract_renewal_decide(uuid, uuid, text, text) from public, anon;
grant execute on function analytics.contract_renewal_radar(uuid), analytics.contract_renewal_decide(uuid, uuid, text, text) to authenticated;

select cron.schedule('contract-renewal-radar-daily', '51 13 * * *', 'select analytics.cr7070_tick()')
 where not exists (select 1 from cron.job where jobname = 'contract-renewal-radar-daily');
