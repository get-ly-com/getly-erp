-- LOCAL TEST DATABASE ONLY. Checks migration 9140; everything rolls back. Run: sh scripts/backups-test/sql.sh scripts/words-test/rules.sql
begin;
do $$ begin if to_regclass('supabase_migrations.schema_migrations') is not null then raise exception 'This looks like the live database'; end if; end $$;
do $test$
declare t uuid; t2 uuid; o uuid; o2 uuid; a uuid; m uuid := gen_random_uuid(); w uuid := gen_random_uuid(); r jsonb; e text;
begin
  select x.tenant_id, x.user_id, y.user_id into t, o, a from public.tenant_members x join public.tenant_members y using (tenant_id) where x.role = 'owner' and y.role = 'admin' limit 1;
  select x.tenant_id, x.user_id into t2, o2 from public.tenant_members x where x.role = 'owner' and x.user_id <> o
    and not exists (select 1 from public.tenant_members z where z.tenant_id = x.tenant_id and z.user_id = o) limit 1;
  insert into auth.users (id, email) values (m, 'words-accountant@test.invalid'), (w, 'words-viewer@test.invalid');
  insert into public.tenant_members (tenant_id, user_id, role) values (t, m, 'accountant'), (t, w, 'viewer');
  create or replace function pg_temp.be(u uuid) returns void language sql as $f$ select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2')::text, true) $f$;
  create or replace function pg_temp.fails(q text, want text) returns void language plpgsql as $f$
  begin
    begin execute q; exception when others then
      if sqlerrm not ilike '%' || want || '%' then raise exception 'wrong refusal for %: %', q, sqlerrm; end if; return; end;
    raise exception 'should have been refused: %', q;
  end $f$;

  -- drafts change nothing until published
  perform pg_temp.be(o);
  perform core.words_draft_save(t, '[{"source":"Customer","words":"Patient"},{"area":"crm","source":"Customer","words":"Client"},{"source":"Order","words":"Order"}]');
  r := core.words_editor(t);
  assert jsonb_array_length(r -> 'drafts') = 2, 'same wording is not a draft';
  assert core.words_live(t) -> 'words' = '[]', 'a draft must not be live';
  perform pg_temp.fails(format('select core.words_publish(%L, %L)', t, 'old'), 'drafts changed');
  r := core.words_publish(t, r ->> 'mark', 'first');
  assert (r ->> 'version')::int = 1 and jsonb_array_length(r -> 'words') = 2, 'published';
  assert core.words_editor(t) -> 'drafts' = '[]', 'drafts are cleared';

  -- everyone in the company reads it, view-only too; other companies never see it
  perform pg_temp.be(w); assert core.words_live(t) @> '{"version":1}', 'viewer reads';
  perform pg_temp.fails(format('select core.words_editor(%L)', t), 'only view');
  perform pg_temp.be(o2); perform pg_temp.fails(format('select core.words_live(%L)', t), 'Not found');
  perform pg_temp.fails(format('select core.words_draft_save(%L, %L)', t, '[{"source":"A","words":"B"}]'), 'Not found');
  assert core.words_live(t2) -> 'words' = '[]', 'own company untouched';

  -- roles
  perform pg_temp.be(m); perform pg_temp.fails(format('select core.words_draft_save(%L, %L)', t, '[{"source":"A","words":"B"}]'), 'role can');
  perform pg_temp.be(a); perform pg_temp.fails(format('select core.words_settings_save(%L, %L, %L)', t, '{accountant}', '{accountant}'), 'Only the company owner');
  perform pg_temp.be(o); perform core.words_settings_save(t, '{admin,accountant}', '{}');
  perform pg_temp.fails(format('select core.words_settings_save(%L, %L, %L)', t, '{viewer}', '{}'), 'Choose from');
  perform pg_temp.be(m); perform core.words_draft_save(t, '[{"source":"Invoice","words":"Bill"}]');
  perform pg_temp.fails(format('select core.words_publish(%L, %L)', t, core.words_draft_mark(t)), 'role can');
  perform pg_temp.be(a); perform pg_temp.fails(format('select core.words_publish(%L, %L)', t, core.words_draft_mark(t)), 'role can');

  -- back to the original, and one module keeping the original while the rest changes
  perform pg_temp.be(o); perform core.words_draft_discard(t, '[{"source":"Invoice"}]');
  assert core.words_editor(t) -> 'drafts' = '[]', 'discarded one';
  perform core.words_draft_save(t, '[{"source":"Customer","words":null},{"area":"hr","source":"Customer","words":"Customer"}]');
  assert core.words_editor(t) -> 'drafts' @> '[{"area":"hr","words":"Customer"}]', 'module keeps the original';
  r := core.words_publish(t, core.words_draft_mark(t));
  assert not (r -> 'words' @> '[["","Customer","Patient"]]') and jsonb_array_length(r -> 'words') = 2, 'removed on publish';

  -- undo keeps drafts
  perform core.words_draft_save(t, '[{"source":"Save","words":"Keep"}]');
  r := core.words_restore(t, 1);
  assert (r ->> 'version')::int = 3 and r -> 'words' @> '[["","Customer","Patient"]]', 'version 1 is back';
  assert jsonb_array_length(core.words_editor(t) -> 'drafts') = 1, 'drafts kept';
  r := core.words_restore(t, 0); assert r -> 'words' = '[]', 'back to ErpJoy wording';
  perform pg_temp.fails(format('select core.words_restore(%L, 4)', t), 'in use now');
  perform pg_temp.fails(format('select core.words_restore(%L, 99)', t), 'no longer kept');

  -- bad input
  perform pg_temp.fails(format('select core.words_draft_save(%L, %L)', t, '[]'), 'Nothing');
  perform pg_temp.fails(format('select core.words_draft_save(%L, %L)', t, '[{"area":"../x","source":"A","words":"B"}]'), 'module');
  perform pg_temp.fails(format('select core.words_draft_save(%L, %L)', t, jsonb_build_array(jsonb_build_object('source', 'A', 'words', repeat('x', 501)))), '500');
  perform pg_temp.fails(format('select core.words_draft_save(%L, %L)', t, jsonb_build_array(jsonb_build_object('source', 'A', 'words', E'x\ny'))), 'one line');

  -- a big list stays quick (the live database stops a call after 8 seconds), and the same phrase twice keeps the last
  declare big jsonb := (select jsonb_agg(jsonb_build_object('source', 'Phrase ' || n, 'words', 'Text ' || n)) from generate_series(1, 2900) n); t0 timestamptz := clock_timestamp();
  begin
    perform core.words_draft_save(t, big); perform core.words_publish(t, core.words_draft_mark(t));
    perform core.words_draft_save(t, (select jsonb_agg(jsonb_set(x, '{words}', to_jsonb((x ->> 'words') || '!'))) from jsonb_array_elements(big) x));
    perform core.words_publish(t, core.words_draft_mark(t)); perform core.words_restore(t, 1);
    raise notice 'big list: % ms for 5 calls', round(extract(epoch from clock_timestamp() - t0) * 1000);
    assert clock_timestamp() - t0 < interval '5 seconds', 'too slow';
  end;
  perform core.words_draft_save(t, '[{"source":"Twice","words":"One"},{"source":"Twice","words":"Two"}]');
  assert core.words_editor(t) -> 'drafts' @> '[{"source":"Twice","words":"Two"}]', 'last one wins';
  perform core.words_draft_save(t, '[{"source":"Both","words":"New"},{"area":"crm","source":"Both","words":"Both"}]');
  assert core.words_editor(t) -> 'drafts' @> '[{"area":"crm","source":"Both","words":"Both"}]', 'one module can keep the original in the same save';

  -- nothing reachable directly
  assert not has_table_privilege('authenticated', 'core.word_versions', 'select') and not has_table_privilege('anon', 'core.word_drafts', 'select'), 'tables closed';
  assert not has_function_privilege('anon', 'core.words_live(uuid)', 'execute') and not has_function_privilege('authenticated', 'core.words_add_version(uuid,jsonb,int,text)', 'execute'), 'helpers closed';
  raise notice 'words rules: all passed';
end $test$;
rollback;
