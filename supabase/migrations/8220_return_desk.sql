-- 8220 Return desk: getting goods back, checking them, and refunding by rule.
--
-- Builds on the customer returns (RMA) flow in revenue.returns / revenue.return_lines (migration 702). Adds:
--   tracking      revenue.return_tracking: each step of the goods coming back (label sent, collected, on the way,
--                 arrived) with carrier and tracking number, so anyone can see where a return is.
--   inspection    revenue.return_inspections: once goods are received, someone checks them (packaging, all parts
--                 there, working, matches what we sold) and records pass / part pass / fail.
--   restocking    revenue.return_policy: an optional restocking fee (percent of the goods value, with a minimum),
--   fee           charged only for the reason groups the company picks (default "Changed mind or fit"), and only
--                 after a free-return window counted from the delivery date. Damaged-on-arrival or wrong-item returns
--                 are never charged unless the company adds those groups. Inspection "part pass" adds the policy's
--                 extra percent for missing parts or packaging. Every fee comes with a plain "why".
--   refund rule   revenue.rd_credit issues the credit note on the invoice for goods value minus the fee (tax comes back
--                 in proportion, same as credit_return in 702). When the policy has automatic refunds on, a "pass"
--                 inspection whose refund is at or under the limit is credited straight away; anything else waits for
--                 a person.
-- Reason groups reuse analytics.ra_reason (5880 returns analyzer) when it is there. Returns analytics, reason analysis
-- (5880) and warranty claims (6100) already exist and are not rebuilt. Rules only, no AI.

create table if not exists revenue.return_policy (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  fee_pct numeric(5,2) not null default 0 check (fee_pct between 0 and 50),
  fee_min numeric(14,2) not null default 0 check (fee_min >= 0),
  fee_groups text[] not null default array['Changed mind or fit'],
  free_days int not null default 14 check (free_days between 0 and 365),
  partial_extra_pct numeric(5,2) not null default 10 check (partial_extra_pct between 0 and 50),
  auto_refund boolean not null default false,
  auto_refund_max numeric(14,2) not null default 0 check (auto_refund_max >= 0),
  updated_at timestamptz not null default now(),
  updated_by uuid
);

create table if not exists revenue.return_tracking (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  return_id uuid not null references revenue.returns(id) on delete cascade,
  step text not null check (step in ('label_sent', 'collected', 'in_transit', 'arrived', 'note')),
  carrier text check (char_length(carrier) <= 80),
  tracking_no text check (char_length(tracking_no) <= 80),
  note text check (char_length(note) <= 300),
  happened_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists return_tracking_return_idx on revenue.return_tracking (tenant_id, return_id, happened_at desc);

create table if not exists revenue.return_inspections (
  return_id uuid primary key references revenue.returns(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  outcome text not null check (outcome in ('pass', 'partial', 'fail')),
  packaging_ok boolean not null default true,
  complete_ok boolean not null default true,
  working_ok boolean not null default true,
  matches_ok boolean not null default true,
  notes text check (char_length(notes) <= 500),
  fee numeric(14,2) not null default 0,
  fee_why text,
  auto_refunded boolean not null default false,
  inspected_by uuid default auth.uid(),
  inspected_at timestamptz not null default now()
);
create index if not exists return_inspections_tenant_idx on revenue.return_inspections (tenant_id);

alter table revenue.return_policy enable row level security;
alter table revenue.return_tracking enable row level security;
alter table revenue.return_inspections enable row level security;
revoke all on revenue.return_policy, revenue.return_tracking, revenue.return_inspections from public, anon, authenticated;
grant select on revenue.return_policy, revenue.return_tracking, revenue.return_inspections to authenticated;

drop policy if exists return_policy_read on revenue.return_policy;
create policy return_policy_read on revenue.return_policy for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = return_policy.tenant_id and m.user_id = auth.uid()));
drop policy if exists return_tracking_read on revenue.return_tracking;
create policy return_tracking_read on revenue.return_tracking for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = return_tracking.tenant_id and m.user_id = auth.uid()));
drop policy if exists return_inspections_read on revenue.return_inspections;
create policy return_inspections_read on revenue.return_inspections for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = return_inspections.tenant_id and m.user_id = auth.uid()));

-- The company's policy, or the defaults when none is saved
create or replace function revenue.rd_policy(p_tenant uuid)
returns revenue.return_policy language plpgsql stable security definer set search_path to '' as $$
declare v revenue.return_policy;
begin
  select * into v from revenue.return_policy where tenant_id = p_tenant;
  if not found then
    v.tenant_id := p_tenant; v.fee_pct := 0; v.fee_min := 0; v.fee_groups := array['Changed mind or fit'];
    v.free_days := 14; v.partial_extra_pct := 10; v.auto_refund := false; v.auto_refund_max := 0;
  end if;
  return v;
end $$;

-- Reason group for a free-text reason (5880 when applied, otherwise "Other")
create or replace function revenue.rd_reason_group(p_reason text)
returns text language plpgsql stable set search_path to '' as $$
declare v text;
begin
  if to_regprocedure('analytics.ra_reason(text)') is null then return 'Other'; end if;
  execute 'select analytics.ra_reason($1)' into v using p_reason;
  return v;
end $$;

-- Restocking fee for one return, with the reason. p_outcome is the inspection outcome (null = not inspected yet).
create or replace function revenue.rd_fee(p_tenant uuid, p_return uuid, p_outcome text default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  p revenue.return_policy := revenue.rd_policy(p_tenant);
  r revenue.returns; v_value numeric; v_grp text; v_delivered date; v_days int; v_pct numeric := 0; v_fee numeric;
  v_why text[] := '{}';
begin
  select * into r from revenue.returns where id = p_return and tenant_id = p_tenant;
  if not found then raise exception 'Not found'; end if;
  select coalesce(sum(quantity * unit_price), 0) into v_value from revenue.return_lines where return_id = r.id;
  select d.delivered_on into v_delivered from revenue.deliveries d where d.id = r.delivery_id;
  v_grp := revenue.rd_reason_group(r.reason);
  v_days := coalesce(r.received_on, r.requested_on) - coalesce(v_delivered, r.requested_on);

  if p.fee_pct > 0 and v_grp = any (p.fee_groups) and v_days > p.free_days then
    v_pct := p.fee_pct;
    v_why := v_why || format('Reason "%s" is charged at %s%% after %s free days; this came back after %s days.',
                             v_grp, p.fee_pct, p.free_days, v_days);
  elsif p.fee_pct > 0 and v_grp = any (p.fee_groups) then
    v_why := v_why || format('Inside the %s-day free return window (%s days), so no restocking fee.', p.free_days, v_days);
  elsif p.fee_pct > 0 then
    v_why := v_why || format('Reason "%s" is not charged under your policy.', v_grp);
  else
    v_why := v_why || 'No restocking fee is set in your return policy.';
  end if;

  if p_outcome = 'partial' and p.partial_extra_pct > 0 then
    v_pct := v_pct + p.partial_extra_pct;
    v_why := v_why || format('Inspection found missing parts or packaging: %s%% added.', p.partial_extra_pct);
  end if;

  v_fee := case when v_pct > 0 then greatest(round(v_value * v_pct / 100, 2), p.fee_min) else 0 end;
  v_fee := least(v_fee, v_value);
  if v_pct > 0 and p.fee_min > 0 and v_fee = p.fee_min then
    v_why := v_why || format('Minimum fee of %s applies.', p.fee_min);
  end if;
  return jsonb_build_object('fee', v_fee, 'value', v_value, 'refund', v_value - v_fee, 'group', v_grp,
                            'days', v_days, 'why', array_to_string(v_why, ' '));
end $$;

-- The desk: every open or recent return with where it is, its inspection and the fee
create or replace function revenue.rd_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare p revenue.return_policy;
begin
  perform accounting.require_member(p_tenant);
  p := revenue.rd_policy(p_tenant);
  return jsonb_build_object(
    'policy', to_jsonb(p) - 'tenant_id' - 'updated_by',
    'returns', coalesce((select jsonb_agg(x order by x.number desc) from (
      select r.number, r.id, revenue.rma_ref(r.number) ref, r.status, r.reason, r.requested_on, r.received_on,
             coalesce(c.name, 'Customer') customer, o.currency,
             revenue.rd_fee(p_tenant, r.id, i.outcome) fee,
             (select to_jsonb(t) - 'tenant_id' from revenue.return_tracking t
               where t.return_id = r.id order by t.happened_at desc limit 1) last_step,
             (select coalesce(jsonb_agg(to_jsonb(t) - 'tenant_id' order by t.happened_at desc), '[]'::jsonb)
                from revenue.return_tracking t where t.return_id = r.id) steps,
             to_jsonb(i) - 'tenant_id' inspection
        from revenue.returns r
        join revenue.orders o on o.id = r.order_id
        left join accounting.customers c on c.id = r.customer_id
        left join revenue.return_inspections i on i.return_id = r.id
       where r.tenant_id = p_tenant
         and (r.status in ('requested', 'received') or r.requested_on > current_date - 60)
         and r.status <> 'cancelled'
       limit 300) x), '[]'::jsonb));
end $$;

-- Add a tracking step
create or replace function revenue.rd_track(p_tenant uuid, p_return uuid, p_data jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_id uuid; v_status text;
begin
  perform accounting.require_member(p_tenant);
  select status into v_status from revenue.returns where id = p_return and tenant_id = p_tenant;
  if not found then raise exception 'Not found'; end if;
  if v_status in ('cancelled', 'credited') then raise exception 'This return is closed'; end if;
  insert into revenue.return_tracking (tenant_id, return_id, step, carrier, tracking_no, note, happened_at)
  values (p_tenant, p_return, coalesce(nullif(p_data->>'step', ''), 'note'),
          nullif(btrim(p_data->>'carrier'), ''), nullif(btrim(p_data->>'tracking_no'), ''), nullif(btrim(p_data->>'note'), ''),
          coalesce(nullif(p_data->>'happened_at', '')::timestamptz, now()))
  returning id into v_id;
  return jsonb_build_object('id', v_id);
end $$;

-- Credit the customer for goods value minus the restocking fee
create or replace function revenue.rd_credit(p_tenant uuid, p_return uuid, p_date date default current_date)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  r revenue.returns; inv accounting.invoices; v_out text; v_fee jsonb; v_net numeric; v_amount numeric; v_credit uuid;
begin
  perform accounting.require_member(p_tenant);
  select * into r from revenue.returns where id = p_return and tenant_id = p_tenant for update;
  if not found then raise exception 'Not found'; end if;
  if r.status <> 'received' then raise exception 'Receive the goods back before you credit them'; end if;
  select outcome into v_out from revenue.return_inspections where return_id = r.id;
  if v_out is null then raise exception 'Inspect the goods before you refund'; end if;
  if v_out = 'fail' then raise exception 'The inspection failed, so no refund is due. Cancel or talk to the customer'; end if;
  select * into inv from accounting.invoices where id = r.invoice_id and tenant_id = p_tenant;
  if not found then raise exception 'The invoice for this delivery is gone'; end if;
  v_fee := revenue.rd_fee(p_tenant, r.id, v_out);
  v_net := (v_fee->>'refund')::numeric;
  if v_net <= 0 then raise exception 'Nothing left to refund after the restocking fee'; end if;
  v_amount := round(case when coalesce(inv.subtotal, 0) = 0 then v_net else inv.amount * v_net / inv.subtotal end, 2);
  v_credit := accounting.create_credit_note(p_tenant, inv.id, coalesce(p_date, current_date), v_amount,
    'Return ' || revenue.rma_ref(r.number) || ': ' || r.reason
    || case when (v_fee->>'fee')::numeric > 0 then ' (less restocking fee ' || (v_fee->>'fee') || ')' else '' end);
  update revenue.returns set status = 'credited', credit_amount = v_amount, credit_note_id = v_credit where id = r.id;
  update revenue.return_inspections set fee = (v_fee->>'fee')::numeric, fee_why = v_fee->>'why' where return_id = r.id;
  return jsonb_build_object('status', 'credited', 'credit_note_id', v_credit, 'amount', v_amount, 'fee', v_fee->'fee');
end $$;

-- Record the inspection; refund straight away when the policy allows it
create or replace function revenue.rd_inspect(p_tenant uuid, p_return uuid, p_data jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  r revenue.returns; p revenue.return_policy := revenue.rd_policy(p_tenant);
  v_out text := p_data->>'outcome'; v_fee jsonb; v_auto boolean := false; v_res jsonb; v_why text;
begin
  perform accounting.require_member(p_tenant);
  if v_out is null or v_out not in ('pass', 'partial', 'fail') then raise exception 'Pick pass, part pass or fail'; end if;
  select * into r from revenue.returns where id = p_return and tenant_id = p_tenant;
  if not found then raise exception 'Not found'; end if;
  if r.status <> 'received' then raise exception 'Receive the goods back before you inspect them'; end if;
  v_fee := revenue.rd_fee(p_tenant, r.id, v_out);
  insert into revenue.return_inspections as t (return_id, tenant_id, outcome, packaging_ok, complete_ok, working_ok, matches_ok,
                                         notes, fee, fee_why, inspected_by, inspected_at)
  values (r.id, p_tenant, v_out, coalesce((p_data->>'packaging_ok')::boolean, true), coalesce((p_data->>'complete_ok')::boolean, true),
          coalesce((p_data->>'working_ok')::boolean, true), coalesce((p_data->>'matches_ok')::boolean, true),
          nullif(btrim(p_data->>'notes'), ''), (v_fee->>'fee')::numeric, v_fee->>'why', auth.uid(), now())
  on conflict (return_id) do update set outcome = excluded.outcome, packaging_ok = excluded.packaging_ok,
    complete_ok = excluded.complete_ok, working_ok = excluded.working_ok, matches_ok = excluded.matches_ok,
    notes = excluded.notes, fee = excluded.fee, fee_why = excluded.fee_why, inspected_by = excluded.inspected_by,
    inspected_at = excluded.inspected_at;

  if v_out <> 'pass' then
    v_why := 'Not refunded automatically: only a full pass is.';
  elsif not p.auto_refund then
    v_why := 'Automatic refunds are off in your return policy.';
  elsif (v_fee->>'refund')::numeric > p.auto_refund_max then
    v_why := format('Refund %s is over your automatic limit of %s.', v_fee->>'refund', p.auto_refund_max);
  else
    v_res := revenue.rd_credit(p_tenant, r.id, current_date);
    update revenue.return_inspections set auto_refunded = true where return_id = r.id;
    v_auto := true;
    v_why := format('Passed and refund %s is within your automatic limit of %s.', v_fee->>'refund', p.auto_refund_max);
  end if;
  return jsonb_build_object('outcome', v_out, 'fee', v_fee, 'auto_refunded', v_auto, 'why', v_why, 'credit', v_res);
end $$;

-- Save the policy (owners and admins)
create or replace function revenue.rd_policy_save(p_tenant uuid, p_data jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_groups text[];
begin
  perform accounting.require_member(p_tenant);
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid()
                 and m.role in ('owner', 'admin')) then
    raise exception 'Only owners and admins can change the return policy';
  end if;
  select coalesce(array_agg(g), '{}') into v_groups
    from jsonb_array_elements_text(coalesce(p_data->'fee_groups', '[]'::jsonb)) g
   where g in ('Changed mind or fit', 'Wrong item', 'Damaged or faulty', 'Not as described', 'Late or missing',
               'Billing or price error', 'No reason given', 'Other');
  insert into revenue.return_policy as t (tenant_id, fee_pct, fee_min, fee_groups, free_days, partial_extra_pct,
                                          auto_refund, auto_refund_max, updated_at, updated_by)
  values (p_tenant, coalesce((p_data->>'fee_pct')::numeric, 0), coalesce((p_data->>'fee_min')::numeric, 0), v_groups,
          coalesce((p_data->>'free_days')::int, 14), coalesce((p_data->>'partial_extra_pct')::numeric, 10),
          coalesce((p_data->>'auto_refund')::boolean, false), coalesce((p_data->>'auto_refund_max')::numeric, 0), now(), auth.uid())
  on conflict (tenant_id) do update set fee_pct = excluded.fee_pct, fee_min = excluded.fee_min, fee_groups = excluded.fee_groups,
    free_days = excluded.free_days, partial_extra_pct = excluded.partial_extra_pct, auto_refund = excluded.auto_refund,
    auto_refund_max = excluded.auto_refund_max, updated_at = now(), updated_by = auth.uid();
  return jsonb_build_object('saved', true);
end $$;

revoke all on function revenue.rd_policy(uuid), revenue.rd_reason_group(text), revenue.rd_fee(uuid, uuid, text)
  from public, anon, authenticated;
revoke all on function revenue.rd_list(uuid), revenue.rd_track(uuid, uuid, jsonb), revenue.rd_credit(uuid, uuid, date),
  revenue.rd_inspect(uuid, uuid, jsonb), revenue.rd_policy_save(uuid, jsonb) from public, anon;
grant execute on function revenue.rd_list(uuid), revenue.rd_track(uuid, uuid, jsonb), revenue.rd_credit(uuid, uuid, date),
  revenue.rd_inspect(uuid, uuid, jsonb), revenue.rd_policy_save(uuid, jsonb) to authenticated;
