-- 7360 Bounced contacts.
--
-- A customer who owes money and whose emails or texts bounce will never see the reminder, the statement or the
-- auto-chase step (5300). Nothing told anyone. This lists customers with an open balance whose addresses fail, so
-- someone phones them or gets a new address.
--
-- Rules only, no AI, read only. Nothing new is stored and no customer record is changed. Reused, nothing invented:
--   * open balances: accounting.coll_open_items (1101), the same list the chase list and auto-chase (5300) use
--   * bounced email addresses: marketing.consents channel email, status 'bounced' (the list 1668/1677 already
--     refuse to email)
--   * failed messages: core.msg_outbox (1570-1572), status 'failed' (the provider refused it after the retries), and
--     'skipped' because the address was not a valid email or mobile number. Simulated sends never count.
--   * addresses: accounting.customers email/phone plus CRM contacts linked to the customer (crm.contacts.customer_id or
--     through crm.companies.customer_id), matched the same way as relationship gaps (6120): email lower-cased,
--     phone by digits (last 9 digits, so +971 50... and 050... match).
-- An address only counts as broken when its LAST outcome in the window (90 days) was a failure: a failure followed by
-- a later sent or delivered message to the same address is fixed and is not shown. An address that unsubscribed is
-- not "bounced" and is not shown. A customer is still shown when another address works, but marked reachable.
-- Owners, admins and accountants (analytics.ceo_role), like the CEO view. Function prefix bc7360_.

create or replace function analytics.bc7360_rules()
returns jsonb language sql immutable set search_path to '' as $$
  select '{"window_days":90,"phone_digits":9,"min_balance":1}'::jsonb
$$;

-- One row per customer address with a problem (no login check: called by the checked wrapper and the daily job)
create or replace function analytics.bc7360_scan(p_tenant uuid)
returns table (customer_id uuid, name text, channel text, address text, problem text, last_error text,
               failed_at timestamptz, fail_count int, balance numeric, overdue numeric, oldest_days int, reachable boolean)
language sql stable security definer set search_path to '' as $$
  with r as (select analytics.bc7360_rules() j),
  bal as (
    select o.customer_id, sum(o.base_balance) balance,
           sum(case when o.days > 0 then o.base_balance else 0 end) overdue, max(o.days) oldest_days
    from accounting.coll_open_items(p_tenant) o
    group by o.customer_id
    having sum(o.base_balance) >= (select (j->>'min_balance')::numeric from r)
  ),
  raw_addr as (
    select c.id customer_id, 'e' k, c.email v from accounting.customers c join bal b on b.customer_id = c.id where c.tenant_id = p_tenant
    union all select c.id, 'p', c.phone from accounting.customers c join bal b on b.customer_id = c.id where c.tenant_id = p_tenant
    union all
    select coalesce(ct.customer_id, co.customer_id), 'e', ct.email from crm.contacts ct
      left join crm.companies co on co.id = ct.company_id and co.tenant_id = p_tenant
      where ct.tenant_id = p_tenant and coalesce(ct.customer_id, co.customer_id) in (select customer_id from bal)
    union all
    select coalesce(ct.customer_id, co.customer_id), 'p', ct.phone from crm.contacts ct
      left join crm.companies co on co.id = ct.company_id and co.tenant_id = p_tenant
      where ct.tenant_id = p_tenant and coalesce(ct.customer_id, co.customer_id) in (select customer_id from bal)
  ),
  addr as (
    select distinct a.customer_id, a.k, btrim(a.v) shown,
           case when a.k = 'e' then lower(btrim(a.v)) else right(regexp_replace(a.v, '\D', '', 'g'), (r.j->>'phone_digits')::int) end key
    from raw_addr a cross join r
    where nullif(btrim(a.v), '') is not null
      and (a.k = 'e' or length(regexp_replace(a.v, '\D', '', 'g')) >= (r.j->>'phone_digits')::int)
  ),
  -- hub messages in the window, keyed like the addresses
  msg as (
    select case when o.channel = 'email' then 'e' else 'p' end k, o.channel,
           case when o.channel = 'email' then lower(btrim(o.to_address))
                else right(regexp_replace(o.to_address, '\D', '', 'g'), (r.j->>'phone_digits')::int) end key,
           o.status, o.error, coalesce(o.sent_at, o.created_at) at
    from core.msg_outbox o cross join r
    where o.tenant_id = p_tenant and o.channel in ('email', 'sms', 'whatsapp') and not o.simulated
      and o.created_at > now() - make_interval(days => (r.j->>'window_days')::int)
      and (o.status in ('failed', 'sent', 'delivered')
           or (o.status = 'skipped' and o.error in ('No valid email address', 'No valid mobile number')))
  ),
  per_addr as (
    select a.customer_id, a.k, a.shown, a.key, m.channel,
           max(m.at) filter (where m.status in ('failed', 'skipped')) last_fail,
           max(m.at) filter (where m.status in ('sent', 'delivered')) last_ok,
           count(*) filter (where m.status in ('failed', 'skipped'))::int fails,
           (array_agg(m.error order by m.at desc) filter (where m.status in ('failed', 'skipped')))[1] err,
           bool_or(m.status = 'skipped') invalid
    from addr a join msg m on m.k = a.k and m.key = a.key
    group by a.customer_id, a.k, a.shown, a.key, m.channel
  ),
  consent as (
    select a.customer_id, a.shown, mc.updated_at
    from addr a join marketing.consents mc
      on mc.tenant_id = p_tenant and mc.channel = 'email' and mc.status = 'bounced' and lower(btrim(mc.address)) = a.key
    where a.k = 'e'
  ),
  bad as (
    select p.customer_id, p.channel, p.shown address,
           case when p.invalid and p.channel = 'email' then 'not a valid email address'
                when p.invalid then 'not a valid mobile number'
                when p.channel = 'email' then 'email failed'
                else p.channel || ' failed' end problem,
           p.err, p.last_fail, p.fails
    from per_addr p where p.last_fail is not null and (p.last_ok is null or p.last_fail > p.last_ok)
    union all
    -- marked bounced and nothing delivered to it since
    select c.customer_id, 'email', c.shown, 'email bounced', 'Marked bounced on the mailing list', c.updated_at, 1
    from consent c
    where not exists (select 1 from per_addr p where p.customer_id = c.customer_id and p.k = 'e' and lower(p.shown) = lower(c.shown)
                        and p.last_ok is not null and p.last_ok > c.updated_at)
  ),
  one as (  -- one row per customer address, the most recent problem
    select distinct on (b.customer_id, lower(b.address), b.channel) b.*
    from bad b order by b.customer_id, lower(b.address), b.channel, b.last_fail desc
  ),
  ok as (select distinct customer_id from per_addr where last_ok is not null and (last_fail is null or last_ok > last_fail))
  select o.customer_id, c.name, o.channel, o.address, o.problem, o.err, o.last_fail, o.fails,
         round(b.balance, 2), round(b.overdue, 2), b.oldest_days,
         exists (select 1 from ok where ok.customer_id = o.customer_id)
  from one o join bal b on b.customer_id = o.customer_id
  join accounting.customers c on c.id = o.customer_id and c.tenant_id = p_tenant
$$;

-- One company's answer, grouped by customer (no login check)
create or replace function analytics.bc7360_build(p_tenant uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  with s as (select * from analytics.bc7360_scan(p_tenant)),
  cust as (
    select customer_id, max(name) name, max(balance) balance, max(overdue) overdue, max(oldest_days) oldest_days,
           bool_or(reachable) reachable, max(failed_at) last_failed,
           jsonb_agg(jsonb_build_object('channel', channel, 'address', address, 'problem', problem, 'error', last_error,
                                        'failed_at', failed_at, 'fail_count', fail_count) order by failed_at desc) addresses
    from s group by customer_id
  )
  select jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'),
    'count', (select count(*) from cust),
    'unreachable', (select count(*) from cust where not reachable),
    'balance', coalesce((select sum(balance) from cust), 0),
    'overdue', coalesce((select sum(overdue) from cust), 0),
    'window_days', (analytics.bc7360_rules()->>'window_days')::int,
    'customers', coalesce((select jsonb_agg(jsonb_build_object(
        'customer_id', customer_id, 'name', name, 'balance', balance, 'overdue', overdue, 'oldest_days', oldest_days,
        'reachable', reachable, 'last_failed', last_failed, 'addresses', addresses,
        'action', case when reachable then 'Another address works: update or remove the failing one'
                       else 'No working address: phone them or ask for a new email or number' end)
        order by reachable, overdue desc, balance desc) from cust), '[]'::jsonb))
$$;

-- What the card calls
create or replace function analytics.bounced_contacts(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.bc7360_build(p_tenant);
end $$;

-- Daily 15:18 UTC: tell owners once a week when customers who owe money cannot be reached
create or replace function analytics.bc7360_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := 'bounces:' || to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct o.tenant_id from core.msg_outbox o
     where o.status in ('failed', 'skipped') and o.created_at > now() - interval '90 days'
    union
    select distinct mc.tenant_id from marketing.consents mc where mc.channel = 'email' and mc.status = 'bounced'
  loop
    begin
      g := analytics.bc7360_build(t.tenant_id);
      if (g->>'count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               (g->>'count') || ' customer' || case when (g->>'count')::int = 1 then '' else 's' end || ' who owe money cannot be reached',
               format('%s owed in total. %s have no working email or number. Phone them or get a new address.',
                      to_char((g->>'balance')::numeric, 'FM999,999,999,990'), g->>'unreachable'),
               '/dashboard/accounting/collections#bounced-contacts', v_key, 'insights'
          from public.tenant_members m
         where m.tenant_id = t.tenant_id and m.role = 'owner'
           and not exists (select 1 from crm.notifications x where x.tenant_id = t.tenant_id and x.user_id = m.user_id and x.dedupe_key = v_key);
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.bc7360_rules(), analytics.bc7360_scan(uuid), analytics.bc7360_build(uuid),
  analytics.bc7360_notify_all() from public, anon, authenticated;
revoke all on function analytics.bounced_contacts(uuid) from public, anon;
grant execute on function analytics.bounced_contacts(uuid) to authenticated;

select cron.schedule('bounced-contacts-daily', '18 15 * * *', 'select analytics.bc7360_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'bounced-contacts-daily');
