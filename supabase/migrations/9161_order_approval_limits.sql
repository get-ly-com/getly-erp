-- 9161 Approval limits for purchase orders: who approves from which amount, two approvals for big orders, and a signature.
-- With no limits set, one owner or admin approves every order, as before. Limits compare the order total in the company's own currency.
-- Orders made from an already approved purchase request, and call-offs on an active supplier agreement, stay approved: those had
-- their own approval. Only the owner changes the limits, so nobody can remove the limit that stops them.

create table if not exists procure.order_approval_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  min_amount numeric(14,2) not null check (min_amount >= 0),
  approver text not null check (approver in ('manager', 'owner', 'both')),
  needs_signature boolean not null default false,
  unique (tenant_id, min_amount)
);
alter table procure.order_approval_rules enable row level security;
revoke all on procure.order_approval_rules from public, anon, authenticated;
drop trigger if exists audit_row on procure.order_approval_rules;
create trigger audit_row after insert or update or delete on procure.order_approval_rules for each row execute function accounting.audit_row();

-- One row per decision. A new round starts each time the order is sent for approval, so old approvals never carry over.
create table if not exists accounting.purchase_order_approvals (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  order_id uuid not null references accounting.purchase_orders(id) on delete cascade,
  round int not null,
  approved boolean not null,
  member_role text not null,
  note text,
  signed_name text check (length(signed_name) between 2 and 120),
  signature text check (length(signature) <= 300000),
  decided_by uuid not null,
  decided_at timestamptz not null default now(),
  unique (order_id, round, decided_by)
);
create index if not exists idx_po_approvals_tenant on accounting.purchase_order_approvals (tenant_id);
alter table accounting.purchase_order_approvals enable row level security;
revoke all on accounting.purchase_order_approvals from public, anon, authenticated;

alter table accounting.purchase_orders add column if not exists approval_round int not null default 0;

create or replace function accounting.po_approval_round() returns trigger language plpgsql set search_path to '' as $$
begin
  if new.status = 'pending' and (tg_op = 'INSERT' or old.status is distinct from 'pending') then new.approval_round := coalesce(new.approval_round, 0) + 1; end if;
  return new;
end $$;
drop trigger if exists a_approval_round on accounting.purchase_orders;
create trigger a_approval_round before insert or update of status on accounting.purchase_orders for each row execute function accounting.po_approval_round();

-- Whoever raises the order types its exchange rate, so a low rate must not slip under a limit: the higher of that rate and the
-- company's own latest rate counts. Without a rate of the company's own, the highest limit applies.
create or replace function accounting.po_rule(p_order accounting.purchase_orders) returns procure.order_approval_rules
language plpgsql stable security definer set search_path to '' as $$
declare
  v_home text := coalesce((select s.base_currency from accounting.settings s where s.tenant_id = p_order.tenant_id), 'USD');
  v_stored numeric; v_amount numeric := coalesce(p_order.amount, 0); r procure.order_approval_rules;
begin
  if coalesce(p_order.currency, v_home) <> v_home then
    select x.rate into v_stored from accounting.exchange_rates x
      where x.tenant_id = p_order.tenant_id and x.currency = p_order.currency and x.rate_date <= current_date order by x.rate_date desc limit 1;
    v_amount := case when v_stored is not null then round(v_amount * greatest(v_stored, coalesce(p_order.exchange_rate, 0)), 2) end;
  end if;
  select * into r from procure.order_approval_rules q
    where q.tenant_id = p_order.tenant_id and (v_amount is null or q.min_amount <= v_amount) order by q.min_amount desc limit 1;
  return r;
end $$;

-- Who has to approve next: 'manager' (an owner or admin), 'owner', or null when nothing is missing
create or replace function accounting.po_approval_need(p_order accounting.purchase_orders) returns text
language plpgsql stable security definer set search_path to '' as $$
declare v_approver text := coalesce((accounting.po_rule(p_order)).approver, 'manager'); n int; v_owner boolean;
begin
  select count(*), coalesce(bool_or(a.member_role = 'owner'), false) into n, v_owner
    from accounting.purchase_order_approvals a where a.order_id = p_order.id and a.round = p_order.approval_round and a.approved;
  if n = 0 then return case when v_approver = 'owner' then 'owner' else 'manager' end; end if;
  if v_approver = 'manager' then return null; end if;
  if not v_owner then return 'owner'; end if;
  if v_approver = 'owner' or n >= 2 then return null; end if;
  -- Two people have to approve. A company with only one owner or admin can't be asked for a second one.
  return case when exists (select 1 from public.tenant_members m where m.tenant_id = p_order.tenant_id and m.role in ('owner', 'admin')
    and not exists (select 1 from accounting.purchase_order_approvals a where a.order_id = p_order.id and a.round = p_order.approval_round and a.decided_by = m.user_id))
    then 'manager' end;
end $$;

-- Why this person can't approve right now, or null when they can
create or replace function accounting.po_approval_block(p_order accounting.purchase_orders, p_user uuid, p_role text) returns text
language plpgsql stable security definer set search_path to '' as $$
declare v_need text := accounting.po_approval_need(p_order);
begin
  if v_need = 'owner' and p_role is distinct from 'owner' then return 'Only the owner can approve this order'; end if;
  if v_need is not null and exists (select 1 from accounting.purchase_order_approvals a
      where a.order_id = p_order.id and a.round = p_order.approval_round and a.decided_by = p_user) then
    return 'You already approved this order. Someone else has to approve it too';
  end if;
  if p_order.requested_by = p_user and exists (select 1 from public.tenant_members m
      where m.tenant_id = p_order.tenant_id and m.user_id <> p_user and (m.role = 'owner' or (m.role = 'admin' and v_need is distinct from 'owner'))
        and not exists (select 1 from accounting.purchase_order_approvals a where a.order_id = p_order.id and a.round = p_order.approval_round and a.decided_by = m.user_id)) then
    return 'Someone else must approve your own order';
  end if;
  return null;
end $$;

create or replace function accounting.decide_purchase_order_signed(p_tenant uuid, p_order uuid, p_approve boolean, p_note text,
  p_name text default null, p_signature text default null) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare o accounting.purchase_orders; v_role text; v_block text; v_need text; v_name text := nullif(btrim(coalesce(p_name, '')), '');
begin
  v_role := accounting.require_manager(p_tenant);
  if p_approve is null then raise exception 'Choose approve or reject'; end if;
  if length(p_note) > 1000 then raise exception 'Keep the note under 1,000 characters'; end if;
  select * into o from accounting.purchase_orders where id = p_order and tenant_id = p_tenant for update;
  if not found or o.status <> 'pending' then raise exception 'Only pending orders can be decided'; end if;

  if p_approve then
    v_block := accounting.po_approval_block(o, auth.uid(), v_role);
    if v_block is not null then raise exception '%', v_block; end if;
    if coalesce((accounting.po_rule(o)).needs_signature, false) and p_signature is null then
      raise exception 'This order needs a signature. Open it in Purchase orders and choose Approve to sign it.';
    end if;
    if p_signature is not null then
      if v_name is null or length(v_name) not between 2 and 120 then raise exception 'Enter the full name of the person signing'; end if;
      if length(p_signature) > 300000 or p_signature !~ '^data:image/png;base64,[A-Za-z0-9+/]+=*$' then
        raise exception 'That signature can''t be used. Clear it and sign again';
      end if;
    end if;
  end if;

  insert into accounting.purchase_order_approvals (tenant_id, order_id, round, approved, member_role, note, signed_name, signature, decided_by)
    values (p_tenant, o.id, o.approval_round, p_approve, v_role, nullif(btrim(p_note), ''),
      case when p_signature is not null and p_approve then v_name end, case when p_approve then p_signature end, auth.uid())
    on conflict (order_id, round, decided_by) do update set approved = excluded.approved, note = excluded.note, decided_at = now();

  v_need := case when p_approve then accounting.po_approval_need(o) end;
  if v_need is not null then return jsonb_build_object('status', 'pending', 'need', v_need); end if;
  update accounting.purchase_orders set status = case when p_approve then 'approved' else 'rejected' end,
      decided_by = auth.uid(), decided_at = now(), decision_note = nullif(btrim(p_note), '')
    where id = o.id;
  return jsonb_build_object('status', case when p_approve then 'approved' else 'rejected' end, 'need', null);
end $$;

-- The old way in keeps working and follows the same limits
create or replace function accounting.decide_purchase_order(p_tenant uuid, p_order uuid, p_approve boolean, p_note text) returns void
language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.decide_purchase_order_signed(p_tenant, p_order, coalesce(p_approve, false), p_note);
end $$;

create or replace function accounting.order_approval_state(p_tenant uuid, p_order uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare o accounting.purchase_orders; r procure.order_approval_rules; v_role text; v_block text;
begin
  if not accounting.is_member_of(p_tenant) then raise exception 'Not found'; end if;
  select * into o from accounting.purchase_orders where id = p_order and tenant_id = p_tenant;
  if o.id is null then raise exception 'Not found'; end if;
  r := accounting.po_rule(o);
  select m.role into v_role from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid();
  v_block := case when o.status = 'pending' then accounting.po_approval_block(o, auth.uid(), v_role) end;
  return jsonb_build_object('status', o.status, 'approver', coalesce(r.approver, 'manager'), 'from_amount', r.min_amount,
    'needs_signature', coalesce(r.needs_signature, false),
    'need', case when o.status = 'pending' then coalesce(accounting.po_approval_need(o), 'manager') end, 'block', v_block,
    'approvals', coalesce((select jsonb_agg(jsonb_build_object('name', coalesce(a.signed_name, discuss.display_name(p_tenant, a.decided_by)), 'role', a.member_role,
        'approved', a.approved, 'note', a.note, 'signature', a.signature, 'at', a.decided_at) order by a.decided_at)
      from accounting.purchase_order_approvals a where a.order_id = o.id and a.round = o.approval_round), '[]'::jsonb));
end $$;

create or replace function procure.order_limits(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  if not accounting.is_member_of(p_tenant) then raise exception 'Not found'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('min_amount', r.min_amount, 'approver', r.approver, 'needs_signature', r.needs_signature) order by r.min_amount)
    from procure.order_approval_rules r where r.tenant_id = p_tenant), '[]'::jsonb);
end $$;

create or replace function procure.save_order_limits(p_tenant uuid, p_rules jsonb) returns void
language plpgsql security definer set search_path to '' as $$
declare v_role text := accounting.require_manager(p_tenant);
begin
  if jsonb_typeof(p_rules) is distinct from 'array' or jsonb_array_length(p_rules) > 10 then raise exception 'Add up to 10 order limits'; end if;
  if exists (select 1 from jsonb_array_elements(p_rules) r where coalesce(r->>'min_amount', '') !~ '^\d{1,12}(\.\d{1,2})?$'
      or coalesce(r->>'approver', '') not in ('manager', 'owner', 'both') or jsonb_typeof(coalesce(r->'needs_signature', 'false'::jsonb)) <> 'boolean') then
    raise exception 'Each limit needs an amount of zero or more and who approves';
  end if;
  if (select count(*) <> count(distinct (r->>'min_amount')::numeric) from jsonb_array_elements(p_rules) r) then raise exception 'Use each amount once'; end if;
  -- Buying rules saves everything together: unchanged limits are fine from an admin, changed ones are the owner's to make
  if not exists (
    (select r.min_amount, r.approver, r.needs_signature from procure.order_approval_rules r where r.tenant_id = p_tenant
      except select (x->>'min_amount')::numeric, x->>'approver', coalesce((x->>'needs_signature')::boolean, false) from jsonb_array_elements(p_rules) x)
    union all
    (select (x->>'min_amount')::numeric, x->>'approver', coalesce((x->>'needs_signature')::boolean, false) from jsonb_array_elements(p_rules) x
      except select r.min_amount, r.approver, r.needs_signature from procure.order_approval_rules r where r.tenant_id = p_tenant)) then
    return;
  end if;
  if v_role <> 'owner' then raise exception 'Only the owner can change the limits for purchase orders'; end if;
  delete from procure.order_approval_rules where tenant_id = p_tenant;
  insert into procure.order_approval_rules (tenant_id, min_amount, approver, needs_signature)
    select p_tenant, (r->>'min_amount')::numeric, r->>'approver', coalesce((r->>'needs_signature')::boolean, false) from jsonb_array_elements(p_rules) r;
end $$;

revoke all on function accounting.po_approval_round(), accounting.po_rule(accounting.purchase_orders), accounting.po_approval_need(accounting.purchase_orders),
  accounting.po_approval_block(accounting.purchase_orders, uuid, text), accounting.decide_purchase_order_signed(uuid, uuid, boolean, text, text, text),
  accounting.decide_purchase_order(uuid, uuid, boolean, text), accounting.order_approval_state(uuid, uuid), procure.order_limits(uuid),
  procure.save_order_limits(uuid, jsonb) from public, anon, authenticated;
grant execute on function accounting.decide_purchase_order_signed(uuid, uuid, boolean, text, text, text), accounting.decide_purchase_order(uuid, uuid, boolean, text),
  accounting.order_approval_state(uuid, uuid), procure.order_limits(uuid), procure.save_order_limits(uuid, jsonb) to authenticated;
