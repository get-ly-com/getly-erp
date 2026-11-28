-- 1652: "Describe it" for workflows (Integrations -> Workflows). Needs 1153 (engine) and 1637 (versions + test run).
-- A person types an automation in plain English; the page turns it into the EXISTING workflow vocabulary
-- (rules by default, or AI only if the company opted in via Settings -> AI) and reads it back in plain English.
-- This migration adds no new engine. It only:
--   1. keeps a record: description -> parsed workflow -> who saved it -> who approved it (core.workflow_nl_requests);
--   2. saves the parsed workflow through the existing core.workflow_save, always switched OFF (a draft; 1637 keeps it as a version);
--   3. lets an owner/admin switch it on only through core.workflow_nl_activate, and only when the latest version has
--      had the 1637 test run. Sensitive ones (webhooks, or a description mentioning payments, payroll, deleting or all
--      customers) need the owner and an explicit confirmation;
--   4. a guard trigger on core.workflows so a described workflow can't be switched on any other way (e.g. the
--      list's "Turn on" button), and is switched off again if its definition is edited after approval (it needs a
--      new test run and approval). Workflows not made from a description are not affected.
-- Additive only. Undo: supabase/rollback/1652_nl_automation_down.sql

create table if not exists core.workflow_nl_requests (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  workflow_id uuid references core.workflows(id) on delete set null,
  description text not null check (length(btrim(description)) between 1 and 1000),
  source text not null check (source in ('rules', 'ai')),
  parsed jsonb not null,
  plain text not null,
  draft_version int,
  sensitive jsonb not null default '[]'::jsonb,
  created_by uuid,
  created_at timestamptz not null default now(),
  approvals jsonb not null default '[]'::jsonb  -- [{by, at, version, sensitive_confirmed}]
);
create index if not exists workflow_nl_requests_tenant_idx on core.workflow_nl_requests (tenant_id, created_at desc);
create index if not exists workflow_nl_requests_wf_idx on core.workflow_nl_requests (workflow_id);
alter table core.workflow_nl_requests enable row level security;
revoke all on core.workflow_nl_requests from public, anon, authenticated;

-- Why a described workflow needs explicit approval. Recomputed on the server from the stored text and the
-- workflow's current actions, so the page can't hide it.
create or replace function core.wf_nl_sensitive(p_description text, p_actions jsonb)
returns jsonb
language sql
immutable
set search_path to ''
as $$
  select coalesce(jsonb_agg(distinct why), '[]'::jsonb) from (
    select 'mentions payments' as why where lower(p_description) ~ '\m(pay|pays|paying|payment|payments|refund|charge|transfer)\M'
    union all select 'mentions payroll' where lower(p_description) ~ '(payroll|\msalar(y|ies)\M|\mwages?\M)'
    union all select 'mentions deleting' where lower(p_description) ~ '\m(delete|remove|erase)\M'
    union all select 'mentions sending to all customers' where lower(p_description) ~ '\m(all|every|each) (of (our|the) )?customers?\M|\mall clients\M'
    union all select 'sends company data to another app' where exists (select 1 from jsonb_array_elements(coalesce(p_actions, '[]'::jsonb)) a where a->>'type' = 'webhook')
  ) s;
$$;
revoke all on function core.wf_nl_sensitive(text, jsonb) from public, anon, authenticated;

-- Guard: described workflows are switched on only by core.workflow_nl_activate, and go off when edited.
create or replace function core.wf_nl_guard()
returns trigger
language plpgsql
security definer
set search_path to ''
as $$
begin
  if not exists (select 1 from core.workflow_nl_requests r where r.workflow_id = new.id) then return new; end if;
  if old.name is distinct from new.name or old.event_type is distinct from new.event_type
     or old.conditions is distinct from new.conditions or old.actions is distinct from new.actions then
    new.is_active := false;  -- changed definition: needs a new test run and approval
    return new;
  end if;
  if new.is_active and not old.is_active and coalesce(current_setting('getly.wf_nl_activate', true), '') <> new.id::text then
    raise exception 'This workflow was made from a description. Turn it on with Approve and turn on, after a test run.' using errcode = '42501';
  end if;
  return new;
end;
$$;
revoke all on function core.wf_nl_guard() from public, anon, authenticated;
create trigger wf_nl_guard before update on core.workflows
  for each row execute function core.wf_nl_guard();

-- Save a parsed description as a draft (off) workflow. The parsed JSON goes through the existing
-- core.workflow_save, so it is held to exactly the same rules as the builder form.
create or replace function core.workflow_nl_save_draft(p_tenant uuid, p_description text, p_source text, p_parsed jsonb, p_plain text, p_not_understood jsonb default '[]'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare v_wf uuid; v_req uuid; v_ver int; v_data jsonb; v_sens jsonb;
begin
  perform core.wf_require_manager(p_tenant);
  if coalesce(btrim(p_description), '') = '' or length(p_description) > 1000 then raise exception 'Describe the workflow in up to 1000 characters'; end if;
  if coalesce(p_source, '') not in ('rules', 'ai') then raise exception 'Unknown source'; end if;
  if jsonb_typeof(p_not_understood) = 'array' and jsonb_array_length(p_not_understood) > 0 then
    raise exception 'Some of the description was not understood. Change it until every part is understood.';
  end if;
  if jsonb_typeof(p_parsed) is distinct from 'object' then raise exception 'Nothing to save'; end if;
  if coalesce(btrim(p_plain), '') = '' then raise exception 'Read the workflow back before saving'; end if;
  v_data := jsonb_build_object('name', left(coalesce(nullif(btrim(p_parsed->>'name'), ''), p_parsed->>'event_type', 'Workflow'), 120),
    'event_type', p_parsed->'event_type', 'conditions', coalesce(p_parsed->'conditions', '[]'::jsonb),
    'actions', coalesce(p_parsed->'actions', '[]'::jsonb), 'is_active', false);
  v_wf := (core.workflow_save(p_tenant, null, v_data)->>'id')::uuid;
  select max(v.version) into v_ver from core.workflow_versions v where v.workflow_id = v_wf;
  v_sens := core.wf_nl_sensitive(p_description, v_data->'actions');
  insert into core.workflow_nl_requests (tenant_id, workflow_id, description, source, parsed, plain, draft_version, sensitive, created_by)
  values (p_tenant, v_wf, btrim(p_description), p_source, v_data, left(p_plain, 2000), v_ver, v_sens, auth.uid())
  returning id into v_req;
  return jsonb_build_object('request_id', v_req, 'workflow_id', v_wf, 'version', v_ver, 'sensitive', v_sens, 'is_active', false);
end;
$$;

-- Approve and switch on. Needs: owner/admin; a test run on the latest version; for sensitive ones, the owner
-- and p_confirm_sensitive = true. The approval is added to the record.
create or replace function core.workflow_nl_activate(p_tenant uuid, p_request uuid, p_confirm_sensitive boolean default false)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare r core.workflow_nl_requests; w core.workflows; v core.workflow_versions; v_sens jsonb;
begin
  perform core.wf_require_manager(p_tenant);
  select * into r from core.workflow_nl_requests where id = p_request and tenant_id = p_tenant for update;
  if not found or r.workflow_id is null then raise exception 'Workflow not found'; end if;
  select * into w from core.workflows where id = r.workflow_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Workflow not found'; end if;
  if w.is_active then raise exception 'It is already on'; end if;
  select * into v from core.workflow_versions x where x.workflow_id = w.id order by x.version desc limit 1;
  if v.id is null or v.tested_at is null then
    raise exception 'Run a test first: switching on needs a test run of the latest version' using errcode = '22023';
  end if;
  v_sens := core.wf_nl_sensitive(r.description, w.actions);
  if jsonb_array_length(v_sens) > 0 then
    if not coalesce(p_confirm_sensitive, false) then
      raise exception 'This workflow needs explicit approval (%)', (select string_agg(x, ', ') from jsonb_array_elements_text(v_sens) x) using errcode = '22023';
    end if;
    if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid() and m.role = 'owner') then
      raise exception 'Only an owner can approve this workflow' using errcode = '42501';
    end if;
  end if;
  perform set_config('getly.wf_nl_activate', w.id::text, true);
  update core.workflows set is_active = true, updated_at = now() where id = w.id;
  perform set_config('getly.wf_nl_activate', '', true);
  update core.workflow_nl_requests
     set approvals = approvals || jsonb_build_array(jsonb_build_object('by', auth.uid(), 'at', now(), 'version', v.version, 'sensitive_confirmed', jsonb_array_length(v_sens) > 0)),
         sensitive = v_sens
   where id = r.id;
  return jsonb_build_object('workflow_id', w.id, 'version', v.version, 'is_active', true);
end;
$$;

-- The record: what was described, what it became, who saved and approved it, and where it stands now.
create or replace function core.workflow_nl_list(p_tenant uuid, p_workflow uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
begin
  perform core.wf_require_manager(p_tenant);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', r.id, 'workflow_id', r.workflow_id, 'description', r.description, 'source', r.source, 'parsed', r.parsed, 'plain', r.plain,
      'draft_version', r.draft_version, 'sensitive', r.sensitive, 'at', r.created_at,
      'by', (select u.email from auth.users u where u.id = r.created_by),
      'approvals', coalesce((select jsonb_agg(a || jsonb_build_object('email', (select u.email from auth.users u where u.id::text = a->>'by')))
                    from jsonb_array_elements(r.approvals) a), '[]'::jsonb),
      'workflow', w.name, 'is_active', w.is_active,
      'latest_version', (select max(x.version) from core.workflow_versions x where x.workflow_id = r.workflow_id),
      'latest_tested', (select x.tested_at is not null from core.workflow_versions x where x.workflow_id = r.workflow_id order by x.version desc limit 1))
      order by r.created_at desc)
    from core.workflow_nl_requests r
    left join core.workflows w on w.id = r.workflow_id
    where r.tenant_id = p_tenant and (p_workflow is null or r.workflow_id = p_workflow)), '[]'::jsonb);
end;
$$;

revoke all on function core.workflow_nl_save_draft(uuid, text, text, jsonb, text, jsonb) from public, anon;
revoke all on function core.workflow_nl_activate(uuid, uuid, boolean) from public, anon;
revoke all on function core.workflow_nl_list(uuid, uuid) from public, anon;
grant execute on function core.workflow_nl_save_draft(uuid, text, text, jsonb, text, jsonb) to authenticated;
grant execute on function core.workflow_nl_activate(uuid, uuid, boolean) to authenticated;
grant execute on function core.workflow_nl_list(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
