-- 8340: Document controls, on top of the existing Documents library (docs.documents).
-- Documents already keep versions, tags, search, templates and e-sign. This adds:
--   * check-out / check-in: one person holds a file while they edit it, others see who and since when
--   * expiry dates with a reminder window (licences, certificates, insurance, contracts)
--   * approvals: ask a named teammate to approve the current version; they approve or send it back
--   * retention rules: "keep files tagged X (or in workspace Y) for N years", then list what is past it
--     with a plain Why? line, and let a manager move those to the trash (restorable, never hard-deleted)
-- Rules only, no AI. Members can see; editors (owner, admin, accountant) change things; managers apply retention.
-- Additive only. Undo: supabase/rollback/8340_docs_controls_down.sql

create table if not exists docs.doc_checkouts (
  document_id uuid primary key references docs.documents(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  reason text check (reason is null or length(reason) <= 300),
  due_back date,
  checked_out_at timestamptz not null default now()
);
create index if not exists doc_checkouts_tenant_idx on docs.doc_checkouts (tenant_id);
create index if not exists doc_checkouts_user_idx on docs.doc_checkouts (user_id);

create table if not exists docs.doc_expiry (
  document_id uuid primary key references docs.documents(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  expires_on date not null,
  remind_days integer not null default 30 check (remind_days between 0 and 365),
  note text check (note is null or length(note) <= 300),
  set_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);
create index if not exists doc_expiry_tenant_idx on docs.doc_expiry (tenant_id, expires_on);
create index if not exists doc_expiry_set_by_idx on docs.doc_expiry (set_by);

create table if not exists docs.doc_approvals (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  document_id uuid not null references docs.documents(id) on delete cascade,
  version integer not null,
  requested_by uuid references auth.users(id) on delete set null,
  approver_id uuid not null references auth.users(id) on delete cascade,
  note text check (note is null or length(note) <= 500),
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  decision_note text check (decision_note is null or length(decision_note) <= 500),
  decided_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists doc_approvals_tenant_idx on docs.doc_approvals (tenant_id, status);
create index if not exists doc_approvals_document_idx on docs.doc_approvals (document_id);
create index if not exists doc_approvals_approver_idx on docs.doc_approvals (approver_id);
create index if not exists doc_approvals_requested_by_idx on docs.doc_approvals (requested_by);
create unique index if not exists doc_approvals_one_pending on docs.doc_approvals (document_id, approver_id) where status = 'pending';

create table if not exists docs.doc_retention_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 80),
  match_tag text check (match_tag is null or length(btrim(match_tag)) between 1 and 60),
  workspace_id uuid,
  keep_years integer not null check (keep_years between 1 and 100),
  active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  check (match_tag is not null or workspace_id is not null)
);
create index if not exists doc_retention_rules_tenant_idx on docs.doc_retention_rules (tenant_id);
create index if not exists doc_retention_rules_created_by_idx on docs.doc_retention_rules (created_by);

-- Read and written only through the functions below.
alter table docs.doc_checkouts enable row level security;
alter table docs.doc_expiry enable row level security;
alter table docs.doc_approvals enable row level security;
alter table docs.doc_retention_rules enable row level security;
revoke all on docs.doc_checkouts, docs.doc_expiry, docs.doc_approvals, docs.doc_retention_rules from public, anon, authenticated;

-- ---------- internal helpers ----------

create or replace function docs.ctl_role(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  select m.role into v_role from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid();
  if v_role is null then raise exception 'You are not a member of this company'; end if;
  return v_role;
end;
$$;

create or replace function docs.ctl_editor(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_role text := docs.ctl_role(p_tenant);
begin
  if v_role not in ('owner', 'admin', 'accountant') then raise exception 'Only owners, admins and accountants can change document controls'; end if;
  return v_role;
end;
$$;

-- The live (not trashed) document, if this person may see it
create or replace function docs.ctl_doc(p_tenant uuid, p_document uuid)
returns docs.documents language plpgsql stable security definer set search_path to '' as $$
declare v docs.documents;
begin
  select * into v from docs.documents d where d.id = p_document and d.tenant_id = p_tenant and d.deleted_at is null;
  if not found or not docs.roles_allow(p_tenant, v.roles) then raise exception 'That document was not found'; end if;
  return v;
end;
$$;

create or replace function docs.ctl_person(p_user uuid)
returns text language sql stable security definer set search_path to '' as $$
  select coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), u.email, 'Someone') from auth.users u where u.id = p_user;
$$;

-- Retention: when a file falls due under a rule (null = rule does not apply)
create or replace function docs.ctl_retention_match(p_rule docs.doc_retention_rules, p_doc docs.documents)
returns boolean language sql stable set search_path to '' as $$
  select p_rule.active
    and (p_rule.match_tag is null or lower(p_rule.match_tag) = any (select lower(t) from unnest(coalesce(p_doc.tags, '{}'::text[])) t))
    and (p_rule.workspace_id is null or p_rule.workspace_id = p_doc.workspace_id);
$$;

-- ---------- overview ----------

create or replace function docs.controls_overview(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  v_role text := docs.ctl_role(p_tenant);
begin
  return json_build_object(
    'can_edit', v_role in ('owner', 'admin', 'accountant'),
    'is_manager', v_role in ('owner', 'admin'),
    'me', auth.uid(),
    'checkouts', coalesce((select json_agg(json_build_object(
        'document_id', c.document_id, 'name', d.name, 'user_id', c.user_id, 'person', docs.ctl_person(c.user_id),
        'reason', c.reason, 'due_back', c.due_back, 'checked_out_at', c.checked_out_at,
        'overdue', c.due_back is not null and c.due_back < current_date) order by c.checked_out_at)
      from docs.doc_checkouts c join docs.documents d on d.id = c.document_id
      where c.tenant_id = p_tenant and d.deleted_at is null and docs.roles_allow(p_tenant, d.roles)), '[]'::json),
    'expiry', coalesce((select json_agg(json_build_object(
        'document_id', e.document_id, 'name', d.name, 'expires_on', e.expires_on, 'remind_days', e.remind_days, 'note', e.note,
        'days_left', e.expires_on - current_date,
        'state', case when e.expires_on < current_date then 'expired'
                      when e.expires_on - current_date <= e.remind_days then 'soon' else 'ok' end,
        'why', case when e.expires_on < current_date then 'Expired ' || (current_date - e.expires_on) || ' day(s) ago'
                    when e.expires_on - current_date <= e.remind_days then 'Expires in ' || (e.expires_on - current_date) || ' day(s), inside the ' || e.remind_days || '-day reminder window'
                    else 'Expires in ' || (e.expires_on - current_date) || ' day(s); reminder starts ' || e.remind_days || ' days before' end
      ) order by e.expires_on)
      from docs.doc_expiry e join docs.documents d on d.id = e.document_id
      where e.tenant_id = p_tenant and d.deleted_at is null and docs.roles_allow(p_tenant, d.roles)), '[]'::json),
    'approvals', coalesce((select json_agg(json_build_object(
        'id', a.id, 'document_id', a.document_id, 'name', d.name, 'version', a.version, 'current_version', d.version,
        'status', a.status, 'note', a.note, 'decision_note', a.decision_note, 'decided_at', a.decided_at, 'created_at', a.created_at,
        'approver_id', a.approver_id, 'approver', docs.ctl_person(a.approver_id), 'asked_by', docs.ctl_person(a.requested_by),
        'mine', a.approver_id = auth.uid() and a.status = 'pending') order by (a.status = 'pending') desc, a.created_at desc)
      from docs.doc_approvals a join docs.documents d on d.id = a.document_id
      where a.tenant_id = p_tenant and d.deleted_at is null and docs.roles_allow(p_tenant, d.roles)
        and (a.status = 'pending' or a.created_at > now() - interval '90 days')), '[]'::json),
    'rules', coalesce((select json_agg(json_build_object(
        'id', r.id, 'name', r.name, 'match_tag', r.match_tag, 'workspace_id', r.workspace_id, 'keep_years', r.keep_years, 'active', r.active,
        'due', (select count(*) from docs.documents d where d.tenant_id = p_tenant and d.deleted_at is null
                  and docs.ctl_retention_match(r, d) and d.created_at < now() - make_interval(years => r.keep_years))
      ) order by r.name)
      from docs.doc_retention_rules r where r.tenant_id = p_tenant), '[]'::json),
    'people', coalesce((select json_agg(json_build_object('id', m.user_id, 'name', docs.ctl_person(m.user_id)) order by docs.ctl_person(m.user_id))
      from public.tenant_members m where m.tenant_id = p_tenant), '[]'::json)
  );
end;
$$;

-- ---------- check-out / check-in ----------

create or replace function docs.doc_checkout(p_tenant uuid, p_document uuid, p_reason text default null, p_due date default null)
returns json language plpgsql security definer set search_path to '' as $$
declare v docs.documents; v_holder uuid;
begin
  perform docs.ctl_editor(p_tenant);
  v := docs.ctl_doc(p_tenant, p_document);
  select user_id into v_holder from docs.doc_checkouts where document_id = v.id;
  if v_holder is not null and v_holder <> auth.uid() then
    raise exception '% already has this file checked out', docs.ctl_person(v_holder);
  end if;
  if p_due is not null and p_due < current_date then raise exception 'The return date cannot be in the past'; end if;
  insert into docs.doc_checkouts (document_id, tenant_id, user_id, reason, due_back)
  values (v.id, p_tenant, auth.uid(), nullif(btrim(left(p_reason, 300)), ''), p_due)
  on conflict (document_id) do update set reason = excluded.reason, due_back = excluded.due_back;
  return json_build_object('document_id', v.id, 'name', v.name);
end;
$$;

create or replace function docs.doc_checkin(p_tenant uuid, p_document uuid)
returns text language plpgsql security definer set search_path to '' as $$
declare v_role text := docs.ctl_editor(p_tenant); v_holder uuid;
begin
  select user_id into v_holder from docs.doc_checkouts where document_id = p_document and tenant_id = p_tenant;
  if v_holder is null then raise exception 'That file is not checked out'; end if;
  if v_holder <> auth.uid() and v_role not in ('owner', 'admin') then
    raise exception 'Only % or an owner or admin can check this file back in', docs.ctl_person(v_holder);
  end if;
  delete from docs.doc_checkouts where document_id = p_document and tenant_id = p_tenant;
  return 'checked_in';
end;
$$;

-- ---------- expiry ----------

create or replace function docs.doc_expiry_set(p_tenant uuid, p_document uuid, p_expires date, p_remind integer default 30, p_note text default null)
returns text language plpgsql security definer set search_path to '' as $$
declare v docs.documents;
begin
  perform docs.ctl_editor(p_tenant);
  v := docs.ctl_doc(p_tenant, p_document);
  if p_expires is null then raise exception 'Pick an expiry date'; end if;
  if coalesce(p_remind, 30) not between 0 and 365 then raise exception 'Reminder must be between 0 and 365 days'; end if;
  insert into docs.doc_expiry (document_id, tenant_id, expires_on, remind_days, note, set_by)
  values (v.id, p_tenant, p_expires, coalesce(p_remind, 30), nullif(btrim(left(p_note, 300)), ''), auth.uid())
  on conflict (document_id) do update set expires_on = excluded.expires_on, remind_days = excluded.remind_days,
    note = excluded.note, set_by = excluded.set_by, updated_at = now();
  return 'saved';
end;
$$;

create or replace function docs.doc_expiry_clear(p_tenant uuid, p_document uuid)
returns text language plpgsql security definer set search_path to '' as $$
begin
  perform docs.ctl_editor(p_tenant);
  delete from docs.doc_expiry where document_id = p_document and tenant_id = p_tenant;
  return 'cleared';
end;
$$;

-- ---------- approvals ----------

create or replace function docs.doc_approval_request(p_tenant uuid, p_document uuid, p_approver uuid, p_note text default null)
returns uuid language plpgsql security definer set search_path to '' as $$
declare v docs.documents; v_id uuid;
begin
  perform docs.ctl_editor(p_tenant);
  v := docs.ctl_doc(p_tenant, p_document);
  if not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = p_approver) then
    raise exception 'Pick an approver from your team';
  end if;
  if exists (select 1 from docs.doc_approvals where document_id = v.id and approver_id = p_approver and status = 'pending') then
    raise exception '% already has this file waiting for approval', docs.ctl_person(p_approver);
  end if;
  insert into docs.doc_approvals (tenant_id, document_id, version, requested_by, approver_id, note)
  values (p_tenant, v.id, v.version, auth.uid(), p_approver, nullif(btrim(left(p_note, 500)), ''))
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function docs.doc_approval_decide(p_tenant uuid, p_approval uuid, p_approve boolean, p_note text default null)
returns text language plpgsql security definer set search_path to '' as $$
declare a docs.doc_approvals; v_version integer;
begin
  perform docs.ctl_role(p_tenant);
  select * into a from docs.doc_approvals where id = p_approval and tenant_id = p_tenant for update;
  if not found or a.status <> 'pending' then raise exception 'That approval is no longer waiting'; end if;
  if a.approver_id <> auth.uid() then raise exception 'Only % can decide this approval', docs.ctl_person(a.approver_id); end if;
  select version into v_version from docs.documents where id = a.document_id;
  if v_version is distinct from a.version then
    raise exception 'The file changed since approval was asked (now version %). Ask for a fresh approval', v_version;
  end if;
  if not p_approve and coalesce(btrim(p_note), '') = '' then raise exception 'Say what needs changing when you send it back'; end if;
  update docs.doc_approvals set status = case when p_approve then 'approved' else 'rejected' end,
    decision_note = nullif(btrim(left(p_note, 500)), ''), decided_at = now()
  where id = a.id;
  return case when p_approve then 'approved' else 'rejected' end;
end;
$$;

create or replace function docs.doc_approval_cancel(p_tenant uuid, p_approval uuid)
returns text language plpgsql security definer set search_path to '' as $$
declare v_role text := docs.ctl_editor(p_tenant); a docs.doc_approvals;
begin
  select * into a from docs.doc_approvals where id = p_approval and tenant_id = p_tenant for update;
  if not found or a.status <> 'pending' then raise exception 'That approval is no longer waiting'; end if;
  if a.requested_by is distinct from auth.uid() and v_role not in ('owner', 'admin') then
    raise exception 'Only the person who asked, or an owner or admin, can cancel this';
  end if;
  update docs.doc_approvals set status = 'cancelled', decided_at = now() where id = a.id;
  return 'cancelled';
end;
$$;

-- ---------- retention ----------

create or replace function docs.retention_save(p_tenant uuid, p_rule uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path to '' as $$
declare
  v_id uuid;
  v_name text := btrim(coalesce(p_data->>'name', ''));
  v_tag text := nullif(btrim(coalesce(p_data->>'match_tag', '')), '');
  v_ws uuid := nullif(p_data->>'workspace_id', '')::uuid;
  v_years integer := (p_data->>'keep_years')::integer;
  v_active boolean := coalesce((p_data->>'active')::boolean, true);
begin
  perform docs.ctl_editor(p_tenant);
  if v_name = '' then raise exception 'Give the rule a name'; end if;
  if v_tag is null and v_ws is null then raise exception 'Pick a tag or a workspace for the rule to cover'; end if;
  if v_years is null or v_years not between 1 and 100 then raise exception 'Keep for must be between 1 and 100 years'; end if;
  if p_rule is null then
    insert into docs.doc_retention_rules (tenant_id, name, match_tag, workspace_id, keep_years, active, created_by)
    values (p_tenant, left(v_name, 80), left(v_tag, 60), v_ws, v_years, v_active, auth.uid()) returning id into v_id;
  else
    update docs.doc_retention_rules set name = left(v_name, 80), match_tag = left(v_tag, 60), workspace_id = v_ws,
      keep_years = v_years, active = v_active
    where id = p_rule and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'That rule was not found'; end if;
  end if;
  return v_id;
end;
$$;

create or replace function docs.retention_delete(p_tenant uuid, p_rule uuid)
returns text language plpgsql security definer set search_path to '' as $$
begin
  perform docs.ctl_editor(p_tenant);
  delete from docs.doc_retention_rules where id = p_rule and tenant_id = p_tenant;
  return 'deleted';
end;
$$;

-- Files past a rule, with a Why? line. Checked-out files and files waiting for approval are held back.
create or replace function docs.retention_due(p_tenant uuid, p_rule uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare r docs.doc_retention_rules;
begin
  perform docs.ctl_editor(p_tenant);
  select * into r from docs.doc_retention_rules where id = p_rule and tenant_id = p_tenant;
  if not found then raise exception 'That rule was not found'; end if;
  return coalesce((select json_agg(json_build_object(
      'id', d.id, 'name', d.name, 'created_at', d.created_at,
      'held', exists (select 1 from docs.doc_checkouts c where c.document_id = d.id)
              or exists (select 1 from docs.doc_approvals a where a.document_id = d.id and a.status = 'pending'),
      'why', 'Added ' || to_char(d.created_at, 'DD Mon YYYY') || '; rule "' || r.name || '" keeps files ' || r.keep_years
             || ' year(s), so it was due ' || to_char(d.created_at + make_interval(years => r.keep_years), 'DD Mon YYYY')
    ) order by d.created_at)
    from (select x.* from docs.documents x
          where x.tenant_id = p_tenant and x.deleted_at is null and docs.ctl_retention_match(r, x)
            and x.created_at < now() - make_interval(years => r.keep_years)
          order by x.created_at limit 500) d), '[]'::json);
end;
$$;

-- Moves due files to the trash (they can still be restored from Documents > Trash). Held files are skipped.
create or replace function docs.retention_apply(p_tenant uuid, p_rule uuid)
returns integer language plpgsql security definer set search_path to '' as $$
declare v_role text := docs.ctl_role(p_tenant); r docs.doc_retention_rules; v_count integer;
begin
  if v_role not in ('owner', 'admin') then raise exception 'Only owners and admins can apply a retention rule'; end if;
  select * into r from docs.doc_retention_rules where id = p_rule and tenant_id = p_tenant;
  if not found then raise exception 'That rule was not found'; end if;
  if not r.active then raise exception 'Turn the rule on before applying it'; end if;
  update docs.documents d set deleted_at = now()
  where d.tenant_id = p_tenant and d.deleted_at is null and docs.ctl_retention_match(r, d)
    and d.created_at < now() - make_interval(years => r.keep_years)
    and not exists (select 1 from docs.doc_checkouts c where c.document_id = d.id)
    and not exists (select 1 from docs.doc_approvals a where a.document_id = d.id and a.status = 'pending');
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

revoke all on function docs.ctl_role(uuid), docs.ctl_editor(uuid), docs.ctl_doc(uuid, uuid), docs.ctl_person(uuid),
  docs.ctl_retention_match(docs.doc_retention_rules, docs.documents) from public, anon, authenticated;
revoke all on function docs.controls_overview(uuid), docs.doc_checkout(uuid, uuid, text, date), docs.doc_checkin(uuid, uuid),
  docs.doc_expiry_set(uuid, uuid, date, integer, text), docs.doc_expiry_clear(uuid, uuid),
  docs.doc_approval_request(uuid, uuid, uuid, text), docs.doc_approval_decide(uuid, uuid, boolean, text), docs.doc_approval_cancel(uuid, uuid),
  docs.retention_save(uuid, uuid, jsonb), docs.retention_delete(uuid, uuid), docs.retention_due(uuid, uuid), docs.retention_apply(uuid, uuid)
  from public, anon;
grant execute on function docs.controls_overview(uuid), docs.doc_checkout(uuid, uuid, text, date), docs.doc_checkin(uuid, uuid),
  docs.doc_expiry_set(uuid, uuid, date, integer, text), docs.doc_expiry_clear(uuid, uuid),
  docs.doc_approval_request(uuid, uuid, uuid, text), docs.doc_approval_decide(uuid, uuid, boolean, text), docs.doc_approval_cancel(uuid, uuid),
  docs.retention_save(uuid, uuid, jsonb), docs.retention_delete(uuid, uuid), docs.retention_due(uuid, uuid), docs.retention_apply(uuid, uuid)
  to authenticated;

notify pgrst, 'reload schema';
