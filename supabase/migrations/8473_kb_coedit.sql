-- 8473: Live co-editing for knowledge base pages (several people editing one page at once).
-- The live session itself runs in the browser (Yjs shared document sent over a Supabase Realtime channel).
-- The database adds two things:
--   1. Realtime authorization. Each page has its own PRIVATE channel named  kb:<tenant id>:<page id>.
--      realtime.messages already has row level security switched on and no policies, so private channels
--      refuse everyone until a policy allows them. The policies below let a signed-in user receive and send
--      broadcast and presence messages on a kb: channel only when they may read that page
--      (member of the company, page not in trash, and the page's role limit lets them in: the same rule as
--      docs.kb_readable). Topics that do not start with "kb:" are not touched by these policies.
--   2. docs.kb_save_live: a versioned save. It saves only if the page is still on the version the editor
--      started from, or if the newer version was saved by someone in the same live session (their changes are
--      already in the shared document). Otherwise it returns status 'conflict' with who changed it and the
--      current text, so the screen can say "This page was changed by X: review changes" instead of overwriting.
-- Additive only: two new functions and two policies. Undo: supabase/rollback/8473_kb_coedit_down.sql

-- ---------- may the caller use this realtime topic? ----------

create or replace function docs.kb_live_topic_ok(p_topic text)
returns boolean language plpgsql stable security definer set search_path to '' as $$
declare
  v_parts text[];
  v_tenant uuid;
  v_page uuid;
begin
  if auth.uid() is null or p_topic is null or p_topic !~ '^kb:[0-9a-fA-F-]{36}:[0-9a-fA-F-]{36}$' then
    return false;
  end if;
  v_parts := string_to_array(p_topic, ':');
  v_tenant := v_parts[2]::uuid;
  v_page := v_parts[3]::uuid;
  return exists (
    select 1 from docs.kb_pages p
    where p.id = v_page and p.tenant_id = v_tenant and p.deleted_at is null
      and docs.roles_allow(v_tenant, p.roles)
  );
exception when others then
  return false;
end;
$$;

-- ---------- realtime policies ----------

drop policy if exists kb_live_read on realtime.messages;
create policy kb_live_read on realtime.messages for select to authenticated
  using (
    realtime.topic() like 'kb:%'
    and realtime.messages.extension in ('broadcast', 'presence')
    and docs.kb_live_topic_ok(realtime.topic())
  );

drop policy if exists kb_live_write on realtime.messages;
create policy kb_live_write on realtime.messages for insert to authenticated
  with check (
    realtime.topic() like 'kb:%'
    and realtime.messages.extension in ('broadcast', 'presence')
    and docs.kb_live_topic_ok(realtime.topic())
  );

-- ---------- versioned save ----------

-- p_data is the same shape docs.kb_save takes (title, icon, body_html, parent_id, roles).
-- p_base_version: the version the editor started from (moved forward when a session member saved).
-- p_live: everyone who took part in the live session; a newer version saved by one of them is not a conflict.
-- p_force: true after the person reviewed the other change and chose to save anyway.
create or replace function docs.kb_save_live(p_tenant uuid, p_page uuid, p_data jsonb, p_base_version integer,
  p_live uuid[] default '{}', p_force boolean default false)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_page docs.kb_pages;
  v_by uuid;
  v_res json;
begin
  perform docs.require_editor(p_tenant);
  select * into v_page from docs.kb_pages where id = p_page and tenant_id = p_tenant for update;
  if not found or v_page.deleted_at is not null or not docs.roles_allow(p_tenant, v_page.roles) then
    raise exception 'That page was not found';
  end if;
  v_by := coalesce(v_page.updated_by, v_page.created_by);
  if v_page.version <> coalesce(p_base_version, v_page.version) and not coalesce(p_force, false)
     and not (v_by = any (coalesce(p_live, '{}'))) then
    return json_build_object('status', 'conflict', 'version', v_page.version, 'updated_at', v_page.updated_at,
      'changed_by', coalesce(docs.sop_person(v_by), 'someone'), 'title', v_page.title, 'body_html', v_page.body_html);
  end if;
  -- Hand over to the normal save with the current version, so revisions and checks stay in one place
  v_res := docs.kb_save(p_tenant, p_page, (coalesce(p_data, '{}'::jsonb) - 'version') || jsonb_build_object('version', v_page.version));
  return json_build_object('status', 'saved', 'id', v_res->>'id', 'version', (v_res->>'version')::int, 'updated_at', v_res->>'updated_at');
end;
$$;

-- ---------- access ----------

revoke all on function docs.kb_live_topic_ok(text) from public, anon;
grant execute on function docs.kb_live_topic_ok(text) to authenticated;   -- needed by the realtime policies

revoke all on function docs.kb_save_live(uuid, uuid, jsonb, integer, uuid[], boolean) from public, anon;
grant execute on function docs.kb_save_live(uuid, uuid, jsonb, integer, uuid[], boolean) to authenticated;

notify pgrst, 'reload schema';
