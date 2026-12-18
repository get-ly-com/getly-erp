-- 8680: File scanning. Every file uploaded into a private company bucket (attachments, bills and receipts,
-- CVs, HR documents, supplier/seller papers, chat and docs files, site photos) is checked before anyone can
-- open or download it. A bad file is quarantined with a plain-English reason and raises a Threat watch alert;
-- owners see and handle it on Security > File scanning (frontend/pages/dashboard/security/file-scan.tsx).
--
-- How it fits together:
--   1. A trigger on storage.objects records every new object in a scanned bucket as 'pending'. A name that is
--      plainly dangerous (a program, a script, a disguised double extension) is quarantined right there,
--      without waiting for the scanner. The trigger never fails an upload: on any error it only warns, and the
--      sweep below picks the object up later.
--   2. A RESTRICTIVE select policy on storage.objects (file_scan_gate) hides objects whose scan is not
--      'clean'. Signed URLs and downloads go through that select, so pending and quarantined files cannot be
--      opened by anyone signed in or anonymous. Files uploaded before this migration have no scan row and
--      stay open until the sweep has checked them.
--   3. The scanner is the Next API route POST /api/security/file-scan (frontend/lib/fileScan.ts). The web app
--      calls it straight after each upload (lib/supabase.ts wraps storage upload); pg_cron wakes it every two
--      minutes for anything still pending (uploads made by servers, missed calls). It reads the bytes with the
--      service role, checks them in-process (no file content leaves our servers), and writes the result with
--      grc.file_scan_srv_record. Engines are pluggable: a self-hosted ClamAV (clamd) is used when
--      FILE_SCAN_CLAMD_HOST is set; nothing else is called.
--   4. security.file_hash_blocklist: SHA-256 hashes that are always quarantined. Owners add hashes from the
--      screen ("block this file everywhere"). Rows with source 'public_list' and no company are the hook for a
--      future import of a public malware-hash list (hash only, never file content). Nothing imports it yet.
--
-- A scanner failure never loses a file: it stays pending (still unopenable), attempts are counted, and after
-- 3 failed attempts, or 30 minutes pending, a 'file_scan_failed' alert is raised.
--
-- Reused: security.require_role (3100), security.threat_alerts (8600, rule check extended here, as 8650 did),
-- the per-bucket storage policies (record-files 883/901, discuss, docs, field, hr ...) which keep deciding who
-- may see a file; this gate only adds "and it has been checked". The dangerous-name list mirrors
-- chat.email_attachment_blocked (email attachments) plus web pages and macro-enabled Office files.
-- Wake-up: accounting.app_url() + einvoice.get_secret('einvoice_server_key') like crm.email_sync_kick (8450).
--
-- NOT APPLIED. Preview only. Before a live apply, smoke-test an upload, overwrite and signed URL on a Supabase
-- branch (the restrictive policy is new for storage.objects here), and set SUPABASE_SERVICE_ROLE_KEY on the
-- app, otherwise new uploads stay pending (and unopenable) until it is set.
-- Undo: supabase/rollback/8680_file_scan_down.sql

-- ---------------------------------------------------------------------------------------------------- tables

-- Which buckets are scanned. Public buckets (shop-media, doc-logos, social-media) are not listed: their files
-- are served by public URL, which no policy can stop. 'scorm' is not listed: course packages are HTML and
-- JavaScript by design and are served only through /api/scorm with their own checks.
create table if not exists security.file_scan_buckets (
  bucket_id text primary key check (length(bucket_id) between 1 and 100),
  label text not null check (length(label) between 1 and 120),
  max_bytes bigint not null default 104857600 check (max_bytes between 1024 and 1073741824),
  enabled boolean not null default true
);

insert into security.file_scan_buckets (bucket_id, label, max_bytes) values
  ('record-files',      'Files on customers, suppliers, deals, quotes, orders, items, bills and invoices', 104857600),
  ('hr-documents',      'HR documents and job applicants'' CVs', 104857600),
  ('hr-receipts',       'Expense receipts', 104857600),
  ('bill-inbox',        'Bill inbox (uploaded, emailed and WhatsApp bills)', 104857600),
  ('spend-receipts',    'Card spend receipts', 104857600),
  ('petty-cash',        'Petty cash receipts', 104857600),
  ('seller-kyc',        'Marketplace seller documents', 104857600),
  ('vendor-evidence',   'Supplier risk evidence', 104857600),
  ('discuss-files',     'Team chat files', 104857600),
  ('docs-files',        'Documents and e-signature files', 104857600),
  ('email-attachments', 'Email attachments', 104857600),
  ('field-photos',      'Field service photos and signatures', 104857600),
  ('site-diary',        'Site diary and contract files', 104857600),
  ('industry-records',  'Industry records and galleries', 104857600),
  ('project-files',     'Project files', 104857600),
  ('meeting-audio',     'Meeting recordings', 314572800)
on conflict (bucket_id) do nothing;

create table if not exists security.file_scans (
  id bigint generated always as identity primary key,
  tenant_id uuid references public.tenants(id) on delete cascade,
  bucket_id text not null,
  object_name text not null,
  object_id uuid,
  uploaded_by uuid,
  file_name text not null,
  size_bytes bigint,
  claimed_type text,
  detected_type text check (detected_type is null or length(detected_type) <= 40),
  sha256 text check (sha256 is null or sha256 ~ '^[0-9a-f]{64}$'),
  status text not null default 'pending' check (status in ('pending', 'clean', 'quarantined')),
  reason text check (reason is null or length(reason) <= 500),
  findings jsonb not null default '[]'::jsonb,
  engines text[] not null default '{}',
  attempts int not null default 0,
  last_error text check (last_error is null or length(last_error) <= 300),
  claimed_at timestamptz,
  scanned_at timestamptz,
  released_by uuid,
  released_at timestamptz,
  release_note text check (release_note is null or length(release_note) <= 500),
  deleted_at timestamptz,
  created_at timestamptz not null default now(),
  unique (bucket_id, object_name)
);
create index if not exists file_scans_pending on security.file_scans (created_at) where status = 'pending' and deleted_at is null;
create index if not exists file_scans_tenant_time on security.file_scans (tenant_id, created_at desc);
create index if not exists file_scans_sha on security.file_scans (sha256) where sha256 is not null;

create table if not exists security.file_hash_blocklist (
  id bigint generated always as identity primary key,
  sha256 text not null check (sha256 ~ '^[0-9a-f]{64}$'),
  tenant_id uuid references public.tenants(id) on delete cascade,      -- null = every company
  source text not null check (source in ('owner', 'public_list')),
  label text not null check (length(label) between 1 and 200),
  added_by uuid,
  created_at timestamptz not null default now()
);
create unique index if not exists file_hash_blocklist_one on security.file_hash_blocklist
  (sha256, coalesce(tenant_id, '00000000-0000-0000-0000-000000000000'::uuid));

alter table security.file_scan_buckets enable row level security;
alter table security.file_scans enable row level security;
alter table security.file_hash_blocklist enable row level security;
revoke all on security.file_scan_buckets, security.file_scans, security.file_hash_blocklist from public, anon, authenticated;

-- Threat watch alerts gain two kinds.
alter table security.threat_alerts drop constraint if exists threat_alerts_rule_check;
alter table security.threat_alerts add constraint threat_alerts_rule_check
  check (rule in ('new_country', 'odd_hours', 'impossible_travel', 'failed_logins',
                  'bulk_export', 'mass_delete', 'role_grant', 'login_rule',
                  'file_quarantined', 'file_scan_failed', 'connected_app'));

-- ---------------------------------------------------------------------------------------------------- helpers

-- Why a file name alone is dangerous, or null. Programs and scripts by their last extension (the email
-- attachment list, chat.email_attachment_blocked, plus web pages and macro-enabled Office files), a dangerous
-- extension hidden before a harmless one (invoice.exe.pdf), and right-to-left override characters that make
-- "cod.exe" display as "exe.doc".
create or replace function security.file_name_risk(p_name text)
returns text
language plpgsql
immutable
set search_path to ''
as $function$
declare
  v_name text := lower(coalesce(p_name, ''));
  v_base text := regexp_replace(v_name, '^.*/', '');
  v_parts text[];
  v_bad text := '^(exe|com|bat|cmd|scr|pif|msi|msp|msc|cpl|dll|sys|drv|ocx|vbs|vbe|js|jse|mjs|jar|wsf|wsh|ws|ps1|psm1|psd1|sh|bash|csh|ksh|app|apk|dmg|pkg|deb|rpm|run|bin|lnk|reg|hta|inf|scf|gadget|application|iso|img|vhd|vhdx|appx|msix|elf|command|action|workflow|html|htm|xhtml|shtml|mht|mhtml|svgz|docm|dotm|xlsm|xltm|xlam|pptm|potm|ppam|sldm)$';
  v_last text;
begin
  if v_base ~ '[‪-‮⁦-⁩]' then
    return 'The file name hides its real type with right-to-left characters, a common trick to disguise programs.';
  end if;
  v_base := regexp_replace(v_base, '[\s.]+$', '');
  v_parts := string_to_array(v_base, '.');
  if coalesce(array_length(v_parts, 1), 0) < 2 then return null; end if;
  v_last := v_parts[array_length(v_parts, 1)];
  if v_last ~ v_bad then
    return 'Files ending in .' || v_last || ' can run code on a computer (programs, scripts, web pages or Office files with macros), so they are not accepted.';
  end if;
  if array_length(v_parts, 1) >= 3
     and v_parts[array_length(v_parts, 1) - 1] ~ '^(exe|scr|bat|cmd|pif|vbs|vbe|js|jse|jar|wsf|hta|ps1|msi|lnk|dll|cpl|reg|apk|html|htm)$' then
    return 'The name has two extensions (.' || v_parts[array_length(v_parts, 1) - 1] || '.' || v_last
      || '), a common way to disguise a program as a document.';
  end if;
  return null;
end;
$function$;

-- The company a stored path belongs to: the first of its first two folders that is a company id
-- (<tenant>/... for most buckets, careers/<tenant>/... for job applications). Null when none is.
create or replace function security.file_scan_tenant(p_name text)
returns uuid
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_seg text;
  v_id uuid;
begin
  foreach v_seg in array (string_to_array(coalesce(p_name, ''), '/'))[1:2] loop
    if v_seg ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      select t.id into v_id from public.tenants t where t.id = v_seg::uuid;
      if v_id is not null then return v_id; end if;
    end if;
  end loop;
  return null;
end;
$function$;

-- Raise (or refresh) the Threat watch alert for one scan row. Internal.
create or replace function security.file_scan_alert(p_id bigint, p_rule text)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare
  s security.file_scans;
begin
  select * into s from security.file_scans where id = p_id;
  if s.id is null or s.tenant_id is null then return; end if;
  insert into security.threat_alerts (tenant_id, rule, severity, user_id, email, title, what, why, evidence, fingerprint, happened_at)
  values (s.tenant_id, p_rule,
          case when p_rule = 'file_quarantined' then 'high' else 'medium' end,
          s.uploaded_by, (select u.email::text from auth.users u where u.id = s.uploaded_by),
          case when p_rule = 'file_quarantined' then 'Dangerous file quarantined' else 'A file could not be checked' end,
          case when p_rule = 'file_quarantined'
               then '"' || s.file_name || '" was uploaded to ' || coalesce((select b.label from security.file_scan_buckets b where b.bucket_id = s.bucket_id), s.bucket_id)
                    || ' and quarantined. Nobody can open or download it.'
               else '"' || s.file_name || '" has not been checked yet after ' || s.attempts || ' attempt(s). It cannot be opened until it is.' end,
          coalesce(case when p_rule = 'file_quarantined' then s.reason else coalesce(s.last_error, 'The scanner has not picked it up.') end, 'No reason given.'),
          jsonb_build_array(jsonb_build_object('source', 'security.file_scans', 'id', s.id, 'bucket', s.bucket_id,
            'file', s.file_name, 'sha256', s.sha256, 'type', s.detected_type, 'findings', s.findings)),
          p_rule || ':' || s.id, now())
  on conflict (tenant_id, fingerprint) do update
    set what = excluded.what, why = excluded.why, evidence = excluded.evidence, happened_at = excluded.happened_at
    where security.threat_alerts.status = 'open';
end;
$function$;

-- ---------------------------------------------------------------------------------------------------- gate

-- True when the object may be read: no scan row (files from before 8680, unscanned buckets) or a clean one.
create or replace function security.file_scan_open(p_bucket text, p_name text)
returns boolean
language sql
stable
security definer
set search_path to ''
as $function$
  select not exists (select 1 from security.file_scans s
                      where s.bucket_id = p_bucket and s.object_name = p_name
                        and s.status <> 'clean' and s.deleted_at is null);
$function$;
grant execute on function security.file_scan_open(text, text) to anon, authenticated;

-- ---------------------------------------------------------------------------------------------------- trigger

-- Records new objects, follows moves and overwrites, and marks deletes. Never raises.
create or replace function security.file_scan_track()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_row jsonb;
  v_risk text;
  v_id bigint;
  v_owner uuid;
begin
  begin
    if tg_op = 'DELETE' then
      update security.file_scans set deleted_at = now()
       where bucket_id = old.bucket_id and object_name = old.name and deleted_at is null;
      return old;
    end if;
    if not exists (select 1 from security.file_scan_buckets b where b.bucket_id = new.bucket_id and b.enabled) then
      return new;
    end if;
    if tg_op = 'UPDATE' then
      if new.name is distinct from old.name or new.bucket_id is distinct from old.bucket_id then
        -- Moved or renamed: the scan follows the object.
        update security.file_scans set bucket_id = new.bucket_id, object_name = new.name
         where bucket_id = old.bucket_id and object_name = old.name;
      elsif to_jsonb(new)->>'version' is distinct from to_jsonb(old)->>'version' then
        -- Same name, new content (an overwrite): check it again.
        update security.file_scans
           set status = 'pending', reason = null, sha256 = null, detected_type = null, findings = '[]'::jsonb,
               engines = '{}', attempts = 0, claimed_at = null, scanned_at = null, last_error = null,
               released_by = null, released_at = null, release_note = null,
               size_bytes = (new.metadata->>'size')::bigint, claimed_type = left(new.metadata->>'mimetype', 100)
         where bucket_id = new.bucket_id and object_name = new.name
           and not (findings @> '[{"code":"dangerous_name"}]'::jsonb);
      else
        -- Metadata filled in after the insert: keep size and type current.
        update security.file_scans
           set size_bytes = coalesce((new.metadata->>'size')::bigint, size_bytes),
               claimed_type = coalesce(left(new.metadata->>'mimetype', 100), claimed_type)
         where bucket_id = new.bucket_id and object_name = new.name;
      end if;
      return new;
    end if;

    v_row := to_jsonb(new);
    begin
      v_owner := coalesce(nullif(v_row->>'owner_id', ''), v_row->>'owner')::uuid;
    exception when others then
      v_owner := null;
    end;
    v_risk := security.file_name_risk(new.name);
    insert into security.file_scans (tenant_id, bucket_id, object_name, object_id, uploaded_by, file_name, size_bytes,
                                     claimed_type, status, reason, findings, engines, scanned_at)
    values (security.file_scan_tenant(new.name), new.bucket_id, new.name, new.id, v_owner,
            left(regexp_replace(regexp_replace(new.name, '^.*/', ''), '^[0-9a-f-]{36}-', ''), 200),
            (new.metadata->>'size')::bigint, left(new.metadata->>'mimetype', 100),
            case when v_risk is null then 'pending' else 'quarantined' end, v_risk,
            case when v_risk is null then '[]'::jsonb
                 else jsonb_build_array(jsonb_build_object('code', 'dangerous_name', 'reason', v_risk)) end,
            case when v_risk is null then '{}'::text[] else array['name'] end,
            case when v_risk is null then null else now() end)
    on conflict (bucket_id, object_name) do update
      set status = excluded.status, reason = excluded.reason, findings = excluded.findings, engines = excluded.engines,
          scanned_at = excluded.scanned_at, deleted_at = null, sha256 = null, detected_type = null, attempts = 0,
          claimed_at = null, released_by = null, released_at = null, release_note = null,
          object_id = excluded.object_id, uploaded_by = excluded.uploaded_by, tenant_id = excluded.tenant_id,
          size_bytes = excluded.size_bytes, claimed_type = excluded.claimed_type, created_at = now()
    returning id into v_id;
    if v_risk is not null then perform security.file_scan_alert(v_id, 'file_quarantined'); end if;
  exception when others then
    raise warning 'file scan tracking failed for %/%: %', new.bucket_id, new.name, sqlerrm;
  end;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$function$;

drop trigger if exists file_scan_track on storage.objects;
create trigger file_scan_track after insert or update or delete on storage.objects
  for each row execute function security.file_scan_track();

drop policy if exists file_scan_gate on storage.objects;
create policy file_scan_gate on storage.objects as restrictive for select to anon, authenticated
  using (security.file_scan_open(bucket_id, name));

-- ---------------------------------------------------------------------------------------------------- scanner side

-- The scanner takes work. With a bucket and name: that one object, if it is pending (the call right after an
-- upload). Without: the oldest pending objects not taken in the last 5 minutes. Also tracks objects the trigger
-- missed. Service role only.
create or replace function grc.file_scan_srv_claim(p_bucket text default null, p_name text default null, p_limit int default 10)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_out jsonb;
begin
  if p_bucket is null then
    insert into security.file_scans (tenant_id, bucket_id, object_name, object_id, uploaded_by, file_name, size_bytes, claimed_type)
    select security.file_scan_tenant(o.name), o.bucket_id, o.name, o.id, null,
           left(regexp_replace(regexp_replace(o.name, '^.*/', ''), '^[0-9a-f-]{36}-', ''), 200),
           (o.metadata->>'size')::bigint, left(o.metadata->>'mimetype', 100)
      from storage.objects o
      join security.file_scan_buckets b on b.bucket_id = o.bucket_id and b.enabled
     where o.created_at >= (select coalesce(min(s.created_at), now()) from security.file_scans s)
       and not exists (select 1 from security.file_scans s where s.bucket_id = o.bucket_id and s.object_name = o.name)
     limit 200
    on conflict (bucket_id, object_name) do nothing;
  end if;

  with picked as (
    select s.id from security.file_scans s
     where s.status = 'pending' and s.deleted_at is null
       and (p_bucket is null or (s.bucket_id = p_bucket and s.object_name = p_name))
       and (p_bucket is not null or s.claimed_at is null or s.claimed_at < now() - interval '5 minutes')
     order by s.created_at
     limit greatest(1, least(coalesce(p_limit, 10), 50))
     for update skip locked
  ), taken as (
    update security.file_scans s set claimed_at = now(), attempts = s.attempts + 1
      from picked where s.id = picked.id
    returning s.id, s.bucket_id, s.object_name, s.file_name, s.claimed_type, s.attempts
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'bucket', t.bucket_id, 'name', t.object_name, 'file_name', t.file_name,
           'claimed_type', t.claimed_type, 'attempts', t.attempts,
           'max_bytes', (select b.max_bytes from security.file_scan_buckets b where b.bucket_id = t.bucket_id))), '[]'::jsonb)
    into v_out from taken t;
  return v_out;
end;
$function$;

-- The scanner's answer. p_status: clean | quarantined | error (error leaves it pending). A hash on the
-- blocklist always wins. Service role only.
create or replace function grc.file_scan_srv_record(
  p_id bigint, p_status text, p_detected_type text default null, p_sha256 text default null,
  p_reason text default null, p_findings jsonb default '[]'::jsonb, p_engines text[] default '{}', p_error text default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  s security.file_scans;
  v_sha text := nullif(lower(btrim(coalesce(p_sha256, ''))), '');
  v_block security.file_hash_blocklist;
  v_status text := p_status;
  v_reason text := nullif(left(btrim(coalesce(p_reason, '')), 500), '');
  v_findings jsonb := coalesce(p_findings, '[]'::jsonb);
begin
  if p_status is null or p_status not in ('clean', 'quarantined', 'error') then
    raise exception 'Status must be clean, quarantined or error';
  end if;
  if v_sha is not null and v_sha !~ '^[0-9a-f]{64}$' then raise exception 'Bad SHA-256'; end if;
  select * into s from security.file_scans where id = p_id for update;
  if s.id is null then raise exception 'Not found'; end if;
  if s.status <> 'pending' then
    return jsonb_build_object('id', s.id, 'status', s.status, 'reason', s.reason);
  end if;

  if p_status = 'error' then
    update security.file_scans set last_error = left(coalesce(p_error, 'The scanner failed'), 300) where id = s.id;
    if s.attempts >= 3 then perform security.file_scan_alert(s.id, 'file_scan_failed'); end if;
    return jsonb_build_object('id', s.id, 'status', 'pending', 'reason', 'This file is still being checked.');
  end if;

  if v_sha is not null then
    select * into v_block from security.file_hash_blocklist b
     where b.sha256 = v_sha and (b.tenant_id is null or b.tenant_id = s.tenant_id)
     order by b.tenant_id nulls first limit 1;
    if v_block.id is not null then
      v_status := 'quarantined';
      v_reason := 'This exact file is on the blocked list (' || v_block.label || ').';
      v_findings := v_findings || jsonb_build_array(jsonb_build_object('code', 'blocked_hash', 'reason', v_reason, 'source', v_block.source));
    end if;
  end if;
  if v_status = 'quarantined' and v_reason is null then v_reason := 'The file failed a safety check.'; end if;

  update security.file_scans
     set status = v_status, reason = case when v_status = 'quarantined' then v_reason end,
         detected_type = left(p_detected_type, 40), sha256 = v_sha,
         findings = v_findings, engines = coalesce(p_engines, '{}'), scanned_at = now(), last_error = null
   where id = s.id;
  if v_status = 'quarantined' then perform security.file_scan_alert(s.id, 'file_quarantined'); end if;
  return jsonb_build_object('id', s.id, 'status', v_status, 'reason', case when v_status = 'quarantined' then v_reason end);
end;
$function$;

-- pg_cron: alert on files pending 30+ minutes, and wake the scanner route when anything is pending.
create or replace function security.file_scan_kick()
returns boolean
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_id bigint;
  v_key text;
begin
  for v_id in select s.id from security.file_scans s
               where s.status = 'pending' and s.deleted_at is null and s.created_at < now() - interval '30 minutes' loop
    perform security.file_scan_alert(v_id, 'file_scan_failed');
  end loop;
  if not exists (select 1 from security.file_scans s where s.status = 'pending' and s.deleted_at is null) then
    return false;
  end if;
  if to_regprocedure('einvoice.get_secret(text)') is null or to_regprocedure('accounting.app_url()') is null
     or to_regnamespace('net') is null then
    return false;
  end if;
  execute 'select einvoice.get_secret($1)' into v_key using 'einvoice_server_key';
  if v_key is null then return false; end if;
  execute 'select net.http_post(url := accounting.app_url() || $1, headers := $2, body := $3, timeout_milliseconds := 55000)'
    using '/api/security/file-scan', jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', v_key), '{}'::jsonb;
  return true;
end;
$function$;

-- ---------------------------------------------------------------------------------------------------- page

create or replace function grc.file_scan_overview(p_tenant uuid, p_status text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_role text := security.require_role(p_tenant, array['owner', 'admin', 'compliance_officer']);
begin
  if p_status is not null and p_status not in ('pending', 'clean', 'quarantined') then
    raise exception 'Status must be pending, clean or quarantined';
  end if;
  return jsonb_build_object(
    'role', v_role,
    'counts', (select jsonb_build_object(
                 'pending', count(*) filter (where status = 'pending'),
                 'quarantined', count(*) filter (where status = 'quarantined'),
                 'clean_30d', count(*) filter (where status = 'clean' and created_at >= now() - interval '30 days'),
                 'released', count(*) filter (where released_at is not null))
                 from security.file_scans where tenant_id = p_tenant and deleted_at is null),
    'files', coalesce((
      select jsonb_agg(to_jsonb(f) order by f.created_at desc)
        from (select s.id, s.bucket_id, b.label as place, s.file_name, s.size_bytes, s.claimed_type, s.detected_type,
                     s.sha256, s.status, s.reason, s.findings, s.engines, s.attempts, s.last_error, s.scanned_at,
                     s.created_at, s.released_at, s.release_note,
                     (select u.email::text from auth.users u where u.id = s.uploaded_by) as uploaded_by,
                     (select u.email::text from auth.users u where u.id = s.released_by) as released_by,
                     exists (select 1 from security.file_hash_blocklist h
                              where h.sha256 = s.sha256 and (h.tenant_id is null or h.tenant_id = p_tenant)) as hash_blocked
                from security.file_scans s
                left join security.file_scan_buckets b on b.bucket_id = s.bucket_id
               where s.tenant_id = p_tenant and s.deleted_at is null
                 and (p_status is null or s.status = p_status)
               order by (s.status = 'quarantined') desc, s.created_at desc
               limit 200) f), '[]'::jsonb),
    'blocked_hashes', coalesce((
      select jsonb_agg(jsonb_build_object('id', h.id, 'sha256', h.sha256, 'label', h.label, 'created_at', h.created_at,
               'added_by', (select u.email::text from auth.users u where u.id = h.added_by)) order by h.created_at desc)
        from security.file_hash_blocklist h where h.tenant_id = p_tenant), '[]'::jsonb),
    'buckets', (select coalesce(jsonb_agg(jsonb_build_object('bucket', b.bucket_id, 'label', b.label, 'max_bytes', b.max_bytes) order by b.label), '[]'::jsonb)
                  from security.file_scan_buckets b where b.enabled)
  );
end;
$function$;

-- An owner who has checked a quarantined file can let it through, with a reason. Never programs, files blocked
-- by name, or blocked hashes.
create or replace function grc.file_scan_release(p_tenant uuid, p_id bigint, p_note text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  s security.file_scans;
  v_note text := nullif(left(btrim(coalesce(p_note, '')), 500), '');
begin
  perform security.require_role(p_tenant, array['owner']);
  if v_note is null or length(v_note) < 5 then raise exception 'Say why this file is safe'; end if;
  select * into s from security.file_scans where id = p_id and tenant_id = p_tenant for update;
  if s.id is null then raise exception 'Not found'; end if;
  if s.status <> 'quarantined' then raise exception 'Only quarantined files can be released'; end if;
  if s.detected_type in ('exe', 'elf', 'macho', 'script', 'lnk', 'class', 'iso')
     or s.findings @> '[{"code":"blocked_hash"}]'::jsonb or s.findings @> '[{"code":"dangerous_name"}]'::jsonb then
    raise exception 'Programs and blocked files can''t be released. Ask the sender for a safe copy.';
  end if;
  update security.file_scans set status = 'clean', released_by = auth.uid(), released_at = now(), release_note = v_note
   where id = s.id;
  update security.threat_alerts set status = 'acknowledged', status_note = 'File released: ' || v_note,
         status_by = auth.uid(), status_at = now()
   where tenant_id = p_tenant and fingerprint = 'file_quarantined:' || s.id and status = 'open';
  return jsonb_build_object('id', s.id, 'status', 'clean');
end;
$function$;

-- Check a file again (after a scanner fix, or a pending file stuck after errors).
create or replace function grc.file_scan_rescan(p_tenant uuid, p_id bigint)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  s security.file_scans;
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  select * into s from security.file_scans where id = p_id and tenant_id = p_tenant for update;
  if s.id is null then raise exception 'Not found'; end if;
  if s.findings @> '[{"code":"dangerous_name"}]'::jsonb then
    raise exception 'This file is blocked by its name, so checking it again would not change anything';
  end if;
  update security.file_scans
     set status = 'pending', reason = null, findings = '[]'::jsonb, engines = '{}', attempts = 0, claimed_at = null,
         scanned_at = null, last_error = null, released_by = null, released_at = null, release_note = null
   where id = s.id;
  return jsonb_build_object('id', s.id, 'status', 'pending');
end;
$function$;

-- Block this exact file for the whole company: its hash goes on the list and every copy is quarantined.
create or replace function grc.file_scan_block_hash(p_tenant uuid, p_id bigint, p_label text default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  s security.file_scans;
  v_id bigint;
  v_n int := 0;
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  select * into s from security.file_scans where id = p_id and tenant_id = p_tenant;
  if s.id is null then raise exception 'Not found'; end if;
  if s.sha256 is null then raise exception 'This file has not been read yet, so it has no fingerprint to block'; end if;
  insert into security.file_hash_blocklist (sha256, tenant_id, source, label, added_by)
  values (s.sha256, p_tenant, 'owner', coalesce(nullif(left(btrim(coalesce(p_label, '')), 200), ''), s.file_name), auth.uid())
  on conflict do nothing;
  for v_id in select x.id from security.file_scans x
               where x.tenant_id = p_tenant and x.sha256 = s.sha256 and x.status <> 'quarantined' and x.deleted_at is null loop
    update security.file_scans set status = 'quarantined', released_by = null, released_at = null, release_note = null,
           reason = 'This exact file was blocked by an owner (' || s.file_name || ').',
           findings = findings || jsonb_build_array(jsonb_build_object('code', 'blocked_hash', 'source', 'owner'))
     where id = v_id;
    perform security.file_scan_alert(v_id, 'file_quarantined');
    v_n := v_n + 1;
  end loop;
  return jsonb_build_object('blocked', true, 'quarantined', v_n);
end;
$function$;

create or replace function grc.file_scan_unblock_hash(p_tenant uuid, p_hash_id bigint)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
begin
  perform security.require_role(p_tenant, array['owner']);
  delete from security.file_hash_blocklist where id = p_hash_id and tenant_id = p_tenant;
  if not found then raise exception 'Not found'; end if;
  return jsonb_build_object('removed', true);
end;
$function$;

revoke all on function security.file_name_risk(text), security.file_scan_tenant(text), security.file_scan_alert(bigint, text),
  security.file_scan_track(), grc.file_scan_srv_claim(text, text, int),
  grc.file_scan_srv_record(bigint, text, text, text, text, jsonb, text[], text), security.file_scan_kick(),
  grc.file_scan_overview(uuid, text), grc.file_scan_release(uuid, bigint, text), grc.file_scan_rescan(uuid, bigint),
  grc.file_scan_block_hash(uuid, bigint, text), grc.file_scan_unblock_hash(uuid, bigint)
  from public, anon, authenticated;
grant execute on function grc.file_scan_srv_claim(text, text, int),
  grc.file_scan_srv_record(bigint, text, text, text, text, jsonb, text[], text) to service_role;
grant execute on function grc.file_scan_overview(uuid, text), grc.file_scan_release(uuid, bigint, text),
  grc.file_scan_rescan(uuid, bigint), grc.file_scan_block_hash(uuid, bigint, text), grc.file_scan_unblock_hash(uuid, bigint)
  to authenticated;
-- The gate runs inside storage policies as the caller's role.
grant usage on schema security to anon, authenticated, service_role;

-- ---------------------------------------------------------------------------------------------------- schedule

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    if not exists (select 1 from cron.job where jobname = 'file-scan-kick') then
      perform cron.schedule('file-scan-kick', '*/2 * * * *', 'select security.file_scan_kick()');
    end if;
  end if;
end $$;

notify pgrst, 'reload schema';
