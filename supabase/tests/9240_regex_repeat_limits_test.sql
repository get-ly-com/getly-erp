-- Test for 9240. Local only, all in one transaction that rolls back:
--   begin; setup; set t9240.phase='before'; this file; 9240; 9240 again; set t9240.phase='after'; this file;
--   undo file; set t9240.phase='before'; this file; rollback;
-- "before" proves the fault, "after" proves the fix and that every limit is unchanged.
create or replace function pg_temp.outcome(q text) returns text language plpgsql as $$
begin
  execute q; return 'ok';
exception when others then return sqlerrm; end $$;
create or replace function pg_temp.want(label text, q text, expected text) returns void language plpgsql as $$
declare got text := pg_temp.outcome(q);
        bad boolean := current_setting('t9240.phase') = 'before';
begin
  if bad then expected := 'invalid regular expression: invalid repetition count(s)'; end if;
  if got is distinct from expected then raise exception 'FAIL [%] %: wanted "%", got "%"', current_setting('t9240.phase'), label, expected, got; end if;
  raise notice 'PASS [%] %', current_setting('t9240.phase'), label;
end $$;
create or replace function pg_temp.flow(link text) returns text language sql as $$
  select format('select integrations.flow_compile_list(gen_random_uuid(), %L::jsonb, null, false, 1, ''{}'', 0)',
    jsonb_build_array(jsonb_build_object('id', 'a', 'kind', 'action', 'action', 'notify', 'roles', '["owner"]'::jsonb, 'title', 'T', 'link', link)));
$$;
create or replace function pg_temp.links(l text) returns int language sql as $$
  select jsonb_array_length(commerce.dispute_evidence_clean(jsonb_build_object('links', jsonb_build_array(l)))->'links');
$$;

do $$
declare
  t uuid; u uuid; after boolean := current_setting('t9240.phase') = 'after';
  bad_link text := 'A notification link must be a page in ErpJoy, starting with /';
  bad_url text := 'Send shoppers to an address starting with https:// or /';
  bad_token text := 'This phone gave a notification address we can''t use';
  bad_key text := 'new row for relation "passkeys" violates check constraint "passkeys_credential_id_check"';
  rule text := 'select commerce.search_rule_save(%L, jsonb_build_object(''term'', ''sale'', ''kind'', ''redirect'', ''url'', %L::text))';
  push text := 'select marketing.native_push_register(%L, ''android'', %L)';
  ev text := 'do $x$ begin if pg_temp.links(%L) <> %s then raise exception ''wrong count''; end if; end $x$';
  pk text := 'insert into core.passkeys (user_id, credential_id, public_key, alg, name) values (%L, %L, repeat(''A'', 60), -7, ''K'')';
begin
  select m.tenant_id, m.user_id into t, u from public.tenant_members m
    where m.role = 'owner' and not coalesce(demo.is_demo_tenant(m.tenant_id), false) limit 1;
  if t is null then raise exception 'needs one company with an owner'; end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2')::text, true),
          set_config('request.jwt.claim.sub', u::text, true);
  insert into marketing.settings (tenant_id, push_enabled) values (t, true) on conflict (tenant_id) do update set push_enabled = true;
  delete from marketing.native_push_tokens where user_id = u;
  delete from marketing.push_subscriptions where user_id = u;

  perform pg_temp.want('flow link', pg_temp.flow('/dashboard/crm?id={{id}}'), 'ok');
  perform pg_temp.want('flow link 301', pg_temp.flow('/' || repeat('a', 300)), 'ok');
  perform pg_temp.want('flow link 302', pg_temp.flow('/' || repeat('a', 301)), bad_link);
  perform pg_temp.want('flow link outside', pg_temp.flow('https://x.com'), bad_link);
  perform pg_temp.want('flow link line break', pg_temp.flow(E'/a\n'), bad_link);

  perform pg_temp.want('redirect page', format(rule, t, '/shop/sale'), 'ok');
  perform pg_temp.want('redirect /', format(rule, t, '/'), 'ok');
  perform pg_temp.want('redirect 301', format(rule, t, '/' || repeat('a', 300)), 'ok');
  perform pg_temp.want('redirect 302', format(rule, t, '/' || repeat('a', 301)), bad_url);
  perform pg_temp.want('redirect empty', format(rule, t, ''), bad_url);
  perform pg_temp.want('redirect missing', format(rule, t, null), bad_url);
  perform pg_temp.want('redirect script', format(rule, t, 'javascript:alert(1)'), bad_url);

  perform pg_temp.want('push 19', format(push, t, repeat('a', 19)), bad_token);
  perform pg_temp.want('push 20', format(push, t, repeat('a', 20)), 'ok');
  perform pg_temp.want('push 4097', format(push, t, repeat('a', 4097)), bad_token);
  perform pg_temp.want('push bad letter', format(push, t, repeat('a', 30) || ' '), bad_token);
  perform pg_temp.want('push missing', format(push, t, null), bad_token);

  perform pg_temp.want('evidence https 3', format(ev, 'https://a.b', 1), 'ok');
  perform pg_temp.want('evidence HTTP', format(ev, 'HTTP://a.bc/x', 1), 'ok');
  perform pg_temp.want('evidence 2 dropped', format(ev, 'https://ab', 0), 'ok');
  perform pg_temp.want('evidence https 500', format(ev, 'https://' || repeat('a', 500), 1), 'ok');
  perform pg_temp.want('evidence https 501 dropped', format(ev, 'https://' || repeat('a', 501), 0), 'ok');
  perform pg_temp.want('evidence http 501 dropped', format(ev, 'http://' || repeat('a', 501), 0), 'ok');
  perform pg_temp.want('evidence space dropped', format(ev, 'https://a b.com', 0), 'ok');

  perform pg_temp.want('passkey 21', format(pk, u, repeat('a', 21)), bad_key);
  perform pg_temp.want('passkey 22', format(pk, u, repeat('a', 22)), 'ok');
  perform pg_temp.want('passkey 1400', format(pk, u, repeat('a', 1400)), 'ok');
  perform pg_temp.want('passkey 1401', format(pk, u, repeat('a', 1401)), bad_key);
  perform pg_temp.want('passkey bad letter', format(pk, u, repeat('a', 30) || '+'), bad_key);

  -- These always worked and still do
  if pg_temp.outcome(pg_temp.flow('')) <> 'ok' then raise exception 'FAIL flow with no link'; end if;
  if pg_temp.outcome(format(rule, t, 'https://example.com/sale')) <> 'ok' then raise exception 'FAIL redirect https'; end if;

  if (select count(*) from pg_proc p where p.oid in (
        'integrations.flow_compile_list(uuid,jsonb,text,boolean,integer,jsonb,integer)'::regprocedure,
        'marketing.native_push_register(uuid,text,text)'::regprocedure, 'commerce.search_rule_save(uuid,jsonb)'::regprocedure)
        and p.prosecdef and p.proconfig = array['search_path=""']) <> 3 then raise exception 'FAIL security settings changed'; end if;
  if has_function_privilege('authenticated', 'integrations.flow_compile_list(uuid,jsonb,text,boolean,integer,jsonb,integer)', 'execute')
     or has_function_privilege('authenticated', 'commerce.dispute_evidence_clean(jsonb)', 'execute')
     or not has_function_privilege('authenticated', 'commerce.search_rule_save(uuid,jsonb)', 'execute')
     or not has_function_privilege('authenticated', 'marketing.native_push_register(uuid,text,text)', 'execute')
     or has_function_privilege('anon', 'marketing.native_push_register(uuid,text,text)', 'execute')
     or has_function_privilege('anon', 'commerce.search_rule_save(uuid,jsonb)', 'execute') then raise exception 'FAIL grants changed'; end if;
  raise notice 'PASS [%] grants and security settings', current_setting('t9240.phase');
  delete from core.passkeys where user_id = u; -- so the undo file can run
end $$;
