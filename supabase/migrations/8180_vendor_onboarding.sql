-- 8180 Supplier onboarding checklist.
--
-- A new supplier goes through a short checklist before anyone buys from them: company details, tax number, bank
-- details checked by a second person, contract, insurance, and (when they touch your data) a security review. Each
-- step is ticked by a named person with a date. The supplier is approved only when every required step is done.
-- Bank details must be checked by someone other than the person who started the onboarding (a common fraud route).
-- The checklist can be linked to an existing supplier record (accounting.vendors); it never creates or changes one.
-- Owners, admins and accountants run it (access.base_role); every member of the company can read it.
-- Rules only, no AI. All functions are prefixed vob8180_.

create table if not exists analytics.vob8180_onboarding (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  vendor_id uuid references accounting.vendors(id) on delete set null,
  name text not null check (length(btrim(name)) between 1 and 200),
  contact_email text not null default '' check (length(contact_email) <= 200),
  handles_data boolean not null default false,
  status text not null default 'in_progress' check (status in ('in_progress', 'approved', 'rejected')),
  decision_note text not null default '' check (length(decision_note) <= 1000),
  decided_by uuid, decided_at timestamptz,
  created_by uuid not null, created_at timestamptz not null default now()
);
create index if not exists vob8180_onboarding_idx on analytics.vob8180_onboarding (tenant_id, status, created_at desc);

create table if not exists analytics.vob8180_steps (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  onboarding_id uuid not null references analytics.vob8180_onboarding(id) on delete cascade,
  position int not null,
  step_key text not null,
  label text not null,
  help text not null default '',
  required boolean not null default true,
  done boolean not null default false,
  done_by uuid, done_at timestamptz,
  note text not null default '' check (length(note) <= 1000),
  unique (onboarding_id, step_key)
);
create index if not exists vob8180_steps_idx on analytics.vob8180_steps (tenant_id, onboarding_id);

alter table analytics.vob8180_onboarding enable row level security;
alter table analytics.vob8180_steps enable row level security;
revoke all on analytics.vob8180_onboarding, analytics.vob8180_steps from public, anon, authenticated;
grant select on analytics.vob8180_onboarding, analytics.vob8180_steps to authenticated;

drop policy if exists vob8180_onboarding_read on analytics.vob8180_onboarding;
create policy vob8180_onboarding_read on analytics.vob8180_onboarding for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = vob8180_onboarding.tenant_id and m.user_id = (select auth.uid())));
drop policy if exists vob8180_steps_read on analytics.vob8180_steps;
create policy vob8180_steps_read on analytics.vob8180_steps for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = vob8180_steps.tenant_id and m.user_id = (select auth.uid())));

-- Who may run onboarding. Raises for anyone else.
create or replace function analytics.vob8180_require(p_tenant uuid, p_write boolean)
returns text language plpgsql stable security definer set search_path to '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null then
    raise exception 'You are not a member of this company' using errcode = '42501';
  end if;
  if p_write and r not in ('owner', 'admin', 'accountant') then
    raise exception 'Only owners, admins and accountants can change supplier onboarding' using errcode = '42501';
  end if;
  return r;
end $$;

-- Screen: every onboarding with its steps, plus suppliers to link to
create or replace function analytics.vob8180_view(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare r text := analytics.vob8180_require(p_tenant, false);
begin
  return jsonb_build_object(
    'can_manage', r in ('owner', 'admin', 'accountant'),
    'me', (select auth.uid()),
    'onboardings', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', o.id, 'name', o.name, 'contact_email', o.contact_email, 'handles_data', o.handles_data, 'status', o.status,
        'vendor_id', o.vendor_id, 'vendor_name', v.name, 'decision_note', o.decision_note, 'decided_at', o.decided_at,
        'created_at', o.created_at, 'created_by', o.created_by,
        'created_by_name', (select coalesce(u.raw_user_meta_data->>'full_name', u.email) from auth.users u where u.id = o.created_by),
        'steps', (select coalesce(jsonb_agg(jsonb_build_object(
                    'id', s.id, 'key', s.step_key, 'label', s.label, 'help', s.help, 'required', s.required, 'done', s.done,
                    'done_at', s.done_at, 'note', s.note,
                    'done_by', (select coalesce(u.raw_user_meta_data->>'full_name', u.email) from auth.users u where u.id = s.done_by))
                    order by s.position), '[]'::jsonb)
                  from analytics.vob8180_steps s where s.onboarding_id = o.id)
      ) order by (o.status = 'in_progress') desc, o.created_at desc)
      from (select * from analytics.vob8180_onboarding x where x.tenant_id = p_tenant order by x.created_at desc limit 300) o
      left join accounting.vendors v on v.id = o.vendor_id and v.tenant_id = p_tenant), '[]'::jsonb),
    'suppliers', coalesce((
      select jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name) order by v.name)
      from (select x.id, x.name from accounting.vendors x where x.tenant_id = p_tenant order by x.name limit 1000) v), '[]'::jsonb));
end $$;

-- Start an onboarding with the standard checklist
create or replace function analytics.vob8180_start(p_tenant uuid, p_name text, p_email text, p_handles_data boolean, p_vendor uuid)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid; v_uid uuid := (select auth.uid());
begin
  perform analytics.vob8180_require(p_tenant, true);
  if coalesce(btrim(p_name), '') = '' then
    raise exception 'Give the supplier a name' using errcode = '22023';
  end if;
  if p_vendor is not null and not exists (select 1 from accounting.vendors v where v.id = p_vendor and v.tenant_id = p_tenant) then
    raise exception 'That supplier is not in this company' using errcode = '22023';
  end if;
  insert into analytics.vob8180_onboarding (tenant_id, vendor_id, name, contact_email, handles_data, created_by)
  values (p_tenant, p_vendor, left(btrim(p_name), 200), left(coalesce(btrim(p_email), ''), 200), coalesce(p_handles_data, false), v_uid)
  returning id into v_id;

  insert into analytics.vob8180_steps (tenant_id, onboarding_id, position, step_key, label, help, required)
  select p_tenant, v_id, x.pos, x.k, x.l, x.h, x.req
    from (values
      (1, 'details',   'Company details collected', 'Legal name, address, registration number and a named contact.', true),
      (2, 'tax',       'Tax number checked', 'VAT or tax number matches the legal name, checked on the official register where there is one.', true),
      (3, 'bank',      'Bank details checked by a second person', 'Call the supplier on a number you already had, not one from the email. Must be ticked by someone other than the person who started this.', true),
      (4, 'contract',  'Contract or terms signed', 'Price, payment terms and notice period agreed in writing.', true),
      (5, 'insurance', 'Insurance certificate on file', 'Public liability or professional cover, with its expiry date noted.', false),
      (6, 'security',  'Security review done', 'They will see or hold your customer or staff data, so run a review under Governance, Supplier security.', coalesce(p_handles_data, false))
    ) as x(pos, k, l, h, req);
  return v_id;
end $$;

-- Tick or untick one step
create or replace function analytics.vob8180_tick(p_tenant uuid, p_step uuid, p_done boolean, p_note text)
returns void language plpgsql volatile security definer set search_path to '' as $$
declare s analytics.vob8180_steps; o analytics.vob8180_onboarding; v_uid uuid := (select auth.uid());
begin
  perform analytics.vob8180_require(p_tenant, true);
  select * into s from analytics.vob8180_steps where id = p_step and tenant_id = p_tenant;
  if not found then raise exception 'Step not found' using errcode = 'P0002'; end if;
  select * into o from analytics.vob8180_onboarding where id = s.onboarding_id;
  if o.status <> 'in_progress' then
    raise exception 'This onboarding is already decided' using errcode = '22023';
  end if;
  if coalesce(p_done, false) and s.step_key = 'bank' and o.created_by = v_uid then
    raise exception 'Bank details must be checked by someone other than the person who started this onboarding' using errcode = '42501';
  end if;
  update analytics.vob8180_steps
     set done = coalesce(p_done, false),
         done_by = case when coalesce(p_done, false) then v_uid end,
         done_at = case when coalesce(p_done, false) then now() end,
         note = left(coalesce(p_note, note), 1000)
   where id = p_step;
end $$;

-- Approve (every required step done) or reject, with a note. Optionally link the supplier record.
create or replace function analytics.vob8180_decide(p_tenant uuid, p_id uuid, p_approve boolean, p_note text, p_vendor uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
declare o analytics.vob8180_onboarding; v_left int;
begin
  perform analytics.vob8180_require(p_tenant, true);
  select * into o from analytics.vob8180_onboarding where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Onboarding not found' using errcode = 'P0002'; end if;
  if o.status <> 'in_progress' then raise exception 'This onboarding is already decided' using errcode = '22023'; end if;
  if p_vendor is not null and not exists (select 1 from accounting.vendors v where v.id = p_vendor and v.tenant_id = p_tenant) then
    raise exception 'That supplier is not in this company' using errcode = '22023';
  end if;
  if coalesce(p_approve, false) then
    select count(*) into v_left from analytics.vob8180_steps where onboarding_id = p_id and required and not done;
    if v_left > 0 then
      raise exception '% required step(s) still open', v_left using errcode = '22023';
    end if;
  elsif coalesce(btrim(p_note), '') = '' then
    raise exception 'Say why the supplier was turned down' using errcode = '22023';
  end if;
  update analytics.vob8180_onboarding
     set status = case when p_approve then 'approved' else 'rejected' end,
         decision_note = left(coalesce(btrim(p_note), ''), 1000), decided_by = (select auth.uid()), decided_at = now(),
         vendor_id = coalesce(p_vendor, vendor_id)
   where id = p_id;
end $$;

revoke all on function analytics.vob8180_require(uuid, boolean) from public, anon, authenticated;
revoke all on function analytics.vob8180_view(uuid), analytics.vob8180_start(uuid, text, text, boolean, uuid),
  analytics.vob8180_tick(uuid, uuid, boolean, text), analytics.vob8180_decide(uuid, uuid, boolean, text, uuid) from public, anon;
grant execute on function analytics.vob8180_view(uuid), analytics.vob8180_start(uuid, text, text, boolean, uuid),
  analytics.vob8180_tick(uuid, uuid, boolean, text), analytics.vob8180_decide(uuid, uuid, boolean, text, uuid) to authenticated;
