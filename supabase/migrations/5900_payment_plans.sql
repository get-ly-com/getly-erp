-- 5900 Payment Plan Builder
-- Offer a customer an instalment plan on their overdue invoices: how many instalments, how much, which dates.
-- Every instalment is matched against the money that actually arrives on those invoices (oldest instalment first)
-- and is marked kept (covered by its date plus grace), late (covered after the grace) or broken (not covered).
-- A broken instalment warns the owners once and puts the customer back on today's chase list.
--
-- Reused, not rebuilt:
--  * accounting.coll_open_items (1101) decides which invoices can go into a plan (overdue, not disputed).
--  * accounting.followup_notes (041) is the log, and its next_date is what the auto-chase ladder (5300) already
--    reads to pause reminders, so a plan on track pauses the ladder and a broken one releases it, with no change to 5300.
--  * accounting.payment_promises (1101) is a single promise; a plan is several dated instalments, so it is a new table.
--  * Promise Keeper (5420) is read-only over quotes, jobs and milestones; there is no overlap.
-- Rules only, no AI. Amounts are in the company currency, matched on accounting.payments.control_amount like promises.

create table if not exists accounting.payment_plans (
  id            uuid primary key default gen_random_uuid(),
  tenant_id     uuid not null references public.tenants(id) on delete cascade,
  customer_id   uuid not null references accounting.customers(id) on delete cascade,
  status        text not null default 'active' check (status in ('active', 'kept', 'broken', 'cancelled')),
  total         numeric(18,2) not null check (total > 0 and total < 1000000000000),
  start_balance numeric(18,2) not null check (start_balance > 0),   -- what the invoices owed when the plan was agreed
  grace_days    int not null default 2 check (grace_days between 0 and 30),
  note          text check (length(note) <= 1000),
  created_by    uuid references auth.users(id) on delete set null,
  created_by_email text,
  created_at    timestamptz not null default now(),
  resolved_at   timestamptz
);
create index if not exists idx_payment_plans_tenant on accounting.payment_plans (tenant_id, status);
create index if not exists idx_payment_plans_customer on accounting.payment_plans (customer_id, created_at desc);

create table if not exists accounting.payment_plan_invoices (
  plan_id     uuid not null references accounting.payment_plans(id) on delete cascade,
  invoice_id  uuid not null references accounting.invoices(id) on delete cascade,
  tenant_id   uuid not null references public.tenants(id) on delete cascade,
  primary key (plan_id, invoice_id)
);
create index if not exists idx_payment_plan_invoices_invoice on accounting.payment_plan_invoices (invoice_id);

create table if not exists accounting.payment_plan_items (
  id          uuid primary key default gen_random_uuid(),
  plan_id     uuid not null references accounting.payment_plans(id) on delete cascade,
  tenant_id   uuid not null references public.tenants(id) on delete cascade,
  seq         int not null check (seq between 1 and 24),
  due_date    date not null,
  amount      numeric(18,2) not null check (amount > 0 and amount < 1000000000000),
  paid        numeric(18,2) not null default 0,
  status      text not null default 'open' check (status in ('open', 'kept', 'late', 'broken')),
  settled_on  date,
  unique (plan_id, seq)
);
create index if not exists idx_payment_plan_items_tenant on accounting.payment_plan_items (tenant_id, status, due_date);

alter table accounting.payment_plans enable row level security;
alter table accounting.payment_plan_invoices enable row level security;
alter table accounting.payment_plan_items enable row level security;
-- Tables are read and written only through the functions below
revoke all on accounting.payment_plans, accounting.payment_plan_invoices, accounting.payment_plan_items from public, anon, authenticated;

-- Make a plan ------------------------------------------------------------------------------------
-- p_items: [{"due_date": "2027-01-15", "amount": 500}, ...] in date order, 1 to 24 instalments.
create or replace function accounting.pp_create(p_tenant uuid, p_customer uuid, p_invoice_ids uuid[], p_items jsonb,
  p_grace int default 2, p_note text default null)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare
  v_plan uuid;
  v_balance numeric; v_total numeric; v_n int; v_prev date; v_cnt int; v_seq int := 0;
  v_ids uuid[]; it jsonb; v_due date; v_amt numeric;
  v_email text := coalesce((select email from auth.users where id = auth.uid()), 'user');
  v_cur text := accounting.base_currency(p_tenant);
  v_name text;
begin
  if not accounting.ar_manager(p_tenant) then raise exception 'Not allowed' using errcode = '42501'; end if;
  if p_grace is null or p_grace not between 0 and 30 then raise exception 'Grace days must be between 0 and 30' using errcode = '22023'; end if;
  if p_note is not null and length(p_note) > 1000 then raise exception 'Note is too long' using errcode = '22023'; end if;
  select name into v_name from accounting.customers where id = p_customer and tenant_id = p_tenant;
  if v_name is null then raise exception 'Customer not found' using errcode = '22023'; end if;

  select coalesce(array_agg(distinct x), '{}') into v_ids from unnest(coalesce(p_invoice_ids, '{}')) x;
  if cardinality(v_ids) = 0 then raise exception 'Pick at least one overdue invoice' using errcode = '22023'; end if;

  -- Only this customer's overdue, undisputed invoices, and none that sit in another live plan
  select count(*), coalesce(sum(o.base_balance), 0) into v_cnt, v_balance
    from accounting.coll_open_items(p_tenant) o
   where o.invoice_id = any (v_ids) and o.customer_id = p_customer and o.days > 0 and not o.disputed;
  if v_cnt <> cardinality(v_ids) then
    raise exception 'Every invoice must be overdue, undisputed, still unpaid and belong to this customer' using errcode = '22023';
  end if;
  if exists (select 1 from accounting.payment_plan_invoices pi join accounting.payment_plans p on p.id = pi.plan_id
              where pi.invoice_id = any (v_ids) and p.status in ('active', 'broken')) then
    raise exception 'One of these invoices is already on a payment plan. Cancel that plan first.' using errcode = '22023';
  end if;

  if jsonb_typeof(p_items) <> 'array' then raise exception 'Instalments must be a list' using errcode = '22023'; end if;
  v_n := jsonb_array_length(p_items);
  if v_n not between 1 and 24 then raise exception 'A plan has 1 to 24 instalments' using errcode = '22023'; end if;

  v_total := 0;
  for it in select * from jsonb_array_elements(p_items) loop
    begin
      v_due := (it->>'due_date')::date;
      v_amt := round((it->>'amount')::numeric, 2);
    exception when others then
      raise exception 'Each instalment needs a date and an amount' using errcode = '22023';
    end;
    if v_due is null or v_amt is null or v_amt <= 0 then raise exception 'Each instalment needs a date and an amount above zero' using errcode = '22023'; end if;
    if v_due < current_date then raise exception 'Instalment dates cannot be in the past' using errcode = '22023'; end if;
    if v_prev is not null and v_due <= v_prev then raise exception 'Instalment dates must be in order, one per date' using errcode = '22023'; end if;
    v_prev := v_due;
    v_total := v_total + v_amt;
  end loop;
  if v_total > v_balance + 0.01 then
    raise exception 'The instalments add up to %, more than the % owed on these invoices',
      accounting.doc_money(v_total, v_cur), accounting.doc_money(v_balance, v_cur) using errcode = '22023';
  end if;

  insert into accounting.payment_plans (tenant_id, customer_id, total, start_balance, grace_days, note, created_by, created_by_email)
    values (p_tenant, p_customer, v_total, v_balance, p_grace, nullif(btrim(p_note), ''), auth.uid(), v_email)
    returning id into v_plan;
  insert into accounting.payment_plan_invoices (plan_id, invoice_id, tenant_id)
    select v_plan, x, p_tenant from unnest(v_ids) x;
  for it in select * from jsonb_array_elements(p_items) loop
    v_seq := v_seq + 1;
    insert into accounting.payment_plan_items (plan_id, tenant_id, seq, due_date, amount)
      values (v_plan, p_tenant, v_seq, (it->>'due_date')::date, round((it->>'amount')::numeric, 2));
  end loop;

  -- The chase ladder (5300) pauses while the latest note has a later follow-up date
  insert into accounting.followup_notes (tenant_id, customer_id, level_name, note, next_date, action, created_by, created_by_email)
    select p_tenant, p_customer, 'Payment plan agreed',
           format('Payment plan of %s in %s instalment%s, first %s on %s.', accounting.doc_money(v_total, v_cur), v_n,
                  case when v_n = 1 then '' else 's' end, accounting.doc_money(i.amount, v_cur), to_char(i.due_date, 'DD Mon YYYY')),
           i.due_date, 'promise', auth.uid(), v_email
      from accounting.payment_plan_items i where i.plan_id = v_plan and i.seq = 1;
  return v_plan;
end $$;

-- Match payments to instalments and settle statuses for one plan. Returns how many instalments just broke.
create or replace function accounting.pp_refresh(p_plan uuid)
returns int language plpgsql volatile security definer set search_path to '' as $$
declare
  p accounting.payment_plans;
  r record;
  v_paid numeric; v_remaining numeric; v_covered numeric; v_when date;
  v_status text; v_item_paid numeric; v_settled boolean; v_broke int := 0;
  v_cur text; v_name text; v_next date; v_open int; v_bad int; v_newkept boolean := false;
begin
  select * into p from accounting.payment_plans where id = p_plan for update;
  if not found or p.status in ('cancelled', 'kept') then return 0; end if;
  v_cur := accounting.base_currency(p.tenant_id);
  select name into v_name from accounting.customers where id = p.customer_id;

  select coalesce(sum(pm.control_amount), 0) into v_paid
    from accounting.payments pm join accounting.payment_plan_invoices pi on pi.invoice_id = pm.invoice_id and pi.plan_id = p.id
   where pm.voided_at is null and not pm.is_write_off and pm.created_at >= p.created_at::timestamp;
  select coalesce(sum(greatest(i.base_amount - i.base_settled, 0)), 0) into v_remaining
    from accounting.invoices i join accounting.payment_plan_invoices pi on pi.invoice_id = i.id and pi.plan_id = p.id
   where i.status in ('sent', 'partial');
  -- A credit note or settlement outside payments also shrinks what is owed, so count the larger of the two views
  v_covered := greatest(v_paid, p.start_balance - v_remaining);

  for r in select i.*, sum(i.amount) over (order by i.seq) as cum from accounting.payment_plan_items i where i.plan_id = p.id order by i.seq loop
    v_settled := v_covered >= r.cum - 0.01;
    v_item_paid := least(r.amount, greatest(0, v_covered - (r.cum - r.amount)));
    v_when := r.settled_on;
    if v_settled and v_when is null then
      select min(x.d) into v_when from (
        select pm.payment_date d, sum(pm.control_amount) over (order by pm.payment_date, pm.created_at, pm.id) run
          from accounting.payments pm join accounting.payment_plan_invoices pi on pi.invoice_id = pm.invoice_id and pi.plan_id = p.id
         where pm.voided_at is null and not pm.is_write_off and pm.created_at >= p.created_at::timestamp) x
       where x.run >= r.cum - 0.01;
      v_when := greatest(coalesce(v_when, current_date), p.created_at::date);
    end if;
    v_status := case
      when v_settled then case when v_when <= r.due_date + p.grace_days then 'kept' else 'late' end
      when current_date > r.due_date + p.grace_days then 'broken'
      else 'open' end;
    if v_status is distinct from r.status or v_item_paid is distinct from r.paid or v_when is distinct from r.settled_on then
      update accounting.payment_plan_items set status = v_status, paid = v_item_paid, settled_on = case when v_settled then v_when end where id = r.id;
    end if;
    if v_status = 'kept' and r.status <> 'kept' then v_newkept := true; end if;
    if v_status = 'broken' and r.status = 'open' then
      v_broke := v_broke + 1;
      insert into accounting.followup_notes (tenant_id, customer_id, level_name, note, next_date, action, created_by_email)
        values (p.tenant_id, p.customer_id, 'Payment plan instalment missed',
                format('Instalment %s of %s (%s, due %s) has not been paid. Follow up today.', r.seq,
                       (select count(*) from accounting.payment_plan_items where plan_id = p.id),
                       accounting.doc_money(r.amount, v_cur), to_char(r.due_date, 'DD Mon YYYY')),
                current_date, 'promise_broken', 'Get-ly');
      insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select p.tenant_id, m.user_id, 'Payment plan broken: ' || coalesce(v_name, 'customer'),
               format('Instalment %s of %s was due %s and is still unpaid.', r.seq, accounting.doc_money(r.amount, v_cur), to_char(r.due_date, 'DD Mon YYYY')),
               '/dashboard/accounting/collections', 'payplan:broken:' || r.id, 'insights'
          from public.tenant_members m where m.tenant_id = p.tenant_id and m.role in ('owner', 'admin', 'accountant')
        on conflict do nothing;
    end if;
  end loop;

  select count(*) filter (where status = 'open'), count(*) filter (where status in ('broken', 'late')),
         min(due_date) filter (where status = 'open')
    into v_open, v_bad, v_next from accounting.payment_plan_items where plan_id = p.id;

  if v_open = 0 and not exists (select 1 from accounting.payment_plan_items where plan_id = p.id and status = 'broken') then
    -- Everything is settled: kept if nothing was ever late or broken
    update accounting.payment_plans set status = case when v_bad = 0 then 'kept' else 'broken' end, resolved_at = coalesce(resolved_at, now()) where id = p.id;
    if v_bad = 0 then
      insert into accounting.followup_notes (tenant_id, customer_id, level_name, note, action, created_by_email)
        values (p.tenant_id, p.customer_id, 'Payment plan kept', format('Payment plan of %s was paid in full on time.', accounting.doc_money(p.total, v_cur)), 'promise_kept', 'Get-ly');
    end if;
  elsif v_bad > 0 and p.status = 'active' then
    update accounting.payment_plans set status = 'broken' where id = p.id;
  end if;

  -- Keep the ladder paused until the next open instalment, once the earlier ones have been paid
  if v_next is not null and v_bad = 0 and v_newkept then
    insert into accounting.followup_notes (tenant_id, customer_id, level_name, note, next_date, action, created_by_email)
      values (p.tenant_id, p.customer_id, 'Payment plan on track', 'Instalment received. Next one is due ' || to_char(v_next, 'DD Mon YYYY') || '.', v_next, 'promise', 'Get-ly');
  end if;
  return v_broke;
end $$;

create or replace function accounting.pp_refresh_tenant(p_tenant uuid)
returns int language plpgsql volatile security definer set search_path to '' as $$
declare r record; n int := 0;
begin
  for r in select id from accounting.payment_plans where tenant_id = p_tenant and status in ('active', 'broken') loop
    n := n + accounting.pp_refresh(r.id);
  end loop;
  return n;
end $$;

-- Daily job: settle every live plan, one company at a time (a broken company must not stop the rest)
create or replace function accounting.pp_refresh_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t uuid; n int := 0;
begin
  for t in select distinct tenant_id from accounting.payment_plans where status in ('active', 'broken') loop
    begin
      n := n + accounting.pp_refresh_tenant(t);
    exception when others then
      raise warning 'Payment plan check for % failed: %', t, sqlerrm;
    end;
  end loop;
  return n;
end $$;

-- Cancel a plan (the invoices go back to normal chasing)
create or replace function accounting.pp_cancel(p_tenant uuid, p_plan uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare p accounting.payment_plans;
begin
  if not accounting.ar_manager(p_tenant) then raise exception 'Not allowed' using errcode = '42501'; end if;
  select * into p from accounting.payment_plans where id = p_plan and tenant_id = p_tenant for update;
  if not found then raise exception 'Plan not found' using errcode = '22023'; end if;
  if p.status = 'cancelled' then return jsonb_build_object('status', 'cancelled'); end if;
  update accounting.payment_plans set status = 'cancelled', resolved_at = now() where id = p.id;
  insert into accounting.followup_notes (tenant_id, customer_id, level_name, note, next_date, action, created_by, created_by_email)
    values (p_tenant, p.customer_id, 'Payment plan cancelled', 'Payment plan cancelled. Normal chasing resumes.', current_date, 'note', auth.uid(),
            coalesce((select email from auth.users where id = auth.uid()), 'user'));
  return jsonb_build_object('status', 'cancelled');
end $$;

-- What the Collections card calls: every plan that is live or finished in the last 90 days, with instalments
create or replace function accounting.pp_list(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_cur text; result jsonb;
begin
  if not accounting.ar_is_member(p_tenant) then raise exception 'Not found' using errcode = '42501'; end if;
  if exists (select 1 from accounting.payment_plans where tenant_id = p_tenant and status in ('active', 'broken')) then
    perform accounting.pp_refresh_tenant(p_tenant);
  end if;
  v_cur := accounting.base_currency(p_tenant);
  select jsonb_build_object(
    'currency', v_cur,
    'can_manage', accounting.ar_manager(p_tenant),
    'broken_items', (select count(*) from accounting.payment_plan_items i join accounting.payment_plans p on p.id = i.plan_id
                      where i.tenant_id = p_tenant and i.status = 'broken' and p.status in ('active', 'broken')),
    'plans', coalesce((select jsonb_agg(jsonb_build_object(
        'id', p.id, 'customer_id', p.customer_id, 'customer', c.name, 'status', p.status, 'total', p.total,
        'paid', coalesce((select sum(i.paid) from accounting.payment_plan_items i where i.plan_id = p.id), 0),
        'grace_days', p.grace_days, 'note', p.note, 'created_at', p.created_at,
        'invoices', (select coalesce(jsonb_agg(inv.invoice_number order by inv.invoice_number), '[]'::jsonb)
                       from accounting.payment_plan_invoices pi join accounting.invoices inv on inv.id = pi.invoice_id where pi.plan_id = p.id),
        'items', (select jsonb_agg(jsonb_build_object('seq', i.seq, 'due_date', i.due_date, 'amount', i.amount, 'paid', i.paid,
                    'status', i.status, 'settled_on', i.settled_on) order by i.seq) from accounting.payment_plan_items i where i.plan_id = p.id))
        order by (p.status = 'broken') desc, (p.status = 'active') desc, p.created_at desc)
      from accounting.payment_plans p join accounting.customers c on c.id = p.customer_id
     where p.tenant_id = p_tenant and (p.status in ('active', 'broken') or p.resolved_at >= now() - interval '90 days')), '[]'::jsonb))
  into result;
  return result;
end $$;

-- Lock down: internal functions are not callable from the API; the three screens' functions are for signed-in users only
revoke all on function accounting.pp_refresh(uuid), accounting.pp_refresh_tenant(uuid), accounting.pp_refresh_all() from public, anon, authenticated;
revoke all on function accounting.pp_create(uuid, uuid, uuid[], jsonb, int, text), accounting.pp_cancel(uuid, uuid), accounting.pp_list(uuid) from public, anon;
grant execute on function accounting.pp_create(uuid, uuid, uuid[], jsonb, int, text), accounting.pp_cancel(uuid, uuid), accounting.pp_list(uuid) to authenticated;

-- 08:00 UTC daily (06:30-06:50 is taken on live)
select cron.schedule('payment-plans-daily', '0 8 * * *', 'select accounting.pp_refresh_all()')
 where not exists (select 1 from cron.job where jobname = 'payment-plans-daily');
