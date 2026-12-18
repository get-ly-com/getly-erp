-- 8680 file scanning checks. Local Docker DB, inside one transaction that is rolled back:
--   docker cp supabase/migrations/8680_file_scan.sql supabase_db_getly-localtest:/tmp/8680.sql
--   docker cp supabase/rollback/8680_file_scan_down.sql supabase_db_getly-localtest:/tmp/8680_down.sql
--   docker cp supabase/tests/8680_file_scan_test.sql supabase_db_getly-localtest:/tmp/fs_test.sql
--   docker exec -i supabase_db_getly-localtest psql -U supabase_admin -d postgres -q -f /tmp/fs_test.sql
-- Stubs storage.objects, security.require_role (3100) and security.threat_alerts (8600), which the local DB lacks.
\set ON_ERROR_STOP on
begin;
-- stubs for what the local DB lacks: storage (Supabase storage schema), 3100 security.require_role, 8600 threat_alerts
create schema if not exists storage;
create table storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text, owner uuid, owner_id text,
  metadata jsonb, version text, created_at timestamptz default now(), unique (bucket_id, name));
alter table storage.objects enable row level security;
create policy objects_all on storage.objects for all to authenticated, anon using (true) with check (true);
grant all on storage.objects to authenticated, anon;
grant usage on schema storage to authenticated, anon;
create schema if not exists security;
create or replace function security.require_role(p_tenant uuid, p_roles text[] default null) returns text language plpgsql stable security definer set search_path to '' as $f$
declare v_role text; begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  select tm.role into v_role from public.tenant_members tm where tm.tenant_id = p_tenant and tm.user_id = auth.uid();
  if v_role is null then raise exception 'Not found' using errcode = '42501'; end if;
  if p_roles is not null and not (v_role = any (p_roles)) then raise exception 'Only % can do that', array_to_string(p_roles, ', ') using errcode = '42501'; end if;
  return v_role; end $f$;
create table security.threat_alerts (id bigint generated always as identity primary key, tenant_id uuid not null references public.tenants(id) on delete cascade,
  rule text not null, severity text not null, user_id uuid, email text, title text not null, what text not null, why text not null,
  evidence jsonb not null default '[]', fingerprint text not null, happened_at timestamptz not null, status text not null default 'open',
  status_note text, status_by uuid, status_at timestamptz, created_at timestamptz not null default now(), unique (tenant_id, fingerprint));

grant select on security.threat_alerts to authenticated;
\i /tmp/8680.sql

insert into auth.users (id, email) values ('11111111-1111-1111-1111-111111111111', 'owner-fs@example.com'), ('22222222-2222-2222-2222-222222222222', 'staff-fs@example.com');
insert into public.tenants (id, name) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'FS test');
insert into public.tenant_members (tenant_id, user_id, role) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '22222222-2222-2222-2222-222222222222', 'viewer');

-- name checks
do $$ begin
  assert security.file_name_risk('a/b/invoice.pdf') is null, 'pdf ok';
  assert security.file_name_risk('a/b/report.v2.final.pdf') is null, 'dots ok';
  assert security.file_name_risk('www.example.com.pdf') is null, 'com inner ok';
  assert security.file_name_risk('a/setup.EXE') like 'Files ending in .exe%', 'exe';
  assert security.file_name_risk('a/invoice.exe.pdf') like '%two extensions%', 'double';
  assert security.file_name_risk('a/x.docm') is not null, 'docm';
  assert security.file_name_risk('a/page.html') is not null, 'html';
  assert security.file_name_risk('a/evil' || chr(8238) || 'fdp.exe') like '%right-to-left%', 'rtlo';
  assert security.file_name_risk('a/trailing.exe. . ') is not null, 'trailing dots';
end $$;

-- uploads: a pdf is pending, an exe is quarantined at once with an alert; other buckets untouched
insert into storage.objects (bucket_id, name, owner_id, metadata, version) values
  ('record-files', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/bill/bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb/0b8f8b2e-1111-4111-8111-111111111111-inv.pdf', '22222222-2222-2222-2222-222222222222', '{"size": 1000, "mimetype": "application/pdf"}', 'v1'),
  ('record-files', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/bill/bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb/x-setup.exe', '22222222-2222-2222-2222-222222222222', '{"size": 10, "mimetype": "application/octet-stream"}', 'v1'),
  ('hr-documents', 'careers/aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/cc/cv.pdf', null, '{"size": 10}', 'v1'),
  ('shop-media', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/p.png', null, '{}', 'v1');
do $$ declare n int; begin
  assert (select count(*) from security.file_scans) = 3, 'three tracked';
  assert (select status from security.file_scans where object_name like '%inv.pdf') = 'pending', 'pdf pending';
  assert (select file_name from security.file_scans where object_name like '%inv.pdf') = 'inv.pdf', 'uuid prefix stripped';
  assert (select uploaded_by from security.file_scans where object_name like '%inv.pdf') = '22222222-2222-2222-2222-222222222222', 'uploader';
  assert (select status from security.file_scans where object_name like '%.exe') = 'quarantined', 'exe quarantined';
  assert (select tenant_id from security.file_scans where object_name like 'careers/%') = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'careers tenant';
  assert (select count(*) from security.threat_alerts where rule = 'file_quarantined') = 1, 'one alert';
end $$;

-- gate: signed-in people see only checked/legacy files
insert into storage.objects (bucket_id, name, metadata, created_at) values ('discuss-files', 'legacy-before', '{}', now() - interval '1 year');
delete from security.file_scans where object_name = 'legacy-before';
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', true);
do $$ begin
  assert (select count(*) from storage.objects where bucket_id = 'record-files') = 0, 'pending + quarantined hidden';
  assert (select count(*) from storage.objects where name = 'legacy-before') = 1, 'unscanned legacy visible';
  assert (select count(*) from storage.objects where bucket_id = 'shop-media') = 1, 'unscanned bucket visible';
end $$;
-- the uploader cannot call the scanner side
do $$ begin
  begin perform grc.file_scan_srv_record(1, 'clean'); assert false, 'record must be refused';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

-- scanner: claim the pdf, error (stays pending), then clean -> visible
select set_config('fs.pdf', object_name, false) from security.file_scans where object_name like '%inv.pdf';
set local role service_role;
do $$ declare j jsonb; v_id bigint; r jsonb; begin
  j := grc.file_scan_srv_claim('record-files', current_setting('fs.pdf'));
  assert jsonb_array_length(j) = 1, 'claimed one';
  v_id := (j->0->>'id')::bigint;
  assert (j->0->>'max_bytes')::bigint = 104857600, 'max bytes';
  r := grc.file_scan_srv_record(v_id, 'error', p_error => 'download failed');
  assert r->>'status' = 'pending', 'error keeps pending';
  r := grc.file_scan_srv_record(v_id, 'clean', 'pdf', repeat('a', 64), null, '[]', array['builtin']);
  assert r->>'status' = 'clean', 'clean';
  -- the batch claim finds the careers cv
  j := grc.file_scan_srv_claim();
  assert jsonb_array_length(j) = 1 and j->0->>'bucket' = 'hr-documents', 'batch claim';
  r := grc.file_scan_srv_record((j->0->>'id')::bigint, 'quarantined', 'pdf', repeat('b', 64), 'The PDF runs JavaScript when opened.', '[{"code":"pdf_javascript"}]', array['builtin']);
  assert r->>'status' = 'quarantined', 'quarantined';
end $$;
reset role;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}', true);
do $$ begin
  assert (select count(*) from storage.objects where name like '%inv.pdf') = 1, 'clean visible';
  assert (select count(*) from storage.objects where name like 'careers/%') = 0, 'quarantined cv hidden';
  begin perform grc.file_scan_overview('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'); assert false, 'viewer refused';
  exception when insufficient_privilege then null; end;
end $$;

-- owner: overview, block a hash (copies quarantined), release rules
reset role;
select set_config('fs.pdf_id', (select id::text from security.file_scans where object_name like '%inv.pdf'), false),
       set_config('fs.exe_id', (select id::text from security.file_scans where object_name like '%.exe'), false),
       set_config('fs.cv_id', (select id::text from security.file_scans where object_name like 'careers/%'), false);
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}', true);
do $$ declare o jsonb; v_pdf bigint; v_exe bigint; v_cv bigint; r jsonb; begin
  o := grc.file_scan_overview('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
  assert (o->'counts'->>'quarantined')::int = 2, 'two quarantined: ' || (o->'counts')::text;
  assert (o->'counts'->>'clean_30d')::int = 1, 'one clean';
  assert jsonb_array_length(o->'files') = 3, 'files listed';
  v_pdf := current_setting('fs.pdf_id')::bigint; v_exe := current_setting('fs.exe_id')::bigint; v_cv := current_setting('fs.cv_id')::bigint;
  begin perform grc.file_scan_release('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', v_exe, 'I trust it'); assert false, 'exe release refused';
  exception when raise_exception then null; end;
  begin perform grc.file_scan_release('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', v_cv, ''); assert false, 'note needed';
  exception when raise_exception then null; end;
  r := grc.file_scan_release('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', v_cv, 'Checked with the applicant, form fields only');
  assert r->>'status' = 'clean', 'released';
  assert (select status from security.threat_alerts where fingerprint = 'file_quarantined:' || v_cv) = 'acknowledged', 'alert acknowledged';
  r := grc.file_scan_block_hash('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', v_pdf, 'Known bad invoice');
  assert (r->>'quarantined')::int = 1, 'pdf copy quarantined';
  r := grc.file_scan_rescan('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', v_pdf);
  assert r->>'status' = 'pending', 'rescan';
  begin perform grc.file_scan_rescan('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', v_exe); assert false, 'name-blocked rescan refused';
  exception when raise_exception then null; end;
end $$;
reset role;

-- blocklisted hash wins on the next scan
set local role service_role;
do $$ declare j jsonb; r jsonb; begin
  j := grc.file_scan_srv_claim('record-files', current_setting('fs.pdf'));
  r := grc.file_scan_srv_record((j->0->>'id')::bigint, 'clean', 'pdf', repeat('a', 64));
  assert r->>'status' = 'quarantined' and r->>'reason' like '%blocked list%', 'blocklist wins: ' || r::text;
end $$;
reset role;

-- overwrite resets to pending, move follows, delete marks; trigger never breaks an upload
update storage.objects set version = 'v2', metadata = '{"size": 5}' where name like '%inv.pdf';
do $$ begin assert (select status from security.file_scans where object_name like '%inv.pdf') = 'pending', 'overwrite rescans'; end $$;
update storage.objects set name = replace(name, 'inv.pdf', 'renamed.pdf') where name like '%inv.pdf';
do $$ begin assert exists (select 1 from security.file_scans where object_name like '%renamed.pdf'), 'move followed'; end $$;
delete from storage.objects where name like '%renamed.pdf';
do $$ begin assert (select deleted_at from security.file_scans where object_name like '%renamed.pdf') is not null, 'delete marked'; end $$;
alter table security.file_scans add constraint break_it check (file_name <> 'boom.pdf');
insert into storage.objects (bucket_id, name, metadata) values ('record-files', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/x/y/boom.pdf', '{}');
do $$ begin assert exists (select 1 from storage.objects where name like '%boom.pdf'), 'upload survived a tracking error'; end $$;
alter table security.file_scans drop constraint break_it;

-- stuck pending raises file_scan_failed; kick runs without pg_net secrets
insert into storage.objects (bucket_id, name, metadata) values ('bill-inbox', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/stuck.pdf', '{}');
update security.file_scans set created_at = now() - interval '1 hour' where status = 'pending';
select security.file_scan_kick();
do $$ begin assert (select count(*) from security.threat_alerts where rule = 'file_scan_failed') >= 1, 'stuck alert'; end $$;

select 'ALL 8680 CHECKS PASSED';
\i /tmp/8680_down.sql
do $$ begin assert to_regclass('security.file_scans') is null, 'rollback dropped'; end $$;
select 'ROLLBACK FILE OK';
rollback;
