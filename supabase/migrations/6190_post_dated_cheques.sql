-- 6190 Post-dated cheque tracker.
--
-- In the Gulf (and much of Asia and Africa) customers pay with post-dated cheques and suppliers are paid the same way.
-- The money is promised for a date, not in the bank yet. This tracker answers: what matures in the next 60 days and how
-- much per week, which cheques are past their date and not deposited, which came back bounced and from whom, and what
-- all of that does to the 13-week cash forecast.
--
-- What already exists and is NOT reused, and why:
--   accounting.fin_cheques (321) is the credit-union cheque clearing for member savings accounts. It has no cheque date
--   (maturity), no customer or supplier, and every row needs a deposit account, so a trading company cannot use it.
-- What is reused:
--   accounting.cash_forecast_13w_detail (1646) for the forecast weeks and the forecast's own invoice and bill lines;
--   analytics.ceo_role-style role rule (owner, admin, accountant); crm.notifications with dedupe keys; accounting.customers,
--   vendors, invoices and bills for the optional links.
--
-- New table accounting.pdc_cheques (amounts are in the company base currency). The tracker does not post ledger entries:
-- the payment itself is still recorded where it is today (receive payment, pay bill). Status moves held -> deposited ->
-- cleared, or bounced (then resolved when settled another way), or cancelled.
--
-- Cash impact against the 13-week forecast (rules only, no AI):
--   * a cheque linked to an OPEN invoice or bill that the forecast already counts: the forecast amount is moved from the
--     forecast date to the cheque date (so a long-dated cheque pushes cash later, as it really does);
--   * a cheque with no link (or linked to something the forecast does not carry): added on its cheque date;
--   * a cheque linked to a document already marked paid: counted in "already settled in the books", no change made, because
--     the ledger may already show the cash.
--   Cheques dated in the past that are not cleared yet fall in week 1. Cheques later than week 13 add nothing.
-- Adjusted closing balance = forecast closing balance + the running total of those moves.

create table if not exists accounting.pdc_cheques (
  id            uuid primary key default gen_random_uuid(),
  tenant_id     uuid not null references public.tenants(id) on delete cascade,
  direction     text not null check (direction in ('received', 'issued')),
  cheque_number text not null check (length(btrim(cheque_number)) between 1 and 40),
  bank_name     text check (length(bank_name) <= 120),
  party_name    text not null check (length(btrim(party_name)) between 1 and 160),
  customer_id   uuid references accounting.customers(id) on delete set null,
  vendor_id     uuid references accounting.vendors(id) on delete set null,
  invoice_id    uuid references accounting.invoices(id) on delete set null,
  bill_id       uuid references accounting.bills(id) on delete set null,
  amount        numeric(14,2) not null check (amount > 0),
  cheque_date   date not null,
  received_on   date not null default current_date,
  status        text not null default 'held' check (status in ('held', 'deposited', 'cleared', 'bounced', 'cancelled')),
  deposited_on  date,
  cleared_on    date,
  bounced_on    date,
  bounce_reason text check (length(bounce_reason) <= 300),
  resolved_on   date,
  notes         text check (length(notes) <= 500),
  created_by    uuid default auth.uid(),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  constraint pdc_side check (
    (direction = 'received' and vendor_id is null and bill_id is null)
    or (direction = 'issued' and customer_id is null and invoice_id is null))
);

create unique index if not exists pdc_cheques_once
  on accounting.pdc_cheques (tenant_id, direction, cheque_number, coalesce(bank_name, '')) where status <> 'cancelled';
create index if not exists pdc_cheques_tenant_status_date on accounting.pdc_cheques (tenant_id, status, cheque_date);
create index if not exists pdc_cheques_customer_idx on accounting.pdc_cheques (customer_id) where customer_id is not null;
create index if not exists pdc_cheques_vendor_idx on accounting.pdc_cheques (vendor_id) where vendor_id is not null;
create index if not exists pdc_cheques_invoice_idx on accounting.pdc_cheques (invoice_id) where invoice_id is not null;
create index if not exists pdc_cheques_bill_idx on accounting.pdc_cheques (bill_id) where bill_id is not null;

alter table accounting.pdc_cheques enable row level security;
revoke all on accounting.pdc_cheques from public, anon, authenticated;
grant select on accounting.pdc_cheques to authenticated;

drop policy if exists pdc_access_view on accounting.pdc_cheques;
create policy pdc_access_view on accounting.pdc_cheques as restrictive for select to authenticated
  using (tenant_id in (select access.readable_tenants('accounting.view')));
drop policy if exists pdc_managers_read on accounting.pdc_cheques;
create policy pdc_managers_read on accounting.pdc_cheques for select to authenticated
  using (tenant_id in (select tm.tenant_id from public.tenant_members tm
                        where tm.user_id = (select auth.uid()) and tm.role in ('owner', 'admin', 'accountant')));

-- Who may use the tracker (read and write): owner, admin, accountant, unless the company's access rules deny accounting
create or replace function accounting.pdc_role(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null or r not in ('owner', 'admin', 'accountant') or access.gate(p_tenant, 'accounting.view') = 'deny' then
    raise exception 'Only the owner, admins and accountants can manage post-dated cheques' using errcode = '42501';
  end if;
  return r;
end $$;

-- Add a cheque. p_data: direction, cheque_number, amount, cheque_date, party_name (or customer_id / vendor_id),
-- bank_name, invoice_id (received) or bill_id (issued), received_on, notes
create or replace function accounting.pdc_add(p_tenant uuid, p_data jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  d text := p_data->>'direction';
  v_amount numeric; v_date date; v_recv date;
  v_cust uuid; v_vend uuid; v_inv uuid; v_bill uuid;
  v_party text := nullif(btrim(coalesce(p_data->>'party_name', '')), '');
  v_id uuid;
begin
  perform accounting.pdc_role(p_tenant);
  if d is null or d not in ('received', 'issued') then raise exception 'Choose received or issued'; end if;
  if nullif(btrim(coalesce(p_data->>'cheque_number', '')), '') is null then raise exception 'Enter the cheque number'; end if;
  begin v_amount := (p_data->>'amount')::numeric; exception when others then v_amount := null; end;
  if v_amount is null or v_amount <= 0 then raise exception 'Amount must be a number greater than zero'; end if;
  begin v_date := (p_data->>'cheque_date')::date; exception when others then v_date := null; end;
  if v_date is null then raise exception 'Enter the date on the cheque'; end if;
  if v_date > current_date + 730 then raise exception 'The cheque date is more than two years away. Check the year'; end if;
  begin v_recv := coalesce(nullif(p_data->>'received_on', '')::date, current_date); exception when others then v_recv := null; end;
  if v_recv is null then raise exception 'The received date is not a date'; end if;

  begin
    v_cust := nullif(p_data->>'customer_id', '')::uuid; v_vend := nullif(p_data->>'vendor_id', '')::uuid;
    v_inv := nullif(p_data->>'invoice_id', '')::uuid; v_bill := nullif(p_data->>'bill_id', '')::uuid;
  exception when others then raise exception 'A link (customer, supplier, invoice or bill) is not valid'; end;

  if d = 'received' then
    if v_vend is not null or v_bill is not null then raise exception 'A received cheque links to a customer or invoice, not a supplier or bill'; end if;
    if v_inv is not null then
      select i.customer_id into v_cust from accounting.invoices i where i.id = v_inv and i.tenant_id = p_tenant;
      if not found then raise exception 'That invoice was not found'; end if;
    end if;
    if v_cust is not null then
      select c.name into v_party from accounting.customers c where c.id = v_cust and c.tenant_id = p_tenant;
      if not found then raise exception 'That customer was not found'; end if;
    end if;
  else
    if v_cust is not null or v_inv is not null then raise exception 'An issued cheque links to a supplier or bill, not a customer or invoice'; end if;
    if v_bill is not null then
      select b.vendor_id into v_vend from accounting.bills b where b.id = v_bill and b.tenant_id = p_tenant;
      if not found then raise exception 'That bill was not found'; end if;
    end if;
    if v_vend is not null then
      select v.name into v_party from accounting.vendors v where v.id = v_vend and v.tenant_id = p_tenant;
      if not found then raise exception 'That supplier was not found'; end if;
    end if;
  end if;
  if v_party is null then raise exception 'Enter who the cheque is %', case when d = 'received' then 'from' else 'to' end; end if;

  begin
    insert into accounting.pdc_cheques (tenant_id, direction, cheque_number, bank_name, party_name, customer_id, vendor_id,
                                        invoice_id, bill_id, amount, cheque_date, received_on, notes)
    values (p_tenant, d, btrim(p_data->>'cheque_number'), nullif(btrim(coalesce(p_data->>'bank_name', '')), ''), v_party,
            v_cust, v_vend, v_inv, v_bill, round(v_amount, 2), v_date, v_recv, nullif(btrim(coalesce(p_data->>'notes', '')), ''))
    returning id into v_id;
  exception when unique_violation then
    raise exception 'That cheque number is already recorded for this bank';
  end;
  return jsonb_build_object('id', v_id);
end $$;

-- Move a cheque on. p_action: deposit | clear | bounce | cancel | resolve | edit
--   deposit  held -> deposited (received cheques; date in p_data.on, default today)
--   clear    held or deposited -> cleared
--   bounce   held or deposited -> bounced (p_data.reason)
--   cancel   held -> cancelled (replaced, returned to the customer, voided)
--   resolve  bounced -> mark settled another way
--   edit     held only: cheque_date (postponed), bank_name, notes
create or replace function accounting.pdc_update(p_tenant uuid, p_id uuid, p_action text, p_data jsonb default '{}'::jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  r accounting.pdc_cheques%rowtype;
  v_on date;
  v_new date;
begin
  perform accounting.pdc_role(p_tenant);
  select * into r from accounting.pdc_cheques where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Cheque not found'; end if;
  begin v_on := coalesce(nullif(p_data->>'on', '')::date, current_date); exception when others then raise exception 'The date is not a date'; end;

  if p_action = 'deposit' then
    if r.direction <> 'received' then raise exception 'Only received cheques are deposited'; end if;
    if r.status <> 'held' then raise exception 'Only a held cheque can be deposited'; end if;
    update accounting.pdc_cheques set status = 'deposited', deposited_on = v_on, updated_at = now() where id = p_id;
  elsif p_action = 'clear' then
    if r.status not in ('held', 'deposited') then raise exception 'Only a held or deposited cheque can clear'; end if;
    update accounting.pdc_cheques set status = 'cleared', cleared_on = v_on,
      deposited_on = case when r.direction = 'received' then coalesce(r.deposited_on, v_on) else r.deposited_on end, updated_at = now() where id = p_id;
  elsif p_action = 'bounce' then
    if r.status not in ('held', 'deposited') then raise exception 'Only a held or deposited cheque can bounce'; end if;
    update accounting.pdc_cheques set status = 'bounced', bounced_on = v_on,
      bounce_reason = nullif(left(btrim(coalesce(p_data->>'reason', '')), 300), ''), updated_at = now() where id = p_id;
  elsif p_action = 'cancel' then
    if r.status <> 'held' then raise exception 'Only a held cheque can be cancelled'; end if;
    update accounting.pdc_cheques set status = 'cancelled', updated_at = now() where id = p_id;
  elsif p_action = 'resolve' then
    if r.status <> 'bounced' then raise exception 'Only a bounced cheque can be marked settled'; end if;
    update accounting.pdc_cheques set resolved_on = v_on, updated_at = now() where id = p_id;
  elsif p_action = 'edit' then
    if r.status <> 'held' then raise exception 'Only a held cheque can be changed'; end if;
    begin v_new := coalesce(nullif(p_data->>'cheque_date', '')::date, r.cheque_date); exception when others then raise exception 'The cheque date is not a date'; end;
    if v_new > current_date + 730 then raise exception 'The cheque date is more than two years away. Check the year'; end if;
    update accounting.pdc_cheques set cheque_date = v_new,
      bank_name = case when p_data ? 'bank_name' then nullif(btrim(coalesce(p_data->>'bank_name', '')), '') else bank_name end,
      notes = case when p_data ? 'notes' then nullif(left(btrim(coalesce(p_data->>'notes', '')), 500), '') else notes end,
      updated_at = now() where id = p_id;
  else
    raise exception 'Unknown action';
  end if;
  return jsonb_build_object('id', p_id, 'action', p_action);
end $$;

-- Everything except the forecast comparison. No role check: callers are pdc_tracker (checks) and the daily job.
create or replace function analytics.pdc_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_end date := p_today + 59;
  v_open jsonb; v_past jsonb; v_weeks jsonb; v_up jsonb; v_next jsonb; v_bounced jsonb; v_parties jsonb; v_sentence text;
  n_past int; a_past numeric; n_bounce int; a_bounce numeric;
  a_in numeric; a_out numeric;
begin
  select jsonb_build_object(
      'received_count', count(*) filter (where direction = 'received'),
      'received_amount', coalesce(sum(amount) filter (where direction = 'received'), 0),
      'issued_count', count(*) filter (where direction = 'issued'),
      'issued_amount', coalesce(sum(amount) filter (where direction = 'issued'), 0))
    into v_open
    from accounting.pdc_cheques where tenant_id = p_tenant and status in ('held', 'deposited');

  -- dated before today and still not deposited (received) or not cleared (issued)
  select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'direction', q.direction, 'cheque_number', q.cheque_number,
           'bank_name', q.bank_name, 'party', q.party_name, 'amount', q.amount, 'cheque_date', q.cheque_date, 'status', q.status,
           'days_past', p_today - q.cheque_date) order by q.cheque_date, q.created_at), '[]'::jsonb),
         count(*), coalesce(sum(q.amount), 0)
    into v_past, n_past, a_past
    from (select * from accounting.pdc_cheques c
           where c.tenant_id = p_tenant and c.cheque_date < p_today
             and ((c.direction = 'received' and c.status = 'held') or (c.direction = 'issued' and c.status in ('held', 'deposited')))
           order by c.cheque_date, c.created_at limit 100) q;

  -- next 60 days, per week (9 buckets, the last one is 4 days)
  select jsonb_agg(jsonb_build_object('week', g.k + 1, 'start', p_today + g.k * 7, 'end', least(p_today + g.k * 7 + 6, v_end),
           'in', coalesce(w.a_in, 0), 'out', coalesce(w.a_out, 0), 'net', coalesce(w.a_in, 0) - coalesce(w.a_out, 0),
           'count_in', coalesce(w.n_in, 0), 'count_out', coalesce(w.n_out, 0)) order by g.k)
    into v_weeks
    from generate_series(0, 8) g(k)
    left join (select ((c.cheque_date - p_today) / 7) as k,
                      sum(c.amount) filter (where c.direction = 'received') a_in, sum(c.amount) filter (where c.direction = 'issued') a_out,
                      count(*) filter (where c.direction = 'received') n_in, count(*) filter (where c.direction = 'issued') n_out
                 from accounting.pdc_cheques c
                where c.tenant_id = p_tenant and c.status in ('held', 'deposited') and c.cheque_date between p_today and v_end
                group by 1) w on w.k = g.k;

  select coalesce(sum(amount) filter (where direction = 'received'), 0), coalesce(sum(amount) filter (where direction = 'issued'), 0)
    into a_in, a_out
    from accounting.pdc_cheques
   where tenant_id = p_tenant and status in ('held', 'deposited') and cheque_date between p_today and v_end;
  v_next := jsonb_build_object('in', a_in, 'out', a_out, 'net', a_in - a_out);

  select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'direction', q.direction, 'cheque_number', q.cheque_number,
           'bank_name', q.bank_name, 'party', q.party_name, 'amount', q.amount, 'cheque_date', q.cheque_date, 'status', q.status,
           'days_until', q.cheque_date - p_today) order by q.cheque_date, q.created_at), '[]'::jsonb)
    into v_up
    from (select * from accounting.pdc_cheques c
           where c.tenant_id = p_tenant and c.status in ('held', 'deposited') and c.cheque_date between p_today and v_end
           order by c.cheque_date, c.created_at limit 100) q;

  -- bounced and not settled yet
  select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'direction', q.direction, 'cheque_number', q.cheque_number,
           'bank_name', q.bank_name, 'party', q.party_name, 'amount', q.amount, 'cheque_date', q.cheque_date,
           'bounced_on', q.bounced_on, 'reason', q.bounce_reason, 'days_since', p_today - q.bounced_on) order by q.bounced_on desc), '[]'::jsonb),
         count(*), coalesce(sum(q.amount), 0)
    into v_bounced, n_bounce, a_bounce
    from (select * from accounting.pdc_cheques c
           where c.tenant_id = p_tenant and c.status = 'bounced' and c.resolved_on is null
           order by c.bounced_on desc nulls last limit 100) q;

  -- who bounces: every party with a bounce in the last 12 months (settled ones count too), with what is still unsettled
  -- and how many of their other cheques we are still holding
  select coalesce(jsonb_agg(jsonb_build_object('party', p.party, 'direction', p.direction, 'bounces_12m', p.n, 'unsettled', p.unsettled,
           'unsettled_amount', p.unsettled_amount, 'last_bounced', p.last_bounced, 'still_holding', p.holding, 'still_holding_amount', p.holding_amount)
           order by p.unsettled_amount desc, p.n desc, p.last_bounced desc), '[]'::jsonb)
    into v_parties
    from (select b.k, max(b.party_name) party, b.direction, count(*)::int n,
                 count(*) filter (where b.resolved_on is null)::int unsettled,
                 coalesce(sum(b.amount) filter (where b.resolved_on is null), 0) unsettled_amount,
                 max(b.bounced_on) last_bounced,
                 (select count(*) from accounting.pdc_cheques h where h.tenant_id = p_tenant and h.direction = b.direction
                     and h.status in ('held', 'deposited') and coalesce(h.customer_id::text, h.vendor_id::text, 'n:' || lower(btrim(h.party_name))) = b.k)::int holding,
                 (select coalesce(sum(h.amount), 0) from accounting.pdc_cheques h where h.tenant_id = p_tenant and h.direction = b.direction
                     and h.status in ('held', 'deposited') and coalesce(h.customer_id::text, h.vendor_id::text, 'n:' || lower(btrim(h.party_name))) = b.k) holding_amount
            from (select c.*, coalesce(c.customer_id::text, c.vendor_id::text, 'n:' || lower(btrim(c.party_name))) k
                    from accounting.pdc_cheques c
                   where c.tenant_id = p_tenant and c.status = 'bounced' and c.bounced_on >= p_today - 365) b
           group by b.k, b.direction
           order by 6 desc, 4 desc limit 10) p;

  v_sentence := case when (v_open->>'received_count')::int + (v_open->>'issued_count')::int + n_bounce = 0
      then 'No post-dated cheques are open.'
      else format('In the next 60 days %s comes in on received cheques and %s goes out on issued cheques (%s net).',
             to_char(a_in, 'FM999,999,999,990'), to_char(a_out, 'FM999,999,999,990'),
             case when a_in - a_out < 0 then '-' else '' end || to_char(abs(a_in - a_out), 'FM999,999,999,990')) end
    || case when n_past > 0 then format(' %s %s past %s date and not deposited or cleared yet (%s).', n_past, case when n_past = 1 then 'cheque is' else 'cheques are' end,
         case when n_past = 1 then 'its' else 'their' end, to_char(a_past, 'FM999,999,999,990')) else '' end
    || case when n_bounce > 0 then format(' %s bounced %s still not settled (%s).', n_bounce, case when n_bounce = 1 then 'cheque is' else 'cheques are' end,
         to_char(a_bounce, 'FM999,999,999,990')) else '' end;

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'open', v_open,
    'next_60', v_next, 'weeks', v_weeks, 'upcoming', v_up,
    'past_maturity', jsonb_build_object('count', n_past, 'amount', a_past, 'items', v_past),
    'bounced', jsonb_build_object('count', n_bounce, 'amount', a_bounce, 'items', v_bounced, 'parties', v_parties),
    'sentence', v_sentence);
end $$;

-- Open cheques against the 13-week forecast (see the header for the rules). Needs a signed-in member: the forecast checks it.
create or replace function analytics.pdc_forecast_impact(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  fc jsonb := accounting.cash_forecast_13w_detail(p_tenant, p_today);
  v_min numeric := coalesce((fc->>'min_cash')::numeric, 0);
  v_weeks jsonb; v_summary jsonb; v_low_fc jsonb; v_low_adj jsonb; v_sentence text;
  v_settled_n int; v_settled_a numeric; v_extra_a numeric; v_moved_a numeric;
begin
  with ch as (
    select c.id, c.direction, c.amount, c.cheque_date, coalesce(c.invoice_id, c.bill_id) doc,
           coalesce(coalesce(i.status, b.status) in ('paid', 'void'), false) as settled,
           case when c.cheque_date > p_today + 90 then null else greatest(0, (c.cheque_date - p_today) / 7) + 1 end as mat_week
      from accounting.pdc_cheques c
      left join accounting.invoices i on i.id = c.invoice_id and i.tenant_id = p_tenant
      left join accounting.bills b on b.id = c.bill_id and b.tenant_id = p_tenant
     where c.tenant_id = p_tenant and c.status in ('held', 'deposited')
  ), m as (
    select ch.*, f.item_amt, f.item_week from ch
      left join lateral (select abs((x->>'amount')::numeric) item_amt, (x->>'week')::int item_week
                           from jsonb_array_elements(fc->'items') x
                          where ch.doc is not null and x->>'ref' = ch.doc::text and x->>'kind' in ('invoice', 'bill')
                          order by abs((x->>'amount')::numeric) desc limit 1) f on true
  ), al as (
    select m.*, case when m.item_amt is null or m.settled then 0
             else greatest(0, least(m.amount, m.item_amt - coalesce(sum(m.amount) over (partition by m.doc order by m.cheque_date, m.id
                       rows between unbounded preceding and 1 preceding), 0))) end as removed
      from m
  ), eff as (
    select al.mat_week as wk, case when al.direction = 'received' then al.amount else -al.amount end as delta, 'add' as kind
      from al where not al.settled and al.mat_week is not null
    union all
    select al.item_week, case when al.direction = 'received' then -al.removed else al.removed end, 'move'
      from al where not al.settled and al.removed > 0
  ), pw as (
    select (w->>'week')::int wk, w from jsonb_array_elements(fc->'weeks') w
  ), per as (
    select pw.wk, pw.w,
           coalesce((select sum(a.amount) from al a where not a.settled and a.mat_week = pw.wk and a.direction = 'received'), 0) pdc_in,
           coalesce((select sum(a.amount) from al a where not a.settled and a.mat_week = pw.wk and a.direction = 'issued'), 0) pdc_out,
           coalesce((select sum(e.delta) from eff e where e.wk = pw.wk), 0) delta
      from pw
  ), cum as (
    select per.*, sum(per.delta) over (order by per.wk) as cum_delta from per
  )
  select jsonb_agg(jsonb_build_object('week', cum.wk, 'start', cum.w->>'start', 'end', cum.w->>'end',
           'pdc_in', cum.pdc_in, 'pdc_out', cum.pdc_out, 'change', round(cum.delta, 2),
           'forecast_in', (cum.w->>'inflow')::numeric, 'forecast_out', (cum.w->>'outflow')::numeric,
           'forecast_closing', (cum.w->>'closing')::numeric, 'forecast_low', (cum.w->>'low')::numeric,
           'adjusted_closing', round((cum.w->>'closing')::numeric + cum.cum_delta, 2),
           'forecast_below_min', coalesce((cum.w->>'below_min')::boolean, false) or coalesce((cum.w->>'below_zero')::boolean, false),
           'adjusted_below_min', ((cum.w->>'closing')::numeric + cum.cum_delta) < 0
                or (v_min > 0 and ((cum.w->>'closing')::numeric + cum.cum_delta) < v_min)) order by cum.wk),
         (select jsonb_build_object('week', x.wk, 'start', x.w->>'start', 'closing', (x.w->>'closing')::numeric)
            from cum x order by (x.w->>'closing')::numeric, x.wk limit 1),
         (select jsonb_build_object('week', x.wk, 'start', x.w->>'start', 'closing', round((x.w->>'closing')::numeric + x.cum_delta, 2))
            from cum x order by (x.w->>'closing')::numeric + x.cum_delta, x.wk limit 1)
    into v_weeks, v_low_fc, v_low_adj
    from cum;

  select count(*) filter (where settled), coalesce(sum(amount) filter (where settled), 0)
    into v_settled_n, v_settled_a
    from (select c.amount, coalesce(coalesce(i.status, b.status) in ('paid', 'void'), false) settled
            from accounting.pdc_cheques c
            left join accounting.invoices i on i.id = c.invoice_id and i.tenant_id = p_tenant
            left join accounting.bills b on b.id = c.bill_id and b.tenant_id = p_tenant
           where c.tenant_id = p_tenant and c.status in ('held', 'deposited')) s;

  v_sentence := case
    when (select count(*) from accounting.pdc_cheques where tenant_id = p_tenant and status in ('held', 'deposited')) = 0
      then 'No open cheques, so the forecast is unchanged.'
    when v_low_fc is null or v_low_adj is null then 'The forecast could not be compared.'
    when (v_low_fc->>'closing')::numeric = (v_low_adj->>'closing')::numeric
         and (v_low_fc->>'week') = (v_low_adj->>'week') then 'Counting your cheques on their dates does not change the lowest week of the forecast.'
    else format('Counting your cheques on their dates moves the lowest closing balance from %s (week of %s) to %s (week of %s).',
           to_char((v_low_fc->>'closing')::numeric, 'FM999,999,999,990'), to_char((v_low_fc->>'start')::date, 'FMDD Mon'),
           to_char((v_low_adj->>'closing')::numeric, 'FM999,999,999,990'), to_char((v_low_adj->>'start')::date, 'FMDD Mon')) end
    || case when v_settled_n > 0 then format(' %s %s (%s) %s to documents already marked paid, so %s left out.',
         v_settled_n, case when v_settled_n = 1 then 'cheque' else 'cheques' end, to_char(v_settled_a, 'FM999,999,999,990'),
         case when v_settled_n = 1 then 'belongs' else 'belong' end, case when v_settled_n = 1 then 'it is' else 'they are' end) else '' end;

  return jsonb_build_object('start', fc->>'start', 'min_cash', v_min, 'opening_cash', fc->'opening_cash',
    'weeks', coalesce(v_weeks, '[]'::jsonb), 'lowest_forecast', v_low_fc, 'lowest_adjusted', v_low_adj,
    'settled_in_books', jsonb_build_object('count', v_settled_n, 'amount', v_settled_a), 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.pdc_tracker(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_main jsonb; v_cash jsonb;
begin
  perform accounting.pdc_role(p_tenant);
  v_main := analytics.pdc_build(p_tenant, current_date);
  begin
    v_cash := analytics.pdc_forecast_impact(p_tenant, current_date);
  exception when others then
    v_cash := null; -- the cheque list still works if the forecast cannot be built
  end;
  return v_main || jsonb_build_object('cash_impact', v_cash);
end $$;

-- Daily: owners hear once a day about cheques ready to deposit, once per bounced cheque, and once a day about
-- issued cheques that fall due within 3 days.
create or replace function analytics.pdc_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare
  t record; v_n int; v_a numeric; v_first text; n int := 0; b record; v_day text := to_char(current_date, 'YYYY-MM-DD');
  v_cur text;
begin
  for t in
    select distinct c.tenant_id from accounting.pdc_cheques c
     where (c.status in ('held', 'deposited') and c.cheque_date <= current_date + 3)
        or (c.status = 'bounced' and c.resolved_on is null and c.bounced_on >= current_date - 1)
  loop
    begin
      v_cur := coalesce(accounting.base_currency(t.tenant_id), '');

      select count(*), coalesce(sum(c.amount), 0),
             (array_agg(c.party_name || ' ' || c.cheque_number order by c.cheque_date))[1]
        into v_n, v_a, v_first
        from accounting.pdc_cheques c
       where c.tenant_id = t.tenant_id and c.direction = 'received' and c.status = 'held' and c.cheque_date <= current_date;
      if v_n > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               v_n || case when v_n = 1 then ' cheque is ready to deposit' else ' cheques are ready to deposit' end,
               format('%s %s have reached the date on them and are not deposited yet. Oldest: %s.', to_char(v_a, 'FM999,999,999,990'), v_cur, v_first),
               '/dashboard/finance/treasury#pdc', 'pdc:deposit:' || v_day, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;

      for b in
        select c.id, c.party_name, c.cheque_number, c.amount, c.direction, c.bounce_reason from accounting.pdc_cheques c
         where c.tenant_id = t.tenant_id and c.status = 'bounced' and c.resolved_on is null and c.bounced_on >= current_date - 1
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case when b.direction = 'received' then 'Cheque from ' || b.party_name || ' bounced' else 'Your cheque to ' || b.party_name || ' bounced' end,
               format('Cheque %s for %s %s came back%s. Follow up and mark it settled when it is paid another way.', b.cheque_number,
                      to_char(b.amount, 'FM999,999,999,990'), v_cur, case when b.bounce_reason is not null then ' (' || b.bounce_reason || ')' else '' end),
               '/dashboard/finance/treasury#pdc', 'pdc:bounce:' || b.id, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end loop;

      select count(*), coalesce(sum(c.amount), 0), min(c.cheque_date)::text into v_n, v_a, v_first
        from accounting.pdc_cheques c
       where c.tenant_id = t.tenant_id and c.direction = 'issued' and c.status in ('held', 'deposited') and c.cheque_date <= current_date + 3;
      if v_n > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               v_n || case when v_n = 1 then ' cheque you issued is due within 3 days' else ' cheques you issued are due within 3 days' end,
               format('%s %s will leave the bank on cheques dated up to %s. Make sure the account can cover it.', to_char(v_a, 'FM999,999,999,990'), v_cur,
                      to_char(least(current_date + 3, max_d.d), 'FMDD Mon')),
               '/dashboard/finance/treasury#pdc', 'pdc:issued:' || v_day, 'insights'
          from public.tenant_members o
          cross join (select max(c.cheque_date) d from accounting.pdc_cheques c
                       where c.tenant_id = t.tenant_id and c.direction = 'issued' and c.status in ('held', 'deposited') and c.cheque_date <= current_date + 3) max_d
         where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function accounting.pdc_role(uuid), analytics.pdc_build(uuid, date), analytics.pdc_forecast_impact(uuid, date),
  analytics.pdc_notify_all() from public, anon, authenticated;
revoke all on function accounting.pdc_add(uuid, jsonb), accounting.pdc_update(uuid, uuid, text, jsonb), analytics.pdc_tracker(uuid) from public, anon;
grant execute on function accounting.pdc_add(uuid, jsonb), accounting.pdc_update(uuid, uuid, text, jsonb), analytics.pdc_tracker(uuid) to authenticated;

select cron.schedule('pdc-cheques-daily', '18 9 * * *', 'select analytics.pdc_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'pdc-cheques-daily');
