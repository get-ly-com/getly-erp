-- 1576: seed every module table of a TEST company with several sample rows.
-- demo_seed.fill_all(tenant, schema, min_rows, seconds) fills each company-scoped table in
-- that schema that has fewer than min_rows rows for the tenant, three passes so parents
-- get rows before children. Every row is tracked in demo_seed.rows; demo_seed.clear(tenant)
-- removes them. Tables that could send messages, call URLs, change access or lock books are
-- never seeded. Generated phone numbers use the fictional +1 555-01xx range.

-- fictional phone numbers only
create or replace function demo_seed.safe_phone(p_i int) returns text language sql immutable
set search_path to 'pg_catalog' as $$ select '+120255501' || lpad((p_i % 100)::text, 2, '0') $$;

do $$
declare d text;
begin
  d := pg_get_functiondef('demo_seed.guess(text,text,integer)'::regprocedure);
  d := replace(d, $r$RETURN '+97150' || lpad((1000000 + p_i * 7919 % 8999999)::text, 7, '0');$r$,
                  $r$RETURN demo_seed.safe_phone(p_i);$r$);
  execute d;
end $$;

create or replace function demo_seed.skip(p_schema text, p_table text) returns boolean
language sql immutable set search_path to 'pg_catalog' as $$
  select p_schema in ('access','integrations','brain','intelligence','analytics','explain','discovery','social',
                      'einvoice','billing','public','chat','core','iot')
      or p_table ~ '(webhook|gateway|sms|whatsapp|^wa_|_wa_|smtp|email|mail|outbox|queue|send|dispatch|notif|push|provider|api_key|token|secret|credential|session|connector|integration|sync|oauth|member|permission|setting|config|preference|audit|_log$|_logs$|^log_|cron|job_run|subscription|recurring|saved_card|payment_method|import|export|backup|tenant|domain|submission|clearance|transmi|campaign|broadcast|blast|reminder|enrol|sequence|lock|period|closing|rule|automation|trigger|approval_chain|delegat|bank_feed|feed|snapshot|cache|staging|_tmp|temp_|share|portal|public_|ir_records|ir_events)'
$$;

create or replace function demo_seed.fill_all(p_tenant uuid, p_schema text, p_min int default 5, p_seconds int default 100)
returns jsonb language plpgsql set search_path to 'pg_catalog', 'demo_seed', 'public' as $$
declare r record; have int; added int := 0; tables int := 0; pass int; t0 timestamptz := clock_timestamp(); left_over int := 0;
begin
  if not exists (select 1 from public.tenants where id = p_tenant and name ~* '(test|qa|demo|e2e|northwind)') then
    raise exception 'fill_all only runs on a test company';
  end if;
  set constraints all immediate;
  for pass in 1..3 loop
    for r in
      select c.oid::regclass as tbl, c.relname,
             (select count(*) from pg_constraint f where f.conrelid = c.oid and f.contype = 'f') as fks
      from pg_class c join pg_namespace n on n.oid = c.relnamespace
      join pg_attribute a on a.attrelid = c.oid and a.attname = 'tenant_id' and not a.attisdropped
      where c.relkind in ('r','p') and not c.relispartition and n.nspname = p_schema
        and not demo_seed.skip(n.nspname, c.relname)
      order by 3, 2
    loop
      if clock_timestamp() - t0 > make_interval(secs => p_seconds) then left_over := left_over + 1; continue; end if;
      execute format('select count(*) from %s where tenant_id = $1', r.tbl) into have using p_tenant;
      continue when have >= p_min;
      begin
        added := added + demo_seed.fill(p_tenant, r.tbl, p_min - have + 1);
        if pass = 1 then tables := tables + 1; end if;
      exception when others then null;
      end;
    end loop;
  end loop;
  return jsonb_build_object('schema', p_schema, 'rows_added', added, 'tables_touched', tables,
    'seconds', round(extract(epoch from clock_timestamp() - t0)), 'out_of_time', left_over > 0);
end $$;

revoke all on function demo_seed.fill_all(uuid, text, int, int) from public, anon, authenticated;
revoke all on function demo_seed.skip(text, text) from public, anon, authenticated;
revoke all on function demo_seed.safe_phone(int) from public, anon, authenticated;
