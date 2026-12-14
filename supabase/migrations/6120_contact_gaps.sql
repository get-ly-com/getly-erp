-- 6120 Relationship gaps.
--
-- Your biggest customers should never go months without hearing from a person. The churn radar (5600) watches ORDERS;
-- this watches CONTACT: it takes the top customers by 12-month revenue (top 20% by default, or a named count) and lists
-- the ones nobody has called, emailed, met or written a note about in N days (30 for the very top, 60 for the rest of
-- the pool, or a named N). For each it shows who owns the relationship, what they are worth and a plain next step, and
-- one tap puts a follow-up task on the owner's activity list.
--
-- What counts as contact (all from existing tables, nothing is invented):
--   * crm.activities of kind call, email, meeting or note, linked to the customer through its CRM contact, company or
--     deal (crm.contacts.customer_id, crm.companies.customer_id). Planned ones in the future do not count yet.
--   * messages a person sent from the messaging hub (core.msg_outbox, event custom.manual, sent or delivered, not a
--     simulation), matched to the customer by e-mail address or phone number. Automatic ones (invoice issued, order
--     shipped, reminders) are NOT contact: the system sent them, not someone who cares.
--   * a follow-up task made from this screen, once it is ticked done.
-- A customer with an open task or a future call/email/meeting is shown as "planned" and is not nagged about.
-- Owner of the relationship: the CRM company owner, else the CRM contact owner, else whoever logged the most activity
-- on them in the last year (only people who are still members of the company).
-- Rules only, no AI. Reuses accounting.invoices, crm.*, core.msg_outbox; adds one small marks table.

create table if not exists analytics.contact_gap_marks (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  customer_id uuid not null,
  state text not null check (state in ('tasked', 'snoozed')),
  until date,
  activity_id uuid,
  marked_by uuid not null, marked_at timestamptz not null default now(),
  primary key (tenant_id, customer_id),
  check ((state = 'snoozed') = (until is not null))
);
alter table analytics.contact_gap_marks enable row level security;
revoke all on analytics.contact_gap_marks from public, anon, authenticated;

-- Rule thresholds in one place
create or replace function analytics.contact_gap_rules()
returns jsonb language sql immutable set search_path to '' as $$
  select '{"top_pct":20,"max_pool":200,"top_share":0.25,"top_days":30,"key_days":60,"window_days":365,"manual_events":["custom.manual"]}'::jsonb
$$;

-- The scan itself (no login check: called by the checked wrappers and by the daily job).
-- p_top_n names a count of customers, p_top_pct a share, p_days one N for every tier; leave them null for the rules.
create or replace function analytics.contact_gap_scan(p_tenant uuid, p_top_pct numeric default null, p_top_n int default null, p_days int default null)
returns table (customer_id uuid, name text, email text, phone text, rank int, tier text, yearly_value numeric, last_order date,
               last_touch date, last_touch_kind text, days_since int, limit_days int, owner_id uuid, owner_name text,
               owner_source text, planned boolean, planned_on date, action text)
language sql stable security definer set search_path to '' as $$
  with r as (select analytics.contact_gap_rules() j),
  rev as (
    select i.customer_id, sum(coalesce(nullif(i.base_amount, 0), i.amount * i.exchange_rate)) yearly, max(i.invoice_date) last_order
    from accounting.invoices i cross join r
    where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
      and i.invoice_date <= current_date and i.invoice_date > current_date - (r.j->>'window_days')::int
    group by i.customer_id
    having sum(coalesce(nullif(i.base_amount, 0), i.amount * i.exchange_rate)) > 0
  ),
  ranked as (
    select rev.customer_id, rev.yearly, rev.last_order,
           row_number() over (order by rev.yearly desc, rev.customer_id)::int rk, count(*) over ()::int n
    from rev join accounting.customers c on c.id = rev.customer_id and c.tenant_id = p_tenant and c.is_active
  ),
  lim as (
    select case when p_top_n is not null then least(greatest(p_top_n, 1), (r.j->>'max_pool')::int)
                else least((r.j->>'max_pool')::int, greatest(1, ceil(coalesce(max(k.n), 0) * coalesce(p_top_pct, (r.j->>'top_pct')::numeric) / 100.0)::int)) end size
    from r left join ranked k on true group by r.j, p_top_n
  ),
  pool as (
    select k.*, case when k.rk <= greatest(1, ceil(l.size * (r.j->>'top_share')::numeric)::int) then 'top' else 'key' end tier
    from ranked k cross join lim l cross join r where k.rk <= l.size
  ),
  -- CRM records that belong to these customers
  cmap as (
    select ct.id contact_id, coalesce(ct.customer_id, co.customer_id) customer_id, ct.owner_id c_owner, ct.created_at, ct.company_id, ct.email, ct.phone
    from crm.contacts ct left join crm.companies co on co.id = ct.company_id and co.tenant_id = p_tenant
    where ct.tenant_id = p_tenant and coalesce(ct.customer_id, co.customer_id) in (select customer_id from pool)
  ),
  comap as (
    select co.id company_id, co.customer_id, co.owner_id c_owner, co.created_at, co.phone
    from crm.companies co where co.tenant_id = p_tenant and co.customer_id in (select customer_id from pool)
  ),
  act as (
    select a.id, a.kind, a.created_at, a.done_at, a.due_on, coalesce(a.owner_id, a.created_by) who,
           coalesce(cm.customer_id, com.customer_id, dcm.customer_id, dcom.customer_id) customer_id
    from crm.activities a
    left join cmap cm on cm.contact_id = a.contact_id
    left join comap com on com.company_id = a.company_id
    left join crm.deals d on d.id = a.deal_id and d.tenant_id = p_tenant
    left join cmap dcm on dcm.contact_id = d.contact_id
    left join comap dcom on dcom.company_id = d.company_id
    where a.tenant_id = p_tenant
  ),
  mk as (select m.* from analytics.contact_gap_marks m where m.tenant_id = p_tenant),
  -- every address a message to the customer could have used
  addr as (
    select c.id customer_id, 'e' k, lower(btrim(c.email)) v from accounting.customers c
      where c.tenant_id = p_tenant and c.id in (select customer_id from pool) and nullif(btrim(c.email), '') is not null
    union select customer_id, 'e', lower(btrim(email)) from cmap where nullif(btrim(email), '') is not null
    union select c.id, 'p', regexp_replace(c.phone, '\D', '', 'g') from accounting.customers c
      where c.tenant_id = p_tenant and c.id in (select customer_id from pool) and length(regexp_replace(coalesce(c.phone, ''), '\D', '', 'g')) >= 7
    union select customer_id, 'p', regexp_replace(phone, '\D', '', 'g') from cmap where length(regexp_replace(coalesce(phone, ''), '\D', '', 'g')) >= 7
    union select customer_id, 'p', regexp_replace(phone, '\D', '', 'g') from comap where length(regexp_replace(coalesce(phone, ''), '\D', '', 'g')) >= 7
  ),
  touches as (
    select a.customer_id, coalesce(a.done_at, a.created_at)::date od, a.kind
    from act a where a.customer_id is not null and a.kind in ('call', 'email', 'meeting', 'note')
      and not (a.done_at is null and a.due_on > current_date)
      and coalesce(a.done_at, a.created_at)::date <= current_date
    union all
    select ad.customer_id, coalesce(o.sent_at, o.created_at)::date, 'message'
    from core.msg_outbox o cross join r
    join addr ad on (ad.k = 'e' and lower(btrim(o.to_address)) = ad.v) or (ad.k = 'p' and regexp_replace(o.to_address, '\D', '', 'g') = ad.v)
    where o.tenant_id = p_tenant and o.status in ('sent', 'delivered') and not coalesce(o.simulated, false)
      and o.channel <> 'in_app' and (r.j->'manual_events') ? o.event_key
    union all
    select m.customer_id, a.done_at::date, 'follow-up task'
    from mk m join crm.activities a on a.id = m.activity_id and a.tenant_id = p_tenant
    where m.state = 'tasked' and a.done_at is not null
  ),
  lt as (select distinct on (customer_id) customer_id, od, kind from touches order by customer_id, od desc),
  plan as (
    select customer_id, bool_or(true) planned, min(due_on) planned_on from (
      select a.customer_id, a.due_on from act a
        where a.customer_id is not null and a.done_at is null and (a.kind = 'task' or a.due_on > current_date)
      union all
      select m.customer_id, a.due_on from mk m join crm.activities a on a.id = m.activity_id and a.tenant_id = p_tenant
        where m.state = 'tasked' and a.done_at is null
    ) z group by customer_id
  ),
  -- who owns the relationship: company owner, then contact owner, then the most active person (members only)
  own as (
    select distinct on (customer_id) customer_id, who, src from (
      select co.customer_id, co.c_owner who, 'assigned' src, 1 pr, 0 cnt, co.created_at ts from comap co where co.c_owner is not null
      union all
      select cm.customer_id, cm.c_owner, 'assigned', 2, 0, cm.created_at from cmap cm where cm.c_owner is not null
      union all
      select a.customer_id, a.who, 'most active', 3, count(*)::int, min(a.created_at)
      from act a where a.customer_id is not null and a.who is not null and a.kind <> 'task' and a.created_at > now() - interval '365 days'
      group by a.customer_id, a.who
    ) o
    where exists (select 1 from public.tenant_members tm where tm.tenant_id = p_tenant and tm.user_id = o.who)
    order by customer_id, pr, cnt desc, ts
  ),
  x as (
    select p.customer_id, c.name, c.email, c.phone, p.rk rank, p.tier, round(p.yearly, 2) yearly_value, p.last_order,
           lt.od last_touch, lt.kind last_touch_kind,
           case when lt.od is null then null else current_date - lt.od end days_since,
           coalesce(p_days, case p.tier when 'top' then (r.j->>'top_days')::int else (r.j->>'key_days')::int end) limit_days,
           own.who owner_id,
           (select coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), split_part(u.email, '@', 1)) from auth.users u where u.id = own.who) owner_name,
           own.src owner_source, coalesce(pl.planned, false) planned, pl.planned_on, mk2.state mstate, mk2.until
    from pool p
    join accounting.customers c on c.id = p.customer_id
    cross join r
    left join lt on lt.customer_id = p.customer_id
    left join plan pl on pl.customer_id = p.customer_id
    left join own on own.customer_id = p.customer_id
    left join mk mk2 on mk2.customer_id = p.customer_id
  )
  select x.customer_id, x.name, x.email, x.phone, x.rank, x.tier, x.yearly_value, x.last_order, x.last_touch, x.last_touch_kind,
         x.days_since, x.limit_days, x.owner_id, x.owner_name, x.owner_source, x.planned, x.planned_on,
         case
           when x.planned then 'A follow-up is already planned. Make sure it happens, then log what was said.'
           when x.owner_id is null then 'Nobody owns this relationship. Give the customer an owner in the CRM first, then make the call.'
           when x.last_touch is null then 'Nobody has logged a call, email, meeting or note on them. Reach out personally and ask how things are going.'
           when x.tier = 'top' then 'Call them this week. They are one of your biggest customers (about ' || round(x.yearly_value) || ' a year) and it has been '
                 || x.days_since || ' days.'
           else 'Send a personal email or message, and ask what they have coming up. It has been ' || x.days_since || ' days.'
         end
  from x
  where (x.days_since is null or x.days_since >= x.limit_days)
    and not coalesce(x.mstate = 'snoozed' and x.until > current_date, false)
$$;

-- What the screen shows: biggest first, with totals and the company currency
create or replace function analytics.contact_gaps(p_tenant uuid, p_limit int default 30, p_days int default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if p_days is not null and p_days not between 7 and 730 then raise exception 'Choose 7 to 730 days' using errcode = '22023'; end if;
  return (
    with s as (select * from analytics.contact_gap_scan(p_tenant, null, null, p_days)),
    top as (select * from s order by yearly_value desc, rank limit least(greatest(coalesce(p_limit, 30), 1), 200))
    select jsonb_build_object(
      'base', accounting.base_currency(p_tenant),
      'total', (select count(*) from s),
      'exposed', coalesce((select sum(yearly_value) from s), 0),
      'never', (select count(*) from s where last_touch is null),
      'unowned', (select count(*) from s where owner_id is null),
      'by_tier', (select jsonb_build_object('top', count(*) filter (where tier = 'top'), 'key', count(*) filter (where tier = 'key')) from s),
      'days', coalesce(p_days, 0),
      'customers', coalesce((select jsonb_agg(to_jsonb(top) order by top.yearly_value desc, top.rank) from top), '[]'::jsonb)));
end $$;

-- Hide one for N days
create or replace function analytics.contact_gap_snooze(p_tenant uuid, p_customer uuid, p_days int default 30, p_view_days int default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if not exists (select 1 from accounting.customers c where c.id = p_customer and c.tenant_id = p_tenant) then
    raise exception 'Not found' using errcode = 'P0002';
  end if;
  if p_days is null or p_days not between 1 and 365 then raise exception 'Snooze for 1 to 365 days' using errcode = '22023'; end if;
  insert into analytics.contact_gap_marks (tenant_id, customer_id, state, until, activity_id, marked_by)
  values (p_tenant, p_customer, 'snoozed', current_date + p_days, null, (select auth.uid()))
  on conflict (tenant_id, customer_id) do update set state = 'snoozed', until = excluded.until, activity_id = null,
    marked_by = excluded.marked_by, marked_at = now();
  return analytics.contact_gaps(p_tenant, 100, p_view_days);
end $$;

-- One tap: put the follow-up on the relationship owner's activity list (the caller's own if nobody owns it)
create or replace function analytics.contact_gap_task(p_tenant uuid, p_customer uuid, p_view_days int default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare c record; v_act uuid; v_contact uuid; v_company uuid; v_me uuid := (select auth.uid());
begin
  perform analytics.ceo_role(p_tenant);
  if p_view_days is not null and p_view_days not between 7 and 730 then raise exception 'Choose 7 to 730 days' using errcode = '22023'; end if;
  select * into c from analytics.contact_gap_scan(p_tenant, null, null, p_view_days) s where s.customer_id = p_customer;
  if not found then raise exception 'That customer is not on the list' using errcode = 'P0002'; end if;
  if c.planned then return analytics.contact_gaps(p_tenant, 100, p_view_days); end if;  -- already has one: never double up

  select co.id into v_company from crm.companies co where co.tenant_id = p_tenant and co.customer_id = p_customer order by co.created_at limit 1;
  select ct.id, coalesce(v_company, ct.company_id) into v_contact, v_company
  from crm.contacts ct where ct.tenant_id = p_tenant and (ct.customer_id = p_customer or (v_company is not null and ct.company_id = v_company))
  order by (ct.customer_id = p_customer) desc, ct.created_at limit 1;

  insert into crm.activities (tenant_id, kind, subject, body, due_on, owner_id, created_by, contact_id, company_id)
  values (p_tenant, 'task', left((case when c.tier = 'top' then 'Call ' else 'Check in with ' end) || c.name, 200),
          c.action || E'\n'
            || case when c.last_touch is null then 'No contact is logged for them.'
                    else 'Last contact: ' || c.last_touch_kind || ' on ' || to_char(c.last_touch, 'FMDD Mon YYYY') || ' (' || c.days_since || ' days ago).' end
            || E'\nFrom relationship gaps.',
          current_date + case when c.tier = 'top' then 2 else 7 end, coalesce(c.owner_id, v_me), v_me, v_contact, v_company)
  returning id into v_act;
  insert into analytics.contact_gap_marks (tenant_id, customer_id, state, until, activity_id, marked_by)
  values (p_tenant, p_customer, 'tasked', null, v_act, v_me)
  on conflict (tenant_id, customer_id) do update set state = 'tasked', until = null, activity_id = excluded.activity_id,
    marked_by = excluded.marked_by, marked_at = now();
  return analytics.contact_gaps(p_tenant, 100, p_view_days);
end $$;

-- Daily: tell the relationship owner (or the company owners when there is none) about the biggest customers nobody has
-- contacted: three a day at most, each one once per quiet spell (a new contact resets it)
create or replace function analytics.contact_gap_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t uuid; r record; n int := 0; v_rows int; v_base text;
begin
  for t in select distinct i.tenant_id from accounting.invoices i where i.invoice_date > current_date - 365 and i.status in ('sent', 'partial', 'paid') loop
    begin
      v_base := coalesce(accounting.base_currency(t), 'USD');
      for r in select s.*, 'contactgap:' || s.customer_id || ':' || coalesce(s.last_touch::text, 'never') dk
               from analytics.contact_gap_scan(t) s
               where not s.planned
                 and not exists (select 1 from crm.notifications nn where nn.tenant_id = t and nn.dedupe_key = 'contactgap:' || s.customer_id || ':' || coalesce(s.last_touch::text, 'never'))
               order by s.yearly_value desc limit 3 loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t, m.user_id, left('Nobody has contacted ' || r.name || case when r.days_since is null then ' yet' else ' in ' || r.days_since || ' days' end, 200),
               left(r.name || ' is worth about ' || round(r.yearly_value) || ' ' || v_base || ' a year' || case when r.owner_name is not null then ' (owner: ' || r.owner_name || ')' else '' end || E'.\n' || r.action, 2000),
               '/dashboard/crm#relationship-gaps', r.dk, 'sales'
        from public.tenant_members m
        where m.tenant_id = t and (m.user_id = r.owner_id or (r.owner_id is null and m.role = 'owner'))
        on conflict do nothing;
        get diagnostics v_rows = row_count;
        n := n + v_rows;
      end loop;
    exception when others then
      raise warning 'contact gaps % failed: %', t, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.contact_gap_rules(), analytics.contact_gap_scan(uuid, numeric, int, int), analytics.contact_gap_tick() from public, anon, authenticated;
revoke all on function analytics.contact_gaps(uuid, int, int), analytics.contact_gap_snooze(uuid, uuid, int, int),
  analytics.contact_gap_task(uuid, uuid, int) from public, anon;
grant execute on function analytics.contact_gaps(uuid, int, int), analytics.contact_gap_snooze(uuid, uuid, int, int),
  analytics.contact_gap_task(uuid, uuid, int) to authenticated;

select cron.schedule('contact-gaps-daily', '4 9 * * *', 'select analytics.contact_gap_tick()')
 where not exists (select 1 from cron.job where jobname = 'contact-gaps-daily');
