-- 8270 Contract compliance checks.
--
-- A list of things each contract asks us (or them) to keep in place: insurance certificates, licences, data
-- protection terms, audits, reports. Each check has a category, an optional due date and a status:
--   open     not yet checked
--   met      checked and in place (who and when is kept)
--   failed   checked and not in place
--   waived   agreed not to need it (a note is required)
-- An open check past its due date counts as overdue. Reused, not rebuilt: revenue.contracts (070) and
-- revenue.contract_events for the history line. Rules only, no AI.
-- Undo: supabase/rollback/8270_contract_compliance_down.sql

create table if not exists revenue.contract_requirements (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  contract_id uuid not null references revenue.contracts(id) on delete cascade,
  title text not null check (length(btrim(title)) between 1 and 200),
  category text not null default 'other' check (category in ('insurance', 'licence', 'data_protection', 'audit', 'reporting', 'payment', 'other')),
  due_date date,
  status text not null default 'open' check (status in ('open', 'met', 'failed', 'waived')),
  note text check (length(note) <= 1000),
  checked_by uuid references auth.users(id) on delete set null,
  checked_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists contract_requirements_tenant_idx on revenue.contract_requirements (tenant_id, status, due_date);
create index if not exists contract_requirements_contract_idx on revenue.contract_requirements (contract_id);

alter table revenue.contract_requirements enable row level security;
revoke all on revenue.contract_requirements from public, anon, authenticated;
grant select on revenue.contract_requirements to authenticated;
drop policy if exists contract_requirements_read on revenue.contract_requirements;
create policy contract_requirements_read on revenue.contract_requirements for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = contract_requirements.tenant_id and m.user_id = auth.uid()));

-- Every check, newest problems first, with the contract it belongs to.
create or replace function revenue.cc8270_list(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform revenue.require_reader(p_tenant);
  return json_build_object(
    'contracts', coalesce((select json_agg(json_build_object('id', c.id, 'number', c.number, 'title', c.title, 'counterparty', c.counterparty) order by c.number desc)
      from revenue.contracts c where c.tenant_id = p_tenant and c.status not in ('expired', 'terminated')), '[]'::json),
    'items', coalesce((select json_agg(json_build_object(
        'id', q.id, 'contract_id', q.contract_id, 'number', c.number, 'contract_title', c.title, 'counterparty', c.counterparty,
        'title', q.title, 'category', q.category, 'due_date', q.due_date, 'status', q.status, 'note', q.note, 'checked_at', q.checked_at,
        'checked_by', (select coalesce(u.raw_user_meta_data->>'full_name', u.email) from auth.users u where u.id = q.checked_by),
        'overdue', q.status = 'open' and q.due_date is not null and q.due_date < current_date)
      order by (q.status = 'failed') desc, (q.status = 'open' and q.due_date < current_date) desc, q.due_date nulls last, q.created_at)
      from revenue.contract_requirements q join revenue.contracts c on c.id = q.contract_id where q.tenant_id = p_tenant), '[]'::json));
end;
$$;

create or replace function revenue.cc8270_save(p_tenant uuid, p_id uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path to '' as $$
declare
  v_contract uuid := nullif(p_data->>'contract_id', '')::uuid;
  v_cat text := coalesce(nullif(p_data->>'category', ''), 'other');
  v_due date := nullif(p_data->>'due_date', '')::date;
  new_id uuid := p_id;
begin
  perform accounting.require_member(p_tenant);
  if not exists (select 1 from revenue.contracts where id = v_contract and tenant_id = p_tenant) then raise exception 'Contract not found'; end if;
  if length(btrim(coalesce(p_data->>'title', ''))) = 0 then raise exception 'Say what has to be in place'; end if;
  if v_cat not in ('insurance', 'licence', 'data_protection', 'audit', 'reporting', 'payment', 'other') then raise exception 'Choose a kind of check'; end if;
  if p_id is null then
    insert into revenue.contract_requirements (tenant_id, contract_id, title, category, due_date, created_by)
    values (p_tenant, v_contract, left(btrim(p_data->>'title'), 200), v_cat, v_due, auth.uid()) returning id into new_id;
    perform revenue.contract_event(v_contract, 'compliance', 'Compliance check added: ' || btrim(p_data->>'title'));
  else
    update revenue.contract_requirements set title = left(btrim(p_data->>'title'), 200), category = v_cat, due_date = v_due
    where id = p_id and tenant_id = p_tenant and contract_id = v_contract;
    if not found then raise exception 'Check not found'; end if;
  end if;
  return new_id;
end;
$$;

create or replace function revenue.cc8270_set_status(p_tenant uuid, p_id uuid, p_status text, p_note text)
returns void language plpgsql security definer set search_path to '' as $$
declare q revenue.contract_requirements;
begin
  perform accounting.require_member(p_tenant);
  if p_status not in ('open', 'met', 'failed', 'waived') then raise exception 'Choose a status'; end if;
  if p_status = 'waived' and length(btrim(coalesce(p_note, ''))) = 0 then raise exception 'Say why it is not needed'; end if;
  select * into q from revenue.contract_requirements where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Check not found'; end if;
  update revenue.contract_requirements set status = p_status, note = nullif(left(btrim(coalesce(p_note, '')), 1000), ''),
    checked_by = case when p_status = 'open' then null else auth.uid() end,
    checked_at = case when p_status = 'open' then null else now() end
  where id = p_id;
  perform revenue.contract_event(q.contract_id, 'compliance', 'Compliance check "' || q.title || '" marked ' || p_status);
end;
$$;

create or replace function revenue.cc8270_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.require_member(p_tenant);
  delete from revenue.contract_requirements where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Check not found'; end if;
end;
$$;

revoke all on function revenue.cc8270_list(uuid), revenue.cc8270_save(uuid, uuid, jsonb),
  revenue.cc8270_set_status(uuid, uuid, text, text), revenue.cc8270_delete(uuid, uuid) from public, anon;
grant execute on function revenue.cc8270_list(uuid), revenue.cc8270_save(uuid, uuid, jsonb),
  revenue.cc8270_set_status(uuid, uuid, text, text), revenue.cc8270_delete(uuid, uuid) to authenticated;
