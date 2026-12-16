-- 8200 Order desk: every channel in one list, house rules, and a work-first order.
--
-- Three gaps from the competitor register (Order Management), built on what is already here:
--   multi-channel view   open sales orders (revenue.orders, status open) and open shop orders (commerce.orders:
--                        new, paid or packed) in one list. A shop order that came in from a marketplace or food app
--                        (commerce.channel_orders) shows that channel's name; otherwise "Online shop" or "Till".
--   orchestration rules  revenue.order_rules: plain "when ... then ..." rules the owner writes. When an order matches
--                        (channel, order value range, customer, days waiting) the rule can add priority points, hold
--                        the order for a check, or send it to a named warehouse/team. First matching route wins
--                        (lowest position); every matching hold and every point counts.
--   prioritisation       a transparent score out of ~100 for each open order: days waiting (up to 40), order value
--                        against this company's open orders (up to 30), paid already (10), plus rule points. Each
--                        order carries a "Why?" list naming every part of its score.
-- Report only: no order is changed. Rules only, no AI. Order configuration (options/variants) already exists in
-- the shop (commerce variants 140, option groups/modifiers, product extras) and is not rebuilt here.

create table if not exists revenue.order_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (char_length(name) between 1 and 80),
  position int not null default 100,
  active boolean not null default true,
  channel text check (char_length(channel) <= 80),           -- null = any channel
  min_total numeric(14, 2) check (min_total >= 0),
  max_total numeric(14, 2) check (max_total >= 0),
  customer_id uuid references accounting.customers(id) on delete cascade,
  min_days_waiting int check (min_days_waiting >= 0),
  action text not null check (action in ('priority', 'hold', 'route')),
  points int not null default 0 check (points between -50 and 50),
  route_to text check (char_length(route_to) <= 80),
  note text check (char_length(note) <= 300),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  check (action <> 'route' or nullif(btrim(route_to), '') is not null),
  check (min_total is null or max_total is null or min_total <= max_total)
);
create index if not exists idx_order_rules_tenant on revenue.order_rules (tenant_id, position);

alter table revenue.order_rules enable row level security;
drop policy if exists order_rules_read on revenue.order_rules;
create policy order_rules_read on revenue.order_rules for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = order_rules.tenant_id and m.user_id = auth.uid()));
revoke all on revenue.order_rules from public, anon;
grant select on revenue.order_rules to authenticated;

-- Owners and admins write the rules.
create or replace function revenue.od8200_require_manager(p_tenant uuid)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid()
                  and m.role in ('owner', 'admin')) then
    raise exception 'Only an owner or admin can change order rules' using errcode = '42501';
  end if;
end $$;

-- Every open order from every channel. No access check (callers do it).
create or replace function revenue.od8200_open_orders(p_tenant uuid)
returns table (source text, id uuid, ref text, channel text, customer_id uuid, customer text, order_date date,
               days_waiting int, total numeric, currency text, status text, paid boolean)
language sql stable security definer set search_path to '' as $$
  select 'sales', o.id, 'SO-' || lpad(o.number::text, 4, '0'), 'Sales order', o.customer_id, c.name, o.order_date,
         greatest(current_date - o.order_date, 0), o.total, o.currency, o.status, false
    from revenue.orders o join accounting.customers c on c.id = o.customer_id
   where o.tenant_id = p_tenant and o.status = 'open'
  union all
  select 'shop', s.id, '#' || s.number,
         coalesce(ch.name, case s.channel when 'pos' then 'Till' else 'Online shop' end),
         s.customer_id, s.customer_name, s.created_at::date,
         greatest(current_date - s.created_at::date, 0), s.total, s.currency, s.status,
         s.status in ('paid', 'packed') or s.paid_amount >= s.total
    from commerce.orders s
    left join lateral (select sc.name from commerce.channel_orders co join commerce.sales_channels sc on sc.id = co.channel_id
                        where co.order_id = s.id limit 1) ch on true
   where s.tenant_id = p_tenant and s.status in ('new', 'paid', 'packed');
$$;

-- The multi-channel view: open orders plus a count and value per channel.
create or replace function revenue.od8200_all_orders(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform revenue.require_reader(p_tenant);
  with o as (select * from revenue.od8200_open_orders(p_tenant))
  select jsonb_build_object(
    'channels', coalesce((select jsonb_agg(jsonb_build_object('channel', channel, 'orders', n, 'value', v, 'oldest_days', d)
                                   order by n desc, channel)
                            from (select channel, count(*) n, round(sum(total), 2) v, max(days_waiting) d from o group by channel) g), '[]'::jsonb),
    'orders', coalesce((select jsonb_agg(jsonb_build_object('source', source, 'id', id, 'ref', ref, 'channel', channel,
                                   'customer', customer, 'order_date', order_date, 'days_waiting', days_waiting, 'total', total,
                                   'currency', currency, 'status', status, 'paid', paid) order by order_date, ref)
                          from (select * from o order by order_date, ref limit 1000) x), '[]'::jsonb))
  into v_out;
  return v_out;
end $$;

create or replace function revenue.od8200_rules(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform revenue.require_reader(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'position', r.position, 'active', r.active,
      'channel', r.channel, 'min_total', r.min_total, 'max_total', r.max_total, 'customer_id', r.customer_id,
      'customer', c.name, 'min_days_waiting', r.min_days_waiting, 'action', r.action, 'points', r.points,
      'route_to', r.route_to, 'note', r.note) order by r.position, r.created_at)
    from revenue.order_rules r left join accounting.customers c on c.id = r.customer_id
   where r.tenant_id = p_tenant), '[]'::jsonb);
end $$;

create or replace function revenue.od8200_save_rule(p_tenant uuid, p_id uuid, p_data jsonb)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare
  v_id uuid := p_id;
  v_name text := btrim(coalesce(p_data->>'name', ''));
  v_action text := coalesce(p_data->>'action', '');
  v_customer uuid := nullif(p_data->>'customer_id', '')::uuid;
begin
  perform revenue.od8200_require_manager(p_tenant);
  if v_name = '' then raise exception 'Give the rule a name'; end if;
  if v_action not in ('priority', 'hold', 'route') then raise exception 'Choose what the rule does'; end if;
  if v_customer is not null and not exists (select 1 from accounting.customers where id = v_customer and tenant_id = p_tenant) then
    raise exception 'Customer not found';
  end if;
  if v_id is null then
    insert into revenue.order_rules (tenant_id, name, position, active, channel, min_total, max_total, customer_id,
                                     min_days_waiting, action, points, route_to, note, created_by)
    values (p_tenant, left(v_name, 80), coalesce(nullif(p_data->>'position', '')::int, 100),
            coalesce((p_data->>'active')::boolean, true), nullif(btrim(p_data->>'channel'), ''),
            nullif(p_data->>'min_total', '')::numeric, nullif(p_data->>'max_total', '')::numeric, v_customer,
            nullif(p_data->>'min_days_waiting', '')::int, v_action,
            case when v_action = 'priority' then coalesce(nullif(p_data->>'points', '')::int, 0) else 0 end,
            case when v_action = 'route' then nullif(btrim(p_data->>'route_to'), '') end,
            nullif(btrim(p_data->>'note'), ''), auth.uid())
    returning id into v_id;
  else
    update revenue.order_rules set
      name = left(v_name, 80), position = coalesce(nullif(p_data->>'position', '')::int, position),
      active = coalesce((p_data->>'active')::boolean, active), channel = nullif(btrim(p_data->>'channel'), ''),
      min_total = nullif(p_data->>'min_total', '')::numeric, max_total = nullif(p_data->>'max_total', '')::numeric,
      customer_id = v_customer, min_days_waiting = nullif(p_data->>'min_days_waiting', '')::int, action = v_action,
      points = case when v_action = 'priority' then coalesce(nullif(p_data->>'points', '')::int, 0) else 0 end,
      route_to = case when v_action = 'route' then nullif(btrim(p_data->>'route_to'), '') end,
      note = nullif(btrim(p_data->>'note'), '')
    where id = v_id and tenant_id = p_tenant;
    if not found then raise exception 'Rule not found'; end if;
  end if;
  return v_id;
end $$;

create or replace function revenue.od8200_delete_rule(p_tenant uuid, p_id uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform revenue.od8200_require_manager(p_tenant);
  delete from revenue.order_rules where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Rule not found'; end if;
end $$;

-- Work-first list: score, what the rules say, and why.
create or replace function revenue.od8200_priorities(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform revenue.require_reader(p_tenant);
  with o as (
    select x.*, percent_rank() over (order by x.total) pr from revenue.od8200_open_orders(p_tenant) x),
  m as (
    select o.id, r.name, r.action, r.points, r.route_to, r.position, r.created_at
      from o join revenue.order_rules r on r.tenant_id = p_tenant and r.active
     where (r.channel is null or lower(r.channel) = lower(o.channel))
       and (r.min_total is null or o.total >= r.min_total)
       and (r.max_total is null or o.total <= r.max_total)
       and (r.customer_id is null or r.customer_id = o.customer_id)
       and (r.min_days_waiting is null or o.days_waiting >= r.min_days_waiting)),
  agg as (
    select m.id,
           coalesce(sum(m.points) filter (where m.action = 'priority'), 0) pts,
           bool_or(m.action = 'hold') held,
           (array_agg(m.route_to order by m.position, m.created_at) filter (where m.action = 'route'))[1] route,
           jsonb_agg(case m.action
                       when 'priority' then 'Rule "' || m.name || '": ' || case when m.points >= 0 then '+' else '' end || m.points || ' points'
                       when 'hold' then 'Rule "' || m.name || '": hold for a check before it goes out'
                       else 'Rule "' || m.name || '": send to ' || m.route_to end
                     order by m.position, m.created_at) why
      from m group by m.id),
  s as (
    select o.*, least(o.days_waiting * 4, 40) p_age, round(30 * coalesce(o.pr, 0)) p_val, case when o.paid then 10 else 0 end p_paid,
           coalesce(a.pts, 0) p_rule, coalesce(a.held, false) held, a.route, coalesce(a.why, '[]'::jsonb) rule_why
      from o left join agg a on a.id = o.id)
  select jsonb_build_object(
    'as_of', current_date,
    'rules_active', (select count(*) from revenue.order_rules where tenant_id = p_tenant and active),
    'orders', coalesce(jsonb_agg(jsonb_build_object(
        'source', source, 'id', id, 'ref', ref, 'channel', channel, 'customer', customer, 'order_date', order_date,
        'days_waiting', days_waiting, 'total', total, 'currency', currency, 'status', status,
        'score', greatest(p_age + p_val + p_paid + p_rule, 0), 'held', held, 'route_to', route,
        'why', jsonb_build_array(
                 'Waiting ' || days_waiting || ' day' || case when days_waiting = 1 then '' else 's' end || ': +' || p_age,
                 'Order value (bigger than ' || round(100 * coalesce(pr, 0)) || '% of open orders): +' || p_val)
               || case when paid then jsonb_build_array('Already paid: +10') else '[]'::jsonb end
               || rule_why)
      order by held, greatest(p_age + p_val + p_paid + p_rule, 0) desc, order_date, ref), '[]'::jsonb))
  into v_out from (select * from s order by held, greatest(p_age + p_val + p_paid + p_rule, 0) desc limit 500) s;
  return v_out;
end $$;

revoke all on function revenue.od8200_require_manager(uuid), revenue.od8200_open_orders(uuid) from public, anon, authenticated;
revoke all on function revenue.od8200_all_orders(uuid), revenue.od8200_rules(uuid), revenue.od8200_save_rule(uuid, uuid, jsonb),
  revenue.od8200_delete_rule(uuid, uuid), revenue.od8200_priorities(uuid) from public, anon;
grant execute on function revenue.od8200_all_orders(uuid), revenue.od8200_rules(uuid), revenue.od8200_save_rule(uuid, uuid, jsonb),
  revenue.od8200_delete_rule(uuid, uuid), revenue.od8200_priorities(uuid) to authenticated;
