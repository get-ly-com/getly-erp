-- Setup for the 9240 test only. Gives a local database the live (faulty) functions and table that
-- 9240 changes, and checks they match live by fingerprint. Run in the test's transaction, never on live.
CREATE OR REPLACE FUNCTION integrations.flow_compile_list(p_tenant uuid, p_list jsonb, p_next text, p_in_loop boolean, p_depth int, p_nodes jsonb, p_count int)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  nodes jsonb := p_nodes; cnt int := p_count; nxt text := p_next;
  s jsonb; sid text; kind text; node jsonb; sub jsonb; sub2 jsonb; c jsonb; act text; n int; retry jsonb;
  i int;
BEGIN
  IF p_depth > 4 THEN RAISE EXCEPTION 'Steps can be nested up to 4 levels deep'; END IF;
  IF p_list IS NULL OR jsonb_typeof(p_list) <> 'array' THEN RAISE EXCEPTION 'Steps must be a list'; END IF;
  FOR i IN REVERSE jsonb_array_length(p_list) - 1 .. 0 LOOP
    s := p_list -> i;
    sid := s->>'id'; kind := s->>'kind';
    IF coalesce(sid, '') !~ '^[A-Za-z0-9_-]{1,40}$' THEN RAISE EXCEPTION 'Each step needs a short id'; END IF;
    IF nodes ? sid THEN RAISE EXCEPTION 'Two steps have the same id (%)', sid; END IF;
    cnt := cnt + 1;
    IF cnt > 50 THEN RAISE EXCEPTION 'A flow can have up to 50 steps'; END IF;

    IF kind = 'condition' THEN
      IF jsonb_typeof(s->'conditions') <> 'array' OR jsonb_array_length(s->'conditions') NOT BETWEEN 1 AND 10 THEN
        RAISE EXCEPTION 'An if step needs 1 to 10 checks';
      END IF;
      FOR c IN SELECT * FROM jsonb_array_elements(s->'conditions') LOOP
        IF coalesce(c->>'field', '') !~ '^[A-Za-z0-9_.]{1,80}$' THEN RAISE EXCEPTION 'Choose a field for each check'; END IF;
        IF coalesce(c->>'op', '') NOT IN ('equals', 'not_equals', 'contains', 'greater_than', 'less_than', 'is_set', 'is_empty') THEN
          RAISE EXCEPTION 'Choose how each check compares';
        END IF;
        IF length(coalesce(c->>'value', '')) > 200 THEN RAISE EXCEPTION 'A check value can be up to 200 characters'; END IF;
      END LOOP;
      sub := integrations.flow_compile_list(p_tenant, coalesce(s->'then', '[]'), nxt, p_in_loop, p_depth + 1, nodes, cnt);
      nodes := sub->'nodes'; cnt := (sub->>'count')::int;
      sub2 := integrations.flow_compile_list(p_tenant, coalesce(s->'else', '[]'), nxt, p_in_loop, p_depth + 1, nodes, cnt);
      nodes := sub2->'nodes'; cnt := (sub2->>'count')::int;
      node := jsonb_build_object('kind', 'condition', 'label', left(coalesce(s->>'label', ''), 80),
        'match', CASE WHEN s->>'match' = 'any' THEN 'any' ELSE 'all' END, 'conditions', s->'conditions',
        'then', sub->>'first', 'else', sub2->>'first', 'next', nxt);

    ELSIF kind = 'delay' THEN
      IF coalesce(s->>'unit', '') NOT IN ('minutes', 'hours', 'days') THEN RAISE EXCEPTION 'Choose minutes, hours or days for each wait'; END IF;
      IF coalesce(s->>'amount', '') !~ '^\d{1,4}$' OR (s->>'amount')::int < 1 THEN RAISE EXCEPTION 'Each wait needs a whole number of at least 1'; END IF;
      IF (s->>'amount')::int * (CASE s->>'unit' WHEN 'minutes' THEN 1 WHEN 'hours' THEN 60 ELSE 1440 END) > 90 * 1440 THEN
        RAISE EXCEPTION 'A wait can be up to 90 days';
      END IF;
      node := jsonb_build_object('kind', 'delay', 'label', left(coalesce(s->>'label', ''), 80), 'amount', (s->>'amount')::int, 'unit', s->>'unit', 'next', nxt);

    ELSIF kind = 'loop' THEN
      IF p_in_loop THEN RAISE EXCEPTION 'A repeat step can''t be inside another repeat step'; END IF;
      IF coalesce(s->>'over', '') !~ '^[A-Za-z0-9_.]{1,80}$' THEN RAISE EXCEPTION 'Choose which list to repeat over'; END IF;
      n := CASE WHEN coalesce(s->>'max', '') ~ '^\d{1,3}$' THEN (s->>'max')::int ELSE 20 END;
      IF n NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'A repeat step can go over 1 to 100 entries'; END IF;
      IF jsonb_typeof(s->'steps') <> 'array' OR jsonb_array_length(s->'steps') = 0 THEN RAISE EXCEPTION 'Add at least one step to repeat'; END IF;
      sub := integrations.flow_compile_list(p_tenant, s->'steps', sid, true, p_depth + 1, nodes, cnt);
      nodes := sub->'nodes'; cnt := (sub->>'count')::int;
      node := jsonb_build_object('kind', 'loop', 'label', left(coalesce(s->>'label', ''), 80), 'over', s->>'over', 'max', n, 'body', sub->>'first', 'next', nxt);

    ELSIF kind = 'action' THEN
      act := s->>'action';
      retry := jsonb_build_object(
        'max_attempts', CASE WHEN coalesce(s#>>'{retry,max_attempts}', '') ~ '^\d{1,2}$' THEN least(greatest((s#>>'{retry,max_attempts}')::int, 1), 10) ELSE 3 END,
        'backoff_minutes', CASE WHEN coalesce(s#>>'{retry,backoff_minutes}', '') ~ '^\d{1,4}$' THEN least(greatest((s#>>'{retry,backoff_minutes}')::int, 1), 1440) ELSE 5 END);
      IF act = 'notify' THEN
        IF jsonb_array_length(coalesce(s->'roles', '[]')) + jsonb_array_length(coalesce(s->'users', '[]')) = 0 THEN RAISE EXCEPTION 'Choose who to notify'; END IF;
        IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(coalesce(s->'roles', '[]')) r WHERE r NOT IN ('owner', 'admin', 'accountant', 'manager', 'member', 'viewer')) THEN
          RAISE EXCEPTION 'Unknown role to notify';
        END IF;
        IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(coalesce(s->'users', '[]')) u
                   WHERE u !~ '^[0-9a-f-]{36}$' OR NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id::text = u)) THEN
          RAISE EXCEPTION 'Someone chosen to notify is not in this company';
        END IF;
        IF length(btrim(coalesce(s->>'title', ''))) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Each notification needs a title of up to 200 characters'; END IF;
        IF length(coalesce(s->>'body', '')) > 500 THEN RAISE EXCEPTION 'A notification can be up to 500 characters'; END IF;
        IF coalesce(s->>'link', '') <> '' AND s->>'link' !~ '^/[A-Za-z0-9/_?=&.%{}-]{0,300}$' THEN RAISE EXCEPTION 'A notification link must be a page in ErpJoy, starting with /'; END IF;
        node := jsonb_build_object('roles', coalesce(s->'roles', '[]'), 'users', coalesce(s->'users', '[]'), 'title', btrim(s->>'title'),
          'body', coalesce(s->>'body', ''), 'link', coalesce(s->>'link', ''));
      ELSIF act = 'webhook' THEN
        IF integrations.url_problem(btrim(coalesce(s->>'url', ''))) IS NOT NULL THEN
          RAISE EXCEPTION '%', integrations.url_problem(btrim(coalesce(s->>'url', '')));
        END IF;
        node := jsonb_build_object('url', btrim(s->>'url'));
      ELSIF act = 'task' THEN
        IF coalesce(s->>'project_id', '') !~ '^[0-9a-f-]{36}$'
           OR NOT EXISTS (SELECT 1 FROM projects.projects p WHERE p.id = (s->>'project_id')::uuid AND p.tenant_id = p_tenant) THEN
          RAISE EXCEPTION 'Choose a project for the task';
        END IF;
        IF length(btrim(coalesce(s->>'title', ''))) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Each task needs a title of up to 200 characters'; END IF;
        IF length(coalesce(s->>'description', '')) > 2000 THEN RAISE EXCEPTION 'A task description can be up to 2000 characters'; END IF;
        IF coalesce(s->>'due_in_days', '') <> '' AND (s->>'due_in_days' !~ '^\d{1,3}$') THEN RAISE EXCEPTION 'Due in days must be a whole number up to 999'; END IF;
        node := jsonb_build_object('project_id', s->>'project_id', 'title', btrim(s->>'title'), 'description', coalesce(s->>'description', ''),
          'due_in_days', nullif(s->>'due_in_days', ''));
      ELSE
        RAISE EXCEPTION 'Choose what each action does: notify, call a webhook or create a task';
      END IF;
      node := node || jsonb_build_object('kind', 'action', 'action', act, 'label', left(coalesce(s->>'label', ''), 80), 'retry', retry,
        'continue_on_fail', coalesce(s->>'continue_on_fail', '') = 'true', 'next', nxt);
    ELSE
      RAISE EXCEPTION 'Unknown step type %', left(coalesce(kind, '(none)'), 20);
    END IF;

    nodes := nodes || jsonb_build_object(sid, node);
    nxt := sid;
  END LOOP;
  RETURN jsonb_build_object('first', nxt, 'nodes', nodes, 'count', cnt);
END;
$function$;

create or replace function commerce.dispute_evidence_clean(p_evidence jsonb)
returns jsonb language plpgsql immutable set search_path to '' as $$
declare v_links jsonb := '[]'::jsonb; l text;
begin
  if p_evidence is null or jsonb_typeof(p_evidence) <> 'object' then return jsonb_build_object('notes', '', 'links', '[]'::jsonb); end if;
  if jsonb_typeof(p_evidence->'links') = 'array' then
    for l in select btrim(x) from jsonb_array_elements_text(p_evidence->'links') x loop
      if l ~* '^https?://[^\s]{3,500}$' and jsonb_array_length(v_links) < 20 then v_links := v_links || to_jsonb(l); end if;
    end loop;
  end if;
  return jsonb_build_object('notes', left(coalesce(p_evidence->>'notes', ''), 4000), 'links', v_links);
end;
$$;
CREATE OR REPLACE FUNCTION commerce.search_rule_save(p_tenant uuid, p_data jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  t TEXT := lower(regexp_replace(btrim(coalesce(p_data->>'term', '')), '\s+', ' ', 'g'));
  k TEXT := coalesce(p_data->>'kind', '');
  w TEXT[];
  v_id UUID;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('commerce.search_rule_save', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  PERFORM accounting.require_manager(p_tenant);
  IF char_length(t) NOT BETWEEN 2 AND 60 THEN RAISE EXCEPTION 'The search word must be 2 to 60 characters'; END IF;
  IF k NOT IN ('synonym', 'redirect') THEN RAISE EXCEPTION 'Something went wrong. Please try again.'; END IF;
  IF k = 'synonym' THEN
    SELECT array_agg(DISTINCT lower(btrim(x))) INTO w FROM jsonb_array_elements_text(coalesce(p_data->'words', '[]'::jsonb)) x WHERE btrim(x) <> '' AND char_length(btrim(x)) <= 60;
    IF w IS NULL OR cardinality(w) > 20 THEN RAISE EXCEPTION 'Add 1 to 20 words that mean the same'; END IF;
  ELSIF NOT (commerce.growth_https(p_data->>'url') OR coalesce(p_data->>'url', '') ~ '^/[A-Za-z0-9/_.?=&-]{0,300}$') THEN
    RAISE EXCEPTION 'Send shoppers to an address starting with https:// or /';
  END IF;
  INSERT INTO commerce.search_rules (tenant_id, term, kind, words, url) VALUES (p_tenant, t, k, coalesce(w, '{}'), CASE WHEN k = 'redirect' THEN p_data->>'url' END)
  ON CONFLICT (tenant_id, term, kind) DO UPDATE SET words = EXCLUDED.words, url = EXCLUDED.url
  RETURNING id INTO v_id;
  RETURN v_id;
END $function$;
CREATE OR REPLACE FUNCTION marketing.native_push_register(p_tenant uuid, p_platform text, p_token text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('marketing.native_push_register', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF coalesce(demo.is_demo_tenant(p_tenant), false) THEN RAISE EXCEPTION 'Notifications are turned off in the demo account'; END IF;
  IF NOT coalesce((SELECT push_enabled FROM marketing.settings WHERE tenant_id = p_tenant), false) THEN
    RAISE EXCEPTION 'Notifications are switched off for this company. An owner or admin can turn them on.';
  END IF;
  IF p_platform NOT IN ('android', 'ios') THEN RAISE EXCEPTION 'Unknown phone type'; END IF;
  IF coalesce(p_token, '') !~ '^[A-Za-z0-9_:.-]{20,4096}$' THEN RAISE EXCEPTION 'This phone gave a notification address we can''t use'; END IF;
  IF (SELECT count(*) FROM marketing.native_push_tokens WHERE user_id = auth.uid() AND token <> p_token)
     + (SELECT count(*) FROM marketing.push_subscriptions WHERE user_id = auth.uid()) >= 10 THEN
    RAISE EXCEPTION 'Notifications are on for 10 devices. Turn them off on one first.';
  END IF;
  INSERT INTO marketing.native_push_tokens (tenant_id, user_id, platform, token)
  VALUES (p_tenant, auth.uid(), p_platform, p_token)
  ON CONFLICT (token) DO UPDATE SET tenant_id = excluded.tenant_id, user_id = excluded.user_id, platform = excluded.platform, last_seen_at = now();
END;
$function$;
REVOKE ALL ON FUNCTION integrations.flow_compile_list(uuid, jsonb, text, boolean, int, jsonb, int), commerce.dispute_evidence_clean(jsonb) FROM PUBLIC, anon, authenticated, service_role;
CREATE TABLE IF NOT EXISTS core.passkeys (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id       uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  credential_id text NOT NULL UNIQUE CHECK (credential_id ~ '^[A-Za-z0-9_-]{22,1400}$'),
  public_key    text NOT NULL CHECK (public_key ~ '^[A-Za-z0-9+/]+=*$' AND length(public_key) BETWEEN 40 AND 2000),
  alg           integer NOT NULL CHECK (alg IN (-7, -257)),
  sign_count    bigint NOT NULL DEFAULT 0 CHECK (sign_count >= 0),
  transports    text[] NOT NULL DEFAULT '{}',
  backed_up     boolean NOT NULL DEFAULT false,
  name          text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 60),
  created_at    timestamptz NOT NULL DEFAULT now(),
  last_used_at  timestamptz
);
do $$
declare x record;
begin
  for x in select * from (values
    ('integrations.flow_compile_list(uuid,jsonb,text,boolean,integer,jsonb,integer)', 'a0de79e5bef6a4e1c014241df9988584'),
    ('commerce.dispute_evidence_clean(jsonb)', '4493b72d56c540b5a788a887d9ef8071'),
    ('commerce.search_rule_save(uuid,jsonb)', 'e9164e594cca490952be75d1d64a4ee5'),
    ('marketing.native_push_register(uuid,text,text)', '4995130b37cf3c73122072796f25d781')) t(fn, live) loop
    if md5(pg_get_functiondef(x.fn::regprocedure)) <> x.live then raise exception 'setup: % differs from live (2026-12-22)', x.fn; end if;
  end loop;
  raise notice 'PASS setup matches live';
end $$;
