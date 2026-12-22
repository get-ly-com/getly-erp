-- Test for 9220. Everything runs in one transaction and rolls back. Run from the repo root:
--   (echo 'begin;'; cat supabase/migrations/9220_document_covers.sql supabase/tests/9220_document_covers_test.sql; echo 'rollback;') \
--     | docker exec -i supabase_db_getly-localtest psql -q -U postgres -v ON_ERROR_STOP=1
create function pg_temp.act_as(p uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('request.jwt.claim.sub', p::text, true);
end $$;
create function pg_temp.refused(p_sql text, p_like text) returns void language plpgsql as $$
begin
  begin execute p_sql; exception when others then
    assert sqlerrm like p_like, format('expected %s, got %s', p_like, sqlerrm); return;
  end;
  assert false, 'should be refused: ' || p_sql;
end $$;

do $$
declare t uuid; boss uuid; viewer uuid; outsider uuid; r jsonb; cn uuid; cn_t uuid;
begin
  select x.id into t from public.tenants x where not exists (select 1 from accounting.document_branding b where b.tenant_id = x.id) limit 1;
  select u[1], u[2], u[3] into boss, viewer, outsider from (select array_agg(id) u from (select id from auth.users order by created_at limit 3) z) y;
  assert t is not null and outsider is not null, 'the test needs a company and three users';
  delete from public.tenant_members where tenant_id = t;
  insert into public.tenant_members (tenant_id, user_id, role) values (t, boss, 'owner'), (t, viewer, 'viewer');

  -- 1 Defaults: both new documents are there, covers are off
  perform pg_temp.act_as(boss);
  set local role authenticated;
  r := accounting.document_branding(t);
  assert r#>>'{options,credit_note,title}' = 'Credit note' and r#>>'{options,contract,title}' = 'Contract', 'new documents have defaults';
  assert (r#>>'{options,quote,cover}')::boolean = false and (r#>>'{options,contract,closing}')::boolean = false, 'covers are off';
  assert not (r#>'{options,invoice}' ? 'cover'), 'invoices have no cover';

  -- 2 Saving keeps them, trims, and drops unknown keys and covers on other documents
  r := accounting.save_document_branding(t, '{"options": {"quote": {"cover": true, "cover_title": "  Our proposal ", "cover_text": "Hello\nthere", "closing": true, "closing_text": "Bye", "junk": 1},
    "invoice": {"cover": true}, "credit_note": {"title": "Tax credit note", "show_logo": false}}}');
  assert r#>>'{options,quote,cover_title}' = 'Our proposal' and (r#>>'{options,quote,cover}')::boolean and r#>>'{options,quote,cover_text}' = E'Hello\nthere', 'cover kept';
  assert r#>>'{options,quote,closing_text}' = 'Bye' and r#>>'{options,quote,title}' = 'Quote', 'closing kept, title defaulted';
  assert not (r#>'{options,quote}' ? 'junk') and not (r#>'{options,invoice}' ? 'cover'), 'unknown keys dropped';
  assert r#>>'{options,credit_note,title}' = 'Tax credit note' and not (r#>>'{options,credit_note,show_logo}')::boolean, 'credit note options kept';
  assert accounting.document_branding(t)#>>'{options,quote,cover_title}' = 'Our proposal', 'read back';

  -- 3 Limits
  perform pg_temp.refused(format('select accounting.save_document_branding(%L, jsonb_build_object(''options'', jsonb_build_object(''quote'', jsonb_build_object(''cover_title'', repeat(''x'', 81)))))', t), '%under 80%');
  perform pg_temp.refused(format('select accounting.save_document_branding(%L, jsonb_build_object(''options'', jsonb_build_object(''contract'', jsonb_build_object(''closing_text'', repeat(''x'', 1501)))))', t), '%under 1,500%');
  reset role;

  -- 4 Viewers read and cannot save; outsiders get nothing
  perform pg_temp.act_as(viewer);
  set local role authenticated;
  assert accounting.document_branding(t)#>>'{options,quote,cover_title}' = 'Our proposal', 'viewers print with it';
  perform pg_temp.refused(format('select accounting.save_document_branding(%L, ''{}'')', t), '%');
  assert accounting.document_credit_note_einvoice(t, gen_random_uuid()) is null, 'no code for an unknown credit note';
  reset role;
  perform pg_temp.act_as(outsider);
  set local role authenticated;
  perform pg_temp.refused(format('select accounting.document_credit_note_einvoice(%L, gen_random_uuid())', t), 'Not found');
  reset role;
  assert not has_function_privilege('anon', 'accounting.document_credit_note_einvoice(uuid,uuid)', 'execute'), 'anon cannot call it';
  assert not has_function_privilege('anon', 'accounting.save_document_branding(uuid,jsonb)', 'execute'), 'anon cannot save';
  assert not has_function_privilege('authenticated', 'accounting.document_option_defaults()', 'execute'), 'defaults stay internal';
  raise notice '9220 tests passed';
end $$;
