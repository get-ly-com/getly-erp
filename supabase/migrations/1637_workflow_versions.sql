-- 1637: Workflow version history and test runs (Integrations -> Workflows).
-- 1. Version history: every change to a workflow's name, trigger, conditions or actions keeps a copy
--    in core.workflow_versions (who, when). A rollback copies an older version back onto the workflow,
--    which itself becomes a new version, so nothing is ever lost.
-- 2. Test run: evaluates a saved workflow against recent real events of its trigger, using the engine's
--    own condition test (core.wf_test) and placeholder filler (core.wf_fill), the same payload the engine
--    builds in core.wf_on_event, and the same recipient query. It performs NO action: no notification,
--    no webhook, no run row, no run counter. The only thing it writes is "tested at" on the workflow's
--    current version row, so the page can warn before switching on an untested workflow.
-- How existing workflows execute is unchanged: core.wf_on_event, workflow_save, workflow_delete and
-- workflows_overview are not touched. The new triggers on core.workflows fire only when name, trigger,
-- conditions or actions change (never on the engine's run counter update), and they swallow their own
-- errors so a save can never fail because of history keeping.
-- Additive only: one table, two triggers, four functions. Undo: supabase/rollback/1637_workflow_versions_down.sql

create table if not exists core.workflow_versions (
  id uuid primary key default gen_random_uuid(),
  workflow_id uuid not null references core.workflows(id) on delete cascade,
  tenant_id uuid not null, -- always the workflow's own tenant (copied by the trigger); rows go when the workflow is deleted
  version int not null check (version > 0),
  name text,
  event_type text not null,
  conditions jsonb not null default '[]'::jsonb,
  actions jsonb not null default '[]'::jsonb,
  is_active boolean not null,
  note text,
  restored_from int,
  created_by uuid,
  created_at timestamptz not null default now(),
  tested_at timestamptz,
  tested_by uuid,
  tested_events int,
  unique (workflow_id, version)
);
create index if not exists workflow_versions_tenant_idx on core.workflow_versions (tenant_id);

-- Read and written only through the functions below.
alter table core.workflow_versions enable row level security;
revoke all on core.workflow_versions from public, anon, authenticated;

-- Trigger: keep a copy of the definition after it is created or changed.
create or replace function core.wf_keep_version()
returns trigger
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_next int;
  v_note text := nullif(current_setting('getly.wf_version_note', true), '');
  v_from int := nullif(current_setting('getly.wf_restored_from', true), '')::int;
begin
  -- A workflow made before this migration has no history yet: keep its old definition as version 1.
  if tg_op = 'UPDATE' and not exists (select 1 from core.workflow_versions v where v.workflow_id = old.id) then
    insert into core.workflow_versions (workflow_id, tenant_id, version, name, event_type, conditions, actions, is_active, note, created_by, created_at)
    values (old.id, old.tenant_id, 1, old.name, old.event_type, old.conditions, old.actions, old.is_active, 'Before version history', old.created_by, coalesce(old.updated_at, old.created_at, now()));
  end if;
  select coalesce(max(v.version), 0) + 1 into v_next from core.workflow_versions v where v.workflow_id = new.id;
  insert into core.workflow_versions (workflow_id, tenant_id, version, name, event_type, conditions, actions, is_active, note, restored_from, created_by)
  values (new.id, new.tenant_id, v_next, new.name, new.event_type, new.conditions, new.actions, new.is_active,
    coalesce(v_note, case when tg_op = 'INSERT' then 'Created' end), v_from, auth.uid());
  return null;
exception when others then
  -- History must never block a save.
  raise warning 'workflow version not kept: %', sqlerrm;
  return null;
end;
$$;
revoke all on function core.wf_keep_version() from public, anon, authenticated;

create trigger wf_keep_version_ins after insert on core.workflows
  for each row execute function core.wf_keep_version();
create trigger wf_keep_version_upd after update of name, event_type, conditions, actions on core.workflows
  for each row
  when (old.name is distinct from new.name or old.event_type is distinct from new.event_type
     or old.conditions is distinct from new.conditions or old.actions is distinct from new.actions)
  execute function core.wf_keep_version();

-- Existing workflows start with their current definition as version 1.
insert into core.workflow_versions (workflow_id, tenant_id, version, name, event_type, conditions, actions, is_active, note, created_by, created_at)
select w.id, w.tenant_id, 1, w.name, w.event_type, w.conditions, w.actions, w.is_active, 'Before version history', w.created_by, coalesce(w.updated_at, w.created_at, now())
from core.workflows w
where not exists (select 1 from core.workflow_versions v where v.workflow_id = w.id);

-- List a workflow's versions, newest first. Unknown id gives an empty list.
create or replace function core.workflow_versions(p_tenant uuid, p_id uuid)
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
      'version', v.version, 'name', v.name, 'event_type', v.event_type, 'conditions', v.conditions, 'actions', v.actions,
      'is_active', v.is_active, 'note', v.note, 'restored_from', v.restored_from, 'at', v.created_at,
      'by', (select u.email from auth.users u where u.id = v.created_by),
      'tested_at', v.tested_at, 'tested_events', v.tested_events,
      'tested_by', (select u.email from auth.users u where u.id = v.tested_by))
      order by v.version desc)
    from core.workflow_versions v
    where v.workflow_id = p_id and v.tenant_id = p_tenant), '[]'::jsonb);
end;
$$;

-- Roll back: copy an older version's name, trigger, conditions and actions onto the workflow.
-- On/off is left as it is. The change itself is kept as a new version.
create or replace function core.workflow_version_restore(p_tenant uuid, p_id uuid, p_version int)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare v core.workflow_versions; w core.workflows; v_new int;
begin
  perform core.wf_require_manager(p_tenant);
  select * into w from core.workflows where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Workflow not found'; end if;
  select * into v from core.workflow_versions where workflow_id = p_id and tenant_id = p_tenant and version = p_version;
  if not found then raise exception 'That version was not found'; end if;
  if w.name is not distinct from v.name and w.event_type = v.event_type and w.conditions = v.conditions and w.actions = v.actions then
    raise exception 'The workflow already matches version %', p_version;
  end if;
  perform set_config('getly.wf_version_note', 'Rolled back to version ' || p_version, true);
  perform set_config('getly.wf_restored_from', p_version::text, true);
  update core.workflows set name = v.name, event_type = v.event_type, conditions = v.conditions, actions = v.actions, updated_at = now()
  where id = p_id and tenant_id = p_tenant;
  perform set_config('getly.wf_version_note', '', true);
  perform set_config('getly.wf_restored_from', '', true);
  select max(x.version) into v_new from core.workflow_versions x where x.workflow_id = p_id;
  return jsonb_build_object('id', p_id, 'version', v_new);
end;
$$;

-- Test run (dry run). Nothing is sent or changed: this only reads events, members and the workflow,
-- and evaluates them with the engine's own core.wf_test / core.wf_fill.
create or replace function core.workflow_test_run(p_tenant uuid, p_id uuid, p_event uuid default null, p_limit int default 5)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  w core.workflows; e core.events; c jsonb; act jsonb; v_payload jsonb; v_steps jsonb; v_acts jsonb; v_results jsonb := '[]'::jsonb;
  v_ok boolean; v_pass boolean; v_n int; v_emails jsonb; v_count int := 0; v_would int := 0;
  v_limit int := least(greatest(coalesce(p_limit, 5), 1), 20);
begin
  perform core.wf_require_manager(p_tenant);
  select * into w from core.workflows where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Workflow not found'; end if;
  if p_event is not null and not exists (select 1 from core.events x where x.id = p_event and x.tenant_id = p_tenant and x.event_type = w.event_type) then
    raise exception 'That record is not one of this workflow''s events';
  end if;

  for e in
    select * from core.events x
    where x.tenant_id = p_tenant and x.event_type = w.event_type and (p_event is null or x.id = p_event)
    order by x.occurred_at desc limit v_limit
  loop
    v_count := v_count + 1;
    -- Exactly the payload core.wf_on_event builds.
    v_payload := coalesce(e.payload, '{}'::jsonb) || jsonb_build_object('event', e.event_type, 'record_id', e.entity_id, 'record_table', e.entity_table, 'at', e.occurred_at);
    v_steps := '[]'::jsonb; v_ok := true;
    for c in select * from jsonb_array_elements(w.conditions) loop
      v_pass := core.wf_test(v_payload, c);
      -- checked = false: the engine stops at the first failed condition, so it would not look at this one.
      v_steps := v_steps || jsonb_build_object('field', c->>'field', 'op', c->>'op', 'value', c->>'value',
        'actual', v_payload #>> string_to_array(coalesce(c->>'field', ''), '.'), 'pass', v_pass, 'checked', v_ok);
      if not v_pass then v_ok := false; end if;
    end loop;

    v_acts := '[]'::jsonb;
    for act in select * from jsonb_array_elements(w.actions) loop
      if act->>'type' = 'notify' then
        -- Same recipients query as the engine.
        select count(*), coalesce(jsonb_agg(u.email order by u.email), '[]'::jsonb) into v_n, v_emails
        from (select distinct m.user_id from public.tenant_members m
              where m.tenant_id = p_tenant and (m.role = any (array(select jsonb_array_elements_text(coalesce(act->'roles', '[]'))))
                 or m.user_id::text in (select jsonb_array_elements_text(coalesce(act->'users', '[]'))))) r
        left join auth.users u on u.id = r.user_id;
        v_acts := v_acts || jsonb_build_object('type', 'notify', 'people', v_n, 'emails', v_emails,
          'title', left(core.wf_fill(act->>'title', v_payload), 200), 'body', left(core.wf_fill(act->>'body', v_payload), 500), 'link', nullif(act->>'link', ''));
      elsif act->>'type' = 'webhook' then
        v_acts := v_acts || jsonb_build_object('type', 'webhook', 'url', act->>'url', 'signed', w.webhook_secret_id is not null);
      end if;
    end loop;

    if v_ok then v_would := v_would + 1; end if;
    v_results := v_results || jsonb_build_object('event_id', e.id, 'at', e.occurred_at, 'record_table', e.entity_table,
      'label', coalesce(e.payload->>'number', e.payload->>'name', e.payload->>'title', e.entity_table),
      'conditions', v_steps, 'would_run', v_ok, 'actions', v_acts);
  end loop;

  -- Remember the test on the current version (the only write).
  if v_count > 0 then
    update core.workflow_versions set tested_at = now(), tested_by = auth.uid(), tested_events = v_count
    where workflow_id = p_id and version = (select max(x.version) from core.workflow_versions x where x.workflow_id = p_id);
  end if;

  return jsonb_build_object(
    'workflow', w.name, 'event_type', w.event_type, 'is_active', w.is_active,
    'checked', v_count, 'would_run', v_would, 'results', v_results,
    'recent', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'at', x.occurred_at,
        'label', coalesce(x.payload->>'number', x.payload->>'name', x.payload->>'title', x.entity_table)) order by x.occurred_at desc)
      from (select * from core.events y where y.tenant_id = p_tenant and y.event_type = w.event_type order by y.occurred_at desc limit 20) x), '[]'::jsonb),
    'nothing_sent', true);
end;
$$;

revoke all on function core.workflow_versions(uuid, uuid) from public, anon;
revoke all on function core.workflow_version_restore(uuid, uuid, int) from public, anon;
revoke all on function core.workflow_test_run(uuid, uuid, uuid, int) from public, anon;
grant execute on function core.workflow_versions(uuid, uuid) to authenticated;
grant execute on function core.workflow_version_restore(uuid, uuid, int) to authenticated;
grant execute on function core.workflow_test_run(uuid, uuid, uuid, int) to authenticated;

notify pgrst, 'reload schema';
