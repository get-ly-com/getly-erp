-- 3000: AI model routing + knowledge search.
-- Builds on Settings → AI (migration 928: core.ai_settings, core.ai_prices, core.ai_usage, core.ai_begin / ai_record).
--
-- 1. Model routing. A catalog of models with what each can do (core.ai_models), the AI features Get-ly has
--    (core.ai_features, each with a default task type), and a per-company policy: which ways of reaching a model
--    are allowed, a "keep data inside" switch, an optional self-hosted endpoint (stored only: Get-ly cannot call
--    one yet), and per-feature task type / model. core.ai_route(p_tenant, p_feature) picks the model or refuses.
--    AI off → route 'rules'. Nothing set → same as before: claude-haiku-5-5. Get-ly AI always uses claude-haiku-5-5.
--    Prices come from core.ai_prices; two Anthropic models the code already supports are priced here so a company
--    using its own key can choose them for a feature (Anthropic list prices; Get-ly AI never uses them).
-- 2. Knowledge search over the company's own knowledge base pages, files (name, tags and read text), contracts
--    and CRM activity notes, with Postgres full text + pg_trgm (similar titles). Runs as the caller, so every
--    existing row rule (roles on pages and files, Access Brain module and owner rules) applies unchanged.
--    No vector search: pgvector is not installed.
-- Additive only: four new tables, two new price rows, new functions. Undo: supabase/rollback/3000_ai_model_routing_knowledge_search_down.sql

-- ---------------------------------------------------------------- catalog
create table if not exists core.ai_models (
  model text primary key check (model ~ '^[a-z0-9][a-z0-9.-]{1,60}$'),
  provider text not null check (provider in ('anthropic')),
  label text not null,
  tasks text[] not null check (tasks <@ array['reasoning', 'fast', 'vision', 'speech', 'code']::text[]),
  connected boolean not null default true,
  note text,
  sort integer not null default 0
);

insert into core.ai_models (model, provider, label, tasks, connected, note, sort) values
  ('claude-haiku-5-5', 'anthropic', 'Claude Haiku 5.5', array['fast', 'reasoning', 'vision', 'code'], true,
   'The default. The only model Get-ly AI uses.', 1),
  ('claude-sonnet-5-5', 'anthropic', 'Claude Sonnet 5.5', array['reasoning', 'fast', 'vision', 'code'], true,
   'Only with your own Anthropic key.', 2),
  ('claude-opus-5-5', 'anthropic', 'Claude Opus 5.5', array['reasoning', 'vision', 'code'], true,
   'Only with your own Anthropic key.', 3)
on conflict (model) do nothing;

-- Anthropic list prices per million tokens (Haiku 5.5 is already priced by 928). Used to meter own-key calls
-- against the monthly limit; Get-ly AI is locked to Haiku, so the markup here is never charged.
insert into core.ai_prices (model, input_per_mtok, output_per_mtok, markup) values
  ('claude-sonnet-5-5', 2.00, 10.00, 3),
  ('claude-opus-5-5', 4.00, 20.00, 3)
on conflict (model) do nothing;

create table if not exists core.ai_features (
  feature text primary key check (feature ~ '^[a-z_]{2,40}$'),
  label text not null,
  default_task text not null check (default_task in ('reasoning', 'fast', 'vision', 'speech', 'code')),
  sort integer not null default 0
);

insert into core.ai_features (feature, label, default_task, sort) values
  ('marketing_copy', 'Marketing: writing suggestions', 'fast', 1),
  ('marketing_assistant', 'Marketing: segment and journey assistant', 'reasoning', 2),
  ('meeting_notes', 'Meetings: notes and actions from a transcript', 'fast', 3),
  ('lead_scoring', 'Discovery: lead scoring', 'fast', 4),
  ('bank_matching', 'Banking: smart matching', 'fast', 5),
  ('receipt_reading', 'Spend: reading receipt photos', 'vision', 6),
  ('command_box', 'Command box: plan from a sentence', 'fast', 7),
  ('board_commentary', 'Accounting: board pack commentary', 'reasoning', 8),
  ('role_drafting', 'Access: drafting a role from a description', 'reasoning', 9)
on conflict (feature) do nothing;

-- ---------------------------------------------------------------- per-company policy
create table if not exists core.ai_route_policy (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  allowed_channels text[] not null default array['getly', 'own_key']::text[]
    check (allowed_channels <@ array['getly', 'own_key']::text[]),
  local_only boolean not null default false,
  self_hosted_url text check (self_hosted_url is null or (self_hosted_url ~ '^https://[^\s]+$' and length(self_hosted_url) <= 300)),
  self_hosted_model text check (self_hosted_model is null or length(self_hosted_model) between 1 and 100),
  updated_by uuid,
  updated_at timestamptz not null default now()
);

create table if not exists core.ai_feature_routes (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  feature text not null references core.ai_features(feature) on delete cascade,
  task text not null check (task in ('reasoning', 'fast', 'vision', 'speech', 'code')),
  model text references core.ai_models(model) on delete set null,
  updated_by uuid,
  updated_at timestamptz not null default now(),
  primary key (tenant_id, feature)
);

-- Read and written only through the functions below.
alter table core.ai_models enable row level security;
alter table core.ai_features enable row level security;
alter table core.ai_route_policy enable row level security;
alter table core.ai_feature_routes enable row level security;
revoke all on core.ai_models, core.ai_features, core.ai_route_policy, core.ai_feature_routes from public, anon, authenticated;

-- ---------------------------------------------------------------- the router
-- Internal: no membership check (callers check). Rules, in order:
--   AI off → rules. "Keep data inside" on → rules (a self-hosted endpoint can't be called yet).
--   The company's AI mode (Get-ly AI / own key) not in its allowed list → refused.
--   Get-ly AI → claude-haiku-5-5, if it can do the task. Own key → the model chosen for the feature, else Haiku,
--   else the cheapest connected, priced model that can do the task. None → refused (e.g. speech).
create or replace function core.ai_pick(p_tenant uuid, p_feature text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  s core.ai_settings; pol core.ai_route_policy; fr core.ai_feature_routes; f core.ai_features;
  v_task text; v_mode text; v_model text; v_note text; v_fits boolean;
  pr core.ai_prices;
begin
  select * into f from core.ai_features where feature = p_feature;
  select * into fr from core.ai_feature_routes where tenant_id = p_tenant and feature = p_feature;
  v_task := coalesce(fr.task, f.default_task, 'fast');
  select * into s from core.ai_settings where tenant_id = p_tenant;
  v_mode := coalesce(s.mode, 'off');
  if v_mode = 'off' then
    return jsonb_build_object('allowed', false, 'route', 'rules', 'reason', 'off', 'task', v_task);
  end if;
  select * into pol from core.ai_route_policy where tenant_id = p_tenant;
  if coalesce(pol.local_only, false) then
    return jsonb_build_object('allowed', false, 'route', 'rules', 'reason', 'local_only', 'task', v_task,
      'self_hosted', pol.self_hosted_url is not null);
  end if;
  if not (v_mode = any (coalesce(pol.allowed_channels, array['getly', 'own_key']::text[]))) then
    return jsonb_build_object('allowed', false, 'route', 'rules', 'reason', 'channel_blocked', 'task', v_task, 'mode', v_mode);
  end if;

  if v_mode = 'getly' then
    select v_task = any (m.tasks) into v_fits from core.ai_models m where m.model = 'claude-haiku-5-5' and m.connected;
    if coalesce(v_fits, false) then
      v_model := 'claude-haiku-5-5';
      if fr.model is not null and fr.model <> v_model then
        v_note := 'Get-ly AI always uses claude-haiku-5-5. The model chosen for this feature is used only with your own key.';
      end if;
    end if;
  else
    if fr.model is not null then
      select m.model into v_model from core.ai_models m join core.ai_prices p on p.model = m.model
        where m.model = fr.model and m.connected and v_task = any (m.tasks);
      if v_model is null then
        return jsonb_build_object('allowed', false, 'route', 'rules', 'reason', 'model_unfit', 'task', v_task, 'model', fr.model);
      end if;
    else
      select m.model into v_model from core.ai_models m join core.ai_prices p on p.model = m.model
        where m.connected and v_task = any (m.tasks)
        order by (m.model = 'claude-haiku-5-5') desc, p.input_per_mtok + p.output_per_mtok, m.sort
        limit 1;
    end if;
  end if;

  if v_model is null then
    return jsonb_build_object('allowed', false, 'route', 'rules', 'reason', 'no_model', 'task', v_task);
  end if;
  select * into pr from core.ai_prices where model = v_model;
  return jsonb_build_object('allowed', true, 'route', v_mode, 'model', v_model, 'task', v_task,
    'privacy', case v_mode when 'getly' then 'external' else 'own_key' end,
    'price', jsonb_build_object('input', pr.input_per_mtok * case when v_mode = 'getly' then pr.markup else 1 end,
                                'output', pr.output_per_mtok * case when v_mode = 'getly' then pr.markup else 1 end),
    'note', v_note);
end $$;

-- What aiFor asks before every model call (after core.ai_begin has checked the switch, card and limit).
create or replace function core.ai_route(p_tenant uuid, p_feature text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := core.ai_member_role(p_tenant);
begin
  if p_feature is null or p_feature !~ '^[a-z_]{2,40}$' then raise exception 'Bad feature name'; end if;
  return core.ai_pick(p_tenant, p_feature) || jsonb_build_object('can_manage', v_role in ('owner', 'admin'));
end $$;

-- Everything the Model routing section shows.
create or replace function core.ai_routing_status(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := core.ai_member_role(p_tenant); pol core.ai_route_policy; s core.ai_settings; manage boolean;
begin
  manage := v_role in ('owner', 'admin');
  select * into pol from core.ai_route_policy where tenant_id = p_tenant;
  select * into s from core.ai_settings where tenant_id = p_tenant;
  return jsonb_build_object(
    'can_manage', manage,
    'mode', coalesce(s.mode, 'off'),
    'policy', jsonb_build_object(
      'allowed_channels', to_jsonb(coalesce(pol.allowed_channels, array['getly', 'own_key']::text[])),
      'local_only', coalesce(pol.local_only, false),
      'self_hosted_url', case when manage then pol.self_hosted_url end,
      'self_hosted_model', case when manage then pol.self_hosted_model end,
      'self_hosted_set', pol.self_hosted_url is not null,
      'updated_at', pol.updated_at),
    'models', coalesce((select jsonb_agg(jsonb_build_object(
        'model', m.model, 'label', m.label, 'provider', m.provider, 'tasks', to_jsonb(m.tasks), 'connected', m.connected,
        'note', m.note, 'priced', p.model is not null, 'input', p.input_per_mtok, 'output', p.output_per_mtok,
        'getly_input', case when m.model = 'claude-haiku-5-5' then p.input_per_mtok * p.markup end,
        'getly_output', case when m.model = 'claude-haiku-5-5' then p.output_per_mtok * p.markup end) order by m.sort)
      from core.ai_models m left join core.ai_prices p on p.model = m.model), '[]'::jsonb),
    'features', coalesce((select jsonb_agg(jsonb_build_object(
        'feature', f.feature, 'label', f.label, 'default_task', f.default_task,
        'task', coalesce(r.task, f.default_task), 'model', r.model, 'custom', r.feature is not null,
        'route', core.ai_pick(p_tenant, f.feature)) order by f.sort)
      from core.ai_features f left join core.ai_feature_routes r on r.tenant_id = p_tenant and r.feature = f.feature), '[]'::jsonb));
end $$;

-- Owner/admin: allowed ways of reaching a model, keep-data-inside switch, self-hosted endpoint (stored only).
create or replace function core.ai_routing_save(p_tenant uuid, p_data jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  v_role text := core.ai_member_role(p_tenant);
  v_channels text[]; v_local boolean; v_url text; v_model text;
begin
  if v_role not in ('owner', 'admin') then raise exception 'Only the owner or an admin can change AI settings' using errcode = '42501'; end if;
  if p_data is null or jsonb_typeof(p_data) <> 'object' then raise exception 'Nothing to save'; end if;
  if jsonb_typeof(p_data->'allowed_channels') is distinct from 'array' then raise exception 'Choose which ways of reaching a model are allowed'; end if;
  select coalesce(array_agg(distinct c), '{}'::text[]) into v_channels from jsonb_array_elements_text(p_data->'allowed_channels') c;
  if not (v_channels <@ array['getly', 'own_key']::text[]) then raise exception 'Allowed ways are Get-ly AI and your own key'; end if;
  v_local := coalesce((p_data->>'local_only')::boolean, false);
  v_url := nullif(btrim(coalesce(p_data->>'self_hosted_url', '')), '');
  v_model := nullif(btrim(coalesce(p_data->>'self_hosted_model', '')), '');
  if v_url is not null and (v_url !~ '^https://[^\s]+$' or length(v_url) > 300) then
    raise exception 'The endpoint must be an https:// address (up to 300 characters)';
  end if;
  if v_model is not null and length(v_model) > 100 then raise exception 'The model name is too long'; end if;
  insert into core.ai_route_policy (tenant_id, allowed_channels, local_only, self_hosted_url, self_hosted_model, updated_by, updated_at)
  values (p_tenant, v_channels, v_local, v_url, v_model, (select auth.uid()), now())
  on conflict (tenant_id) do update set allowed_channels = excluded.allowed_channels, local_only = excluded.local_only,
    self_hosted_url = excluded.self_hosted_url, self_hosted_model = excluded.self_hosted_model,
    updated_by = excluded.updated_by, updated_at = now();
  return jsonb_build_object('success', true);
end $$;

-- Owner/admin: task type and (optional) model for one feature. p_task null resets the feature to its default.
create or replace function core.ai_routing_set_feature(p_tenant uuid, p_feature text, p_task text, p_model text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_role text := core.ai_member_role(p_tenant); v_ok boolean;
begin
  if v_role not in ('owner', 'admin') then raise exception 'Only the owner or an admin can change AI settings' using errcode = '42501'; end if;
  if not exists (select 1 from core.ai_features where feature = p_feature) then raise exception 'Unknown feature'; end if;
  if p_task is null then
    delete from core.ai_feature_routes where tenant_id = p_tenant and feature = p_feature;
    return jsonb_build_object('success', true, 'reset', true);
  end if;
  if p_task not in ('reasoning', 'fast', 'vision', 'speech', 'code') then raise exception 'Choose a task type'; end if;
  p_model := nullif(btrim(coalesce(p_model, '')), '');
  if p_model is not null then
    select m.connected and p.model is not null and p_task = any (m.tasks) into v_ok
      from core.ai_models m left join core.ai_prices p on p.model = m.model where m.model = p_model;
    if v_ok is null then raise exception 'Unknown model'; end if;
    if not v_ok then raise exception 'That model can''t do this kind of task, or isn''t connected'; end if;
  end if;
  insert into core.ai_feature_routes (tenant_id, feature, task, model, updated_by, updated_at)
  values (p_tenant, p_feature, p_task, p_model, (select auth.uid()), now())
  on conflict (tenant_id, feature) do update set task = excluded.task, model = excluded.model,
    updated_by = excluded.updated_by, updated_at = now();
  return jsonb_build_object('success', true);
end $$;

revoke all on function core.ai_pick(uuid, text) from public, anon, authenticated;
revoke all on function core.ai_route(uuid, text), core.ai_routing_status(uuid), core.ai_routing_save(uuid, jsonb),
  core.ai_routing_set_feature(uuid, text, text, text) from public, anon;
grant execute on function core.ai_route(uuid, text), core.ai_routing_status(uuid), core.ai_routing_save(uuid, jsonb),
  core.ai_routing_set_feature(uuid, text, text, text) to authenticated;

-- ---------------------------------------------------------------- knowledge search
-- SECURITY INVOKER on purpose: it reads the source tables as the signed-in user, so the rules those tables
-- already have (page and file roles, Access Brain module and record-owner rules) decide what each person finds.
-- Each result carries its source and a link back to the record it came from.
-- Membership check for the search (the search itself runs as the caller, who can't call core.ai_member_role).
create or replace function core.knowledge_member(p_tenant uuid)
returns text language sql stable security definer set search_path to '' as $$
  select core.ai_member_role(p_tenant);
$$;

create or replace function core.knowledge_search(p_tenant uuid, p_query text, p_sources text[] default null, p_limit integer default 30)
returns jsonb language plpgsql stable security invoker set search_path to '' as $$
declare
  v_role text := core.knowledge_member(p_tenant);
  v_q text := left(btrim(coalesce(p_query, '')), 200);
  v_ts tsquery;
  v_like text;
  v_all text[] := array['kb', 'file', 'contract', 'crm'];
  v_src text[];
  v_limit integer := greatest(1, least(coalesce(p_limit, 30), 50));
  v_out jsonb;
begin
  v_src := case when p_sources is null or cardinality(p_sources) = 0 then v_all else p_sources end;
  if not (v_src <@ v_all) then raise exception 'Unknown source'; end if;
  if length(v_q) < 2 then
    return jsonb_build_object('query', v_q, 'results', '[]'::jsonb, 'counts', '{}'::jsonb, 'semantic', false);
  end if;
  v_ts := websearch_to_tsquery('simple', v_q);
  v_like := '%' || replace(replace(replace(v_q, '\', '\\'), '%', '\%'), '_', '\_') || '%';

  with hits as (
    -- Knowledge base pages (existing search vector)
    select 'kb'::text as source, p.id, p.title, p.updated_at as changed_at, p.body_text as body,
      '/dashboard/docs/knowledge?page=' || p.id as link, p.search as tsv, null::text as detail
    from docs.kb_pages p
    where 'kb' = any (v_src) and p.tenant_id = p_tenant and p.deleted_at is null
    union all
    -- Files: name, tags and any text already read from the file
    select 'file', d.id, d.name, d.updated_at,
      concat_ws(' ', array_to_string(d.tags, ' '), d.content_text),
      '/dashboard/docs?doc=' || d.id,
      to_tsvector('simple', concat_ws(' ', d.name, array_to_string(d.tags, ' '), left(coalesce(d.content_text, ''), 200000))),
      nullif(array_to_string(d.tags, ', '), '')
    from docs.documents d
    where 'file' = any (v_src) and d.tenant_id = p_tenant and d.deleted_at is null
    union all
    -- Contracts: title, counterparty and the contract text
    select 'contract', c.id, coalesce(nullif(c.title, ''), 'Contract ' || c.number), c.updated_at,
      concat_ws(' ', c.counterparty, c.body, c.termination_note),
      '/dashboard/docs/contracts/' || c.id,
      to_tsvector('simple', concat_ws(' ', c.title, c.counterparty, c.number::text, left(coalesce(c.body, ''), 200000), c.termination_note)),
      concat_ws(' · ', nullif(c.counterparty, ''), c.status)
    from revenue.contracts c
    where 'contract' = any (v_src) and c.tenant_id = p_tenant
    union all
    -- CRM activities: calls, meetings, notes and tasks
    select 'crm', a.id, coalesce(nullif(a.subject, ''), initcap(a.kind)), coalesce(a.updated_at, a.created_at) at time zone 'UTC',
      a.body,
      case when a.deal_id is not null then '/dashboard/crm/deal/' || a.deal_id
           when a.contact_id is not null then '/dashboard/crm/contact/' || a.contact_id
           when a.company_id is not null then '/dashboard/crm/company/' || a.company_id
           when a.lead_id is not null then '/dashboard/crm/lead/' || a.lead_id
           else '/dashboard/crm/tasks' end,
      to_tsvector('simple', concat_ws(' ', a.subject, a.kind, left(coalesce(a.body, ''), 50000))),
      initcap(a.kind)
    from crm.activities a
    where 'crm' = any (v_src) and a.tenant_id = p_tenant
  ), scored as (
    select h.*,
      h.tsv @@ v_ts as text_hit,
      h.title ilike v_like as title_hit,
      extensions.word_similarity(v_q, h.title) as sim
    from hits h
  ), ranked as (
    select s.*,
      ts_rank(s.tsv, v_ts) + case when s.title_hit then 1 else 0 end + s.sim * 0.5 as rank
    from scored s
    where s.text_hit or s.title_hit or s.sim >= 0.5
  )
  select jsonb_build_object(
    'query', v_q,
    'semantic', false,
    'counts', coalesce((select jsonb_object_agg(source, n) from (select source, count(*) n from ranked group by source) c), '{}'::jsonb),
    'results', coalesce((select jsonb_agg(jsonb_build_object(
        'source', r.source, 'id', r.id, 'title', r.title, 'link', r.link, 'updated_at', r.changed_at, 'detail', r.detail,
        'rank', round(r.rank::numeric, 4),
        'matched', case when r.text_hit and r.title_hit then 'title and text' when r.title_hit then 'title'
                        when r.text_hit then 'text' else 'similar title' end,
        'snippet', case when r.text_hit and coalesce(r.body, '') <> ''
                        then ts_headline('simple', left(r.body, 20000), v_ts, 'MaxWords=30, MinWords=12, MaxFragments=1, StartSel=<<, StopSel=>>')
                        else left(coalesce(r.body, ''), 160) end) order by r.rank desc, r.changed_at desc nulls last)
      from (select * from ranked order by rank desc, changed_at desc nulls last limit v_limit) r), '[]'::jsonb))
  into v_out;
  return v_out;
end $$;

revoke all on function core.knowledge_member(uuid), core.knowledge_search(uuid, text, text[], integer) from public, anon;
grant execute on function core.knowledge_member(uuid), core.knowledge_search(uuid, text, text[], integer) to authenticated;

notify pgrst, 'reload schema';
