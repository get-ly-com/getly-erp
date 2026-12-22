-- 9262 Owners' money for managed properties, and rent reviews.
--
-- A managed property belongs to someone else (the owner, a CRM contact). Rent is already invoiced and posted as income by the rent
-- roll (migration 174), so what goes to the owner is a cost, and what is left over is the company's fee:
--   owner's balance = rent received - fee - costs charged to the owner - paid out
--   payout: Dr 5250 Rent paid to owners / Cr bank.   Undo: the same lines the other way round.
-- Costs charged to the owner are bills the company already paid and posted; charging them lowers the payout and posts nothing itself.
-- Rent counts when the money arrives, never when it is invoiced, and only from the date management starts.
-- Rent reviews: change the rent and end date of a live lease (from the next rent invoice on), and keep the old terms on record.
-- Rollback: supabase/rollback/9262_property_owners_and_rent_reviews_down.sql

set local lock_timeout = '5s';

do $$
declare v_vals text[];
begin
  select array_agg(distinct m[1]) into v_vals from pg_constraint c, regexp_matches(pg_get_constraintdef(c.oid), '([a-z_]{2,})', 'g') m
    where c.conname = 'journal_entries_source_type_check' and c.conrelid = 'accounting.journal_entries'::regclass and m[1] not in ('source_type', 'text', 'any');
  if v_vals is null or not ('tenant_deposit' = any (v_vals)) then raise exception 'The list of entry sources was not read correctly'; end if;
  v_vals := array(select distinct x from unnest(v_vals || array['owner_payout']) x order by x);
  alter table accounting.journal_entries drop constraint journal_entries_source_type_check;
  -- NOT VALID: the list only grows, so rows already there are fine and the table is not scanned under a lock
  execute format('alter table accounting.journal_entries add constraint journal_entries_source_type_check check (source_type = any (%L::text[])) not valid', v_vals);
end $$;

create table if not exists accounting.property_management (
  property_id uuid primary key references accounting.rental_properties(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  owner_contact_id uuid not null references crm.contacts(id) on delete restrict,
  fee_percent numeric not null default 0 check (fee_percent between 0 and 100),
  keep_back numeric not null default 0 check (keep_back >= 0),
  starts_on date not null default current_date,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create index if not exists property_management_tenant_idx on accounting.property_management (tenant_id);
create index if not exists property_management_owner_idx on accounting.property_management (owner_contact_id);
-- The fee over time: rent is charged the fee that applied on the day it arrived
create table if not exists accounting.property_owner_fees (
  property_id uuid not null references accounting.rental_properties(id) on delete cascade,
  from_date date not null, fee_percent numeric not null check (fee_percent between 0 and 100),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  created_by uuid, created_at timestamptz not null default now(),
  primary key (property_id, from_date)
);
create index if not exists property_owner_fees_tenant_idx on accounting.property_owner_fees (tenant_id);
create table if not exists accounting.property_owner_costs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  property_id uuid not null references accounting.rental_properties(id) on delete restrict,
  cost_date date not null, description text not null check (length(btrim(description)) between 1 and 300),
  amount numeric not null check (amount > 0), created_by uuid, created_at timestamptz not null default now()
);
create index if not exists property_owner_costs_idx on accounting.property_owner_costs (property_id, cost_date);
create index if not exists property_owner_costs_tenant_idx on accounting.property_owner_costs (tenant_id);
create table if not exists accounting.property_owner_payouts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  property_id uuid not null references accounting.rental_properties(id) on delete restrict,
  owner_contact_id uuid not null references crm.contacts(id) on delete restrict,
  paid_on date not null, amount numeric not null check (amount > 0), note text check (length(note) <= 300),
  cash_account_id uuid not null references accounting.accounts(id),
  entry_id uuid not null references accounting.journal_entries(id), undo_entry_id uuid references accounting.journal_entries(id),
  created_by uuid, created_at timestamptz not null default now()
);
create index if not exists property_owner_payouts_idx on accounting.property_owner_payouts (property_id, paid_on);
create index if not exists property_owner_payouts_tenant_idx on accounting.property_owner_payouts (tenant_id);
create index if not exists property_owner_payouts_owner_idx on accounting.property_owner_payouts (owner_contact_id);
create table if not exists accounting.rental_rent_reviews (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  lease_id uuid not null references accounting.rental_leases(id) on delete cascade,
  old_rent numeric not null, new_rent numeric not null, old_end date, new_end date, note text check (length(note) <= 500),
  created_by uuid, created_at timestamptz not null default now()
);
create index if not exists rental_rent_reviews_idx on accounting.rental_rent_reviews (lease_id, created_at);
create index if not exists rental_rent_reviews_tenant_idx on accounting.rental_rent_reviews (tenant_id);
do $$
declare t text;
begin
  foreach t in array array['property_management', 'property_owner_fees', 'property_owner_costs', 'property_owner_payouts', 'rental_rent_reviews'] loop
    execute format('alter table accounting.%I enable row level security', t);
    execute format('revoke all on accounting.%I from public, anon, authenticated', t);
  end loop;
end $$;

create or replace function accounting.property_payout_account(p_tenant uuid) returns uuid
language plpgsql security definer set search_path to '' as $$
declare v_id uuid;
begin
  insert into accounting.accounts (tenant_id, code, name, type, is_system, is_cash) values (p_tenant, '5250', 'Rent paid to owners', 'expense', true, false) on conflict (tenant_id, code) do nothing;
  select id into v_id from accounting.accounts where tenant_id = p_tenant and code = '5250' and type = 'expense';
  if v_id is null then raise exception 'Account 5250 is used for something else. It has to be an expense account for rent paid to owners.'; end if;
  return v_id;
end $$;

-- Every line on an owner's statement, oldest first
create or replace function accounting.property_owner_lines(p_property uuid) returns table (on_date date, kind text, detail text, amount numeric, ref uuid, made_at timestamptz)
language sql stable security definer set search_path to '' as $$
  with m as (select * from accounting.property_management where property_id = p_property),
  rent as (
    select p.id, p.payment_date, p.created_at, p.amount, u.name || ', ' || c.name as who,
      coalesce((select f.fee_percent from accounting.property_owner_fees f where f.property_id = p_property and f.from_date <= p.payment_date order by f.from_date desc limit 1), m.fee_percent) as fee from m
    join accounting.rental_units u on u.property_id = m.property_id join accounting.rental_leases l on l.unit_id = u.id join crm.contacts c on c.id = l.contact_id
    join accounting.rental_rent_invoices r on r.lease_id = l.id join accounting.payments p on p.invoice_id = r.invoice_id
    where p.voided_at is null and not coalesce(p.is_write_off, false) and p.payment_date >= m.starts_on)
  select payment_date, 'rent', 'Rent received: ' || who, amount, id, created_at::timestamptz from rent
  union all select payment_date, 'fee', 'Management fee ' || trim_scale(fee) || '%: ' || who, -round(amount * fee / 100, 2), id, created_at::timestamptz + interval '1 millisecond' from rent where fee > 0
  union all select c.cost_date, 'cost', c.description, -c.amount, c.id, c.created_at from accounting.property_owner_costs c where c.property_id = p_property
  union all select o.paid_on, 'payout', 'Paid to owner' || coalesce(': ' || o.note, ''), -o.amount, o.id, o.created_at from accounting.property_owner_payouts o where o.property_id = p_property and o.undo_entry_id is null
$$;

create or replace function accounting.property_owners_overview(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform accounting.require_member(p_tenant);
  return jsonb_build_object('currency', accounting.base_currency(p_tenant),
    'properties', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'address', p.address, 'units', (select count(*) from accounting.rental_units u where u.property_id = p.id), 'managed', m.property_id is not null,
        'owner_id', m.owner_contact_id, 'owner', c.name, 'fee_percent', m.fee_percent, 'keep_back', m.keep_back, 'starts_on', m.starts_on, 'last_paid_on', (select max(o.paid_on) from accounting.property_owner_payouts o where o.property_id = p.id and o.undo_entry_id is null), 'balance', coalesce(b.total, 0), 'to_pay', greatest(coalesce(b.total, 0) - coalesce(m.keep_back, 0), 0),
        'rent_month', coalesce(b.rent_month, 0)) order by p.name)
      from accounting.rental_properties p left join accounting.property_management m on m.property_id = p.id left join crm.contacts c on c.id = m.owner_contact_id
      left join lateral (select sum(x.amount) total, sum(x.amount) filter (where x.kind = 'rent' and x.on_date >= date_trunc('month', current_date)) rent_month from accounting.property_owner_lines(p.id) x) b on m.property_id is not null
      where p.tenant_id = p_tenant and p.kind = 'rental'), '[]'),
    'cash_accounts', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'name', a.code || ' ' || a.name) order by a.code) from accounting.accounts a where a.tenant_id = p_tenant and a.is_cash and a.is_active), '[]'),
    'renewals', coalesce((select jsonb_agg(jsonb_build_object('lease_id', l.id, 'property', p.name, 'unit', u.name, 'tenant', c.name, 'rent', l.rent, 'market_rent', u.market_rent, 'end_date', l.end_date, 'days', l.end_date - current_date) order by l.end_date)
      from accounting.rental_leases l join accounting.rental_units u on u.id = l.unit_id join accounting.rental_properties p on p.id = u.property_id join crm.contacts c on c.id = l.contact_id
      where l.tenant_id = p_tenant and l.status = 'active' and l.end_date <= current_date + 90), '[]'));
end $$;

create or replace function accounting.get_property_owner_statement(p_tenant uuid, p_property uuid, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v_name text; m accounting.property_management; v_open numeric;
begin
  perform accounting.require_member(p_tenant);
  select name into v_name from accounting.rental_properties where id = p_property and tenant_id = p_tenant;
  select * into m from accounting.property_management where property_id = p_property and tenant_id = p_tenant;
  if m.property_id is null then raise exception 'Set the owner of this property first'; end if;
  if p_from is null or p_to is null or p_from > p_to then raise exception 'Choose a start date before the end date'; end if;
  select coalesce(sum(amount), 0) into v_open from accounting.property_owner_lines(p_property) where on_date < p_from;
  return jsonb_build_object('company', (select name from public.tenants where id = p_tenant), 'currency', accounting.base_currency(p_tenant), 'property', v_name, 'owner', (select name from crm.contacts where id = m.owner_contact_id),
    'from', p_from, 'to', p_to, 'opening', v_open, 'keep_back', m.keep_back,
    'lines', coalesce((select jsonb_agg(jsonb_build_object('date', on_date, 'kind', kind, 'detail', detail, 'amount', amount, 'ref', ref) order by on_date, made_at) from accounting.property_owner_lines(p_property) where on_date between p_from and p_to), '[]'),
    'totals', (select jsonb_build_object('rent', coalesce(sum(amount) filter (where kind = 'rent'), 0), 'fee', coalesce(-sum(amount) filter (where kind = 'fee'), 0), 'cost', coalesce(-sum(amount) filter (where kind = 'cost'), 0),
      'payout', coalesce(-sum(amount) filter (where kind = 'payout'), 0), 'closing', v_open + coalesce(sum(amount), 0)) from accounting.property_owner_lines(p_property) where on_date between p_from and p_to));
end $$;

create or replace function accounting.save_property_owner(p_tenant uuid, p_property uuid, p_data jsonb) returns void
language plpgsql security definer set search_path to '' as $$
declare v_owner uuid := nullif(p_data->>'owner_contact_id', '')::uuid; v_fee numeric := coalesce(nullif(p_data->>'fee_percent', '')::numeric, 0); v_start date := coalesce(nullif(p_data->>'starts_on', '')::date, current_date); m accounting.property_management;
  v_paid date; v_from date := nullif(p_data->>'fee_from', '')::date;
begin
  perform accounting.require_manager(p_tenant);
  perform 1 from accounting.rental_properties where id = p_property and tenant_id = p_tenant and kind = 'rental' for update;
  if not found then raise exception 'Property not found'; end if;
  if v_owner is null or not exists (select 1 from crm.contacts where id = v_owner and tenant_id = p_tenant) then raise exception 'Choose the owner from your contacts'; end if;
  if v_fee < 0 or v_fee > 100 then raise exception 'The fee is a percentage between 0 and 100'; end if;
  select * into m from accounting.property_management where property_id = p_property;
  select max(paid_on) into v_paid from accounting.property_owner_payouts where property_id = p_property and undo_entry_id is null;
  if v_paid is null then
    delete from accounting.property_owner_fees where property_id = p_property;
    v_from := v_start;
  else
    -- Past lines are worked out from these terms, so once money has gone to the owner only the future can change
    if (m.starts_on, m.owner_contact_id) is distinct from (v_start, v_owner) then
      raise exception 'The owner has already been paid, so the owner and start date can’t change. For a new owner, add the building as a new property.'; end if;
    if v_fee <> m.fee_percent then
      v_from := coalesce(v_from, greatest(current_date, v_paid + 1));
      if v_from <= v_paid then raise exception 'The owner was paid on %. A new fee can start the day after that at the earliest.', to_char(v_paid, 'FMDD Mon YYYY'); end if;
      delete from accounting.property_owner_fees where property_id = p_property and from_date >= v_from;
    end if;
  end if;
  if v_paid is null or v_fee <> m.fee_percent then
    insert into accounting.property_owner_fees (property_id, from_date, fee_percent, tenant_id, created_by) values (p_property, v_from, v_fee, p_tenant, auth.uid()); end if;
  insert into accounting.property_management as x (property_id, tenant_id, owner_contact_id, fee_percent, keep_back, starts_on)
    values (p_property, p_tenant, v_owner, v_fee, coalesce(round(nullif(p_data->>'keep_back', '')::numeric, 2), 0), v_start)
    on conflict (property_id) do update set owner_contact_id = excluded.owner_contact_id, fee_percent = excluded.fee_percent, keep_back = excluded.keep_back, starts_on = excluded.starts_on, updated_at = now();
end $$;

create or replace function accounting.add_property_owner_cost(p_tenant uuid, p_property uuid, p_date date, p_description text, p_amount numeric) returns uuid
language plpgsql security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform accounting.require_manager(p_tenant);
  if not exists (select 1 from accounting.property_management where property_id = p_property and tenant_id = p_tenant) then raise exception 'Set the owner of this property first'; end if;
  if p_date is null or p_date > current_date + 1 then raise exception 'Choose a date that is not in the future'; end if;
  if btrim(coalesce(p_description, '')) = '' then raise exception 'Say what the cost was for'; end if;
  if p_amount is null or round(p_amount, 2) <= 0 then raise exception 'Enter an amount above zero'; end if;
  insert into accounting.property_owner_costs (tenant_id, property_id, cost_date, description, amount, created_by) values (p_tenant, p_property, p_date, left(btrim(p_description), 300), round(p_amount, 2), auth.uid()) returning id into v_id;
  return v_id;
end $$;

create or replace function accounting.remove_property_owner_cost(p_tenant uuid, p_id uuid) returns void
language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  delete from accounting.property_owner_costs c where c.id = p_id and c.tenant_id = p_tenant
    and not exists (select 1 from accounting.property_owner_payouts o where o.property_id = c.property_id and o.undo_entry_id is null and o.created_at > c.created_at);
  if not found then raise exception 'This cost was already taken off a payout, so it can’t be removed'; end if;
end $$;

create or replace function accounting.pay_property_owner(p_tenant uuid, p_property uuid, p_amount numeric, p_date date, p_cash_account uuid, p_note text default null) returns uuid
language plpgsql security definer set search_path to '' as $$
declare m accounting.property_management; v_amt numeric := round(p_amount, 2); v_can numeric; v_entry uuid; v_id uuid := gen_random_uuid();
begin
  perform accounting.require_manager(p_tenant);
  select * into m from accounting.property_management where property_id = p_property and tenant_id = p_tenant for update;
  if not found then raise exception 'Set the owner of this property first'; end if;
  if v_amt is null or v_amt <= 0 then raise exception 'Enter an amount above zero'; end if;
  if p_date is null or p_date > current_date + 1 then raise exception 'Choose a date that is not in the future'; end if;
  perform accounting.check_cash_account(p_tenant, p_cash_account);
  select greatest(coalesce(sum(amount), 0) - m.keep_back, 0) into v_can from accounting.property_owner_lines(p_property)
    where on_date <= p_date or kind in ('cost', 'payout'); -- rent that came in after the payment date can't be part of it
  if v_amt > v_can then raise exception 'Only % can be paid to this owner on that date', v_can; end if;
  v_entry := accounting.insert_entry(p_tenant, p_date, left('Rent paid to owner ' || (select name from crm.contacts where id = m.owner_contact_id) || ': ' || (select name from accounting.rental_properties where id = p_property), 300),
    'owner_payout', v_id, null, jsonb_build_array(jsonb_build_object('account_id', accounting.property_payout_account(p_tenant), 'debit', v_amt), jsonb_build_object('account_id', p_cash_account, 'credit', v_amt)));
  insert into accounting.property_owner_payouts (id, tenant_id, property_id, owner_contact_id, paid_on, amount, note, cash_account_id, entry_id, created_by)
    values (v_id, p_tenant, p_property, m.owner_contact_id, p_date, v_amt, nullif(left(btrim(coalesce(p_note, '')), 300), ''), p_cash_account, v_entry, auth.uid());
  return v_id;
end $$;

create or replace function accounting.reverse_property_owner_payout(p_tenant uuid, p_id uuid) returns void
language plpgsql security definer set search_path to '' as $$
declare o accounting.property_owner_payouts; v_entry uuid;
begin
  perform accounting.require_manager(p_tenant);
  select * into o from accounting.property_owner_payouts where id = p_id and tenant_id = p_tenant and undo_entry_id is null for update;
  if not found then raise exception 'Payout not found, or already undone'; end if;
  v_entry := accounting.insert_entry(p_tenant, current_date, 'Undo: rent paid to owner', 'owner_payout', o.id, o.entry_id,
    jsonb_build_array(jsonb_build_object('account_id', o.cash_account_id, 'debit', o.amount), jsonb_build_object('account_id', accounting.property_payout_account(p_tenant), 'credit', o.amount)));
  update accounting.property_owner_payouts set undo_entry_id = v_entry where id = o.id;
end $$;

create or replace function accounting.review_rental_lease(p_tenant uuid, p_lease uuid, p_rent numeric, p_end date, p_note text default null) returns void
language plpgsql security definer set search_path to '' as $$
declare l accounting.rental_leases; v_rent numeric := round(p_rent, 2);
begin
  perform accounting.require_manager(p_tenant);
  select * into l from accounting.rental_leases where id = p_lease and tenant_id = p_tenant and status = 'active' for update;
  if not found then raise exception 'Active lease not found'; end if;
  if v_rent is null or v_rent <= 0 then raise exception 'Enter the new rent'; end if;
  if p_end is not null and p_end <= current_date then raise exception 'The new end date has to be in the future'; end if;
  if v_rent = l.rent and p_end is not distinct from l.end_date then raise exception 'Nothing has changed'; end if;
  insert into accounting.rental_rent_reviews (tenant_id, lease_id, old_rent, new_rent, old_end, new_end, note, created_by) values (p_tenant, l.id, l.rent, v_rent, l.end_date, p_end, nullif(left(btrim(coalesce(p_note, '')), 500), ''), auth.uid());
  update accounting.rental_leases set rent = v_rent, end_date = p_end where id = l.id;
end $$;

-- Merging two contacts has to carry their property records along: without this the merge would delete the dropped contact's
-- enquiries, wishes, viewings and collections, and fail on offers and deals.
create or replace function crm.property_move_contact(p_tenant uuid, p_keep uuid, p_drop uuid) returns void
language plpgsql security definer set search_path to '' as $$
begin
  update crm.property_listings set owner_contact_id = p_keep where owner_contact_id = p_drop and tenant_id = p_tenant;
  update crm.property_enquiries set contact_id = p_keep where contact_id = p_drop and tenant_id = p_tenant;
  update crm.property_requirements set contact_id = p_keep where contact_id = p_drop and tenant_id = p_tenant;
  update crm.property_viewings set contact_id = p_keep where contact_id = p_drop and tenant_id = p_tenant;
  update crm.property_offers set contact_id = p_keep where contact_id = p_drop and tenant_id = p_tenant;
  update crm.property_deals set buyer_contact_id = p_keep where buyer_contact_id = p_drop and tenant_id = p_tenant;
  update crm.property_collections set contact_id = p_keep where contact_id = p_drop and tenant_id = p_tenant;
  update accounting.property_management set owner_contact_id = p_keep where owner_contact_id = p_drop and tenant_id = p_tenant;
  update accounting.property_owner_payouts set owner_contact_id = p_keep where owner_contact_id = p_drop and tenant_id = p_tenant;
end $$;
revoke all on function crm.property_move_contact(uuid, uuid, uuid) from public, anon, authenticated;

-- Adds one line to the merge function as it stands today, so later changes to it are kept
do $$
declare v_def text := pg_get_functiondef('crm.merge_contacts(uuid,uuid,uuid)'::regprocedure); v_at constant text := '  DELETE FROM crm.contacts c WHERE c.id = p_drop;';
begin
  if position('crm.property_move_contact' in v_def) > 0 then return; end if;
  if (length(v_def) - length(replace(v_def, v_at, ''))) <> length(v_at) then raise exception 'crm.merge_contacts has changed. Check where the property records should move before applying this.'; end if;
  execute replace(v_def, v_at, '  PERFORM crm.property_move_contact(p_tenant, p_keep, p_drop);' || chr(10) || v_at);
end $$;

revoke all on function accounting.property_payout_account(uuid), accounting.property_owner_lines(uuid) from public, anon, authenticated;
do $$
declare f record;
begin
  for f in select p.oid::regprocedure sig from pg_proc p where p.pronamespace = 'accounting'::regnamespace
    and p.proname in ('property_owners_overview', 'get_property_owner_statement', 'save_property_owner', 'add_property_owner_cost', 'remove_property_owner_cost', 'pay_property_owner', 'reverse_property_owner_payout', 'review_rental_lease') loop
    execute format('revoke all on function %s from public, anon', f.sig);
    execute format('grant execute on function %s to authenticated', f.sig);
  end loop;
end $$;

-- On the free plan these belong to accounting, like the rest of the books (9180)
do $$ begin
  if to_regclass('sysadmin.module_calls') is not null then
    insert into sysadmin.module_calls (schema_name, name, kind, modules)
    select 'accounting', p.proname, 'f', array['accounting', 'finance'] from pg_catalog.pg_proc p where p.pronamespace = 'accounting'::regnamespace
      and p.proname in ('property_owners_overview', 'get_property_owner_statement', 'save_property_owner', 'add_property_owner_cost', 'remove_property_owner_cost', 'pay_property_owner', 'reverse_property_owner_payout', 'review_rental_lease')
    on conflict (schema_name, name, kind) do update set modules = excluded.modules;
  end if;
end $$;
