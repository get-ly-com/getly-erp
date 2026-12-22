-- 8950 Backups: scheduled copies of a company's own data and files, sent to storage it chooses, with preview and restore.
--
-- What it reuses instead of building again:
--   * platform.trust_export_queries (every table that belongs to a company, child tables included) and
--     accounting.portability_secret_column (columns that must never leave: tokens, passwords, keys).
--   * Vault for destination passwords, sysadmin.server_key_check for the server's own key, pg_net + the wake key.
-- How a backup runs (the API route /api/backups/run does the work, one step per call):
--   1. scan     finds the tables that hold rows for this company. In pages: one transaction may not lock 2,800 tables.
--   2. capture  copies those rows into backup.chunks in ONE statement, so every table is from the same moment.
--   3. the route zips the rows and files, signs the contents list, encrypts if asked, and sends it.
-- How a restore runs: load rows -> compare (nothing changes yet, the owner sees the counts) -> owner confirms -> apply in
-- one transaction. Triggers are off while rows go back, so nothing is posted twice and no email goes out; links between
-- records are checked by backup.settle instead. Every row touched is kept for 7 days, so a restore can be undone.
-- Only files ErpJoy made and nobody changed can be restored (HMAC over the contents list).
--
-- Rollout: a server key named 'backups' (SERVER_KEY_BACKUPS) must exist before anything runs.
-- Undo: supabase/rollback/8950_backups_down.sql

create schema if not exists backup;
revoke all on schema backup from public, anon, authenticated;

-- ------------------------------------------------------------------ tables
create table if not exists backup.settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  prefix text not null default 'erpjoy' check (prefix ~ '^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$'),
  include_data boolean not null default true,
  include_files boolean not null default true,
  frequency text not null default 'off' check (frequency in ('off', '2h', '4h', '8h', '12h', 'daily', 'weekly', 'fortnightly', 'monthly')),
  run_time time not null default '02:00',
  weekday int not null default 1 check (weekday between 1 and 7),
  month_day int not null default 1 check (month_day between 1 and 31),
  timezone text not null default 'UTC',
  anchor date not null default current_date,
  keep_count int not null default 7 check (keep_count between 1 and 60),
  password_secret_id uuid,
  next_run_at timestamptz,
  updated_by uuid,
  updated_at timestamptz not null default now(),
  check (include_data or include_files)
);
create index if not exists backup_settings_due on backup.settings (next_run_at) where frequency <> 'off';

create table if not exists backup.destinations (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  kind text not null check (kind in ('erpjoy', 'ftp', 'sftp', 'webdav', 's3', 'email')),
  name text not null check (length(btrim(name)) between 1 and 80),
  config jsonb not null default '{}'::jsonb check (jsonb_typeof(config) = 'object'),
  secret_id uuid,
  secret_hint text,
  host_key text,                         -- SFTP: the server's fingerprint, remembered on first use
  enabled boolean not null default true,
  last_ok boolean,
  last_error text,
  last_used_at timestamptz,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists backup_destinations_tenant on backup.destinations (tenant_id);
create unique index if not exists backup_destinations_one_erpjoy on backup.destinations (tenant_id) where kind = 'erpjoy';

create table if not exists backup.runs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  reason text not null check (reason in ('manual', 'scheduled')),
  status text not null default 'queued' check (status in ('queued', 'working', 'done', 'partial', 'failed')),
  include_data boolean not null,
  include_files boolean not null,
  password_secret_id uuid,
  file_name text not null,
  bytes bigint,
  sha256 text,
  table_count int not null default 0,
  row_count bigint not null default 0,
  file_count int not null default 0,
  files_left_out int not null default 0,
  warnings text[] not null default '{}',
  error text,
  attempts int not null default 0,
  lease_until timestamptz,
  requested_by uuid,
  requested_email text,
  taken_at timestamptz,
  empty_tables text[] not null default '{}',         -- lists that held nothing: going back may empty these, and no list it has never heard of
  created_at timestamptz not null default now(),
  finished_at timestamptz
);
create index if not exists backup_runs_tenant on backup.runs (tenant_id, created_at desc);
create unique index if not exists backup_runs_one_open on backup.runs (tenant_id) where status in ('queued', 'working');

-- Tables found for a run (owner_id = run) or for the "now" side of a restore (owner_id = restore)
create table if not exists backup.table_list (
  owner_id uuid not null,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  tbl text not null,
  module text not null,
  how text not null,
  mode text not null check (mode in ('restore', 'add_only', 'copy_only')),
  row_count bigint not null,
  columns text[] not null,
  left_out text[] not null default '{}',
  select_sql text not null,
  primary key (owner_id, tbl)
);
create index if not exists backup_table_list_tenant on backup.table_list (tenant_id);

-- Rows on their way into a backup file. Unlogged: worthless after a crash, the run simply starts again.
create unlogged table if not exists backup.chunks (
  run_id uuid not null,
  seq bigint generated always as identity,
  tbl text not null,
  row_count int not null,
  lines text not null,
  primary key (run_id, seq)
);

create table if not exists backup.copies (
  id uuid primary key default gen_random_uuid(),
  run_id uuid not null references backup.runs(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  destination_id uuid references backup.destinations(id) on delete set null,
  kind text not null,
  name text not null,
  path text,
  status text not null check (status in ('stored', 'sent', 'failed', 'removed')),
  error text,
  created_at timestamptz not null default now(),
  unique (run_id, destination_id)
);
create index if not exists backup_copies_destination on backup.copies (destination_id, created_at desc);
create index if not exists backup_copies_tenant on backup.copies (tenant_id);

create table if not exists backup.restores (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  run_id uuid references backup.runs(id) on delete set null,
  upload_path text,
  file_name text not null,
  password_secret_id uuid,
  mode text not null check (mode in ('add', 'rewind')),
  modules text[] not null default '{}',              -- empty = every module in the backup
  include_files boolean not null default false,
  status text not null default 'checking' check (status in ('checking', 'ready', 'applying', 'done', 'failed', 'cancelled', 'undoing', 'undone')),
  taken_at timestamptz,
  empty_tables text[] not null default '{}',
  files_missing int not null default 0,
  files_restored int not null default 0,
  result jsonb,
  error text,
  attempts int not null default 0,
  lease_until timestamptz,
  requested_by uuid,
  requested_email text,
  created_at timestamptz not null default now(),
  confirmed_at timestamptz,
  finished_at timestamptz
);
create index if not exists backup_restores_tenant on backup.restores (tenant_id, created_at desc);
create unique index if not exists backup_restores_one_open on backup.restores (tenant_id) where status in ('checking', 'ready', 'applying', 'undoing');

create table if not exists backup.restore_tables (
  restore_id uuid not null references backup.restores(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  tbl text not null,
  module text not null,
  mode text not null,
  columns text[] not null,
  row_count bigint not null default 0,
  missing bigint not null default 0,
  changed bigint not null default 0,
  newer bigint not null default 0,
  goes_with bigint not null default 0,               -- history lines that leave with the newer records
  blocked bigint not null default 0,                 -- records that may not leave, so this list can't go back
  note text,
  primary key (restore_id, tbl)
);
create index if not exists backup_restore_tables_tenant on backup.restore_tables (tenant_id);

create unlogged table if not exists backup.restore_rows (
  restore_id uuid not null,
  tbl text not null,
  n bigint generated always as identity,
  row_data jsonb not null
);
create index if not exists backup_restore_rows_key on backup.restore_rows (restore_id, tbl);

-- What a restore touched, as it was before. Kept 7 days for "Undo this restore".
create table if not exists backup.undo_rows (
  restore_id uuid not null references backup.restores(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  tbl text not null,
  pk jsonb not null,
  action text not null check (action in ('added', 'changed', 'removed')),
  before jsonb,
  primary key (restore_id, tbl, pk)
);
create index if not exists backup_undo_rows_tenant on backup.undo_rows (tenant_id);

-- One-use passes: the browser asks for one as the signed-in person, the server spends it with its own key
create table if not exists backup.tickets (
  hash bytea primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  kind text not null check (kind in ('test', 'download', 'look', 'files')),
  subject uuid not null,
  can_write boolean not null default false,
  expires_at timestamptz not null,
  used_at timestamptz
);
create index if not exists backup_tickets_tenant on backup.tickets (tenant_id);
create index if not exists backup_tickets_expiry on backup.tickets (expires_at);

create table if not exists backup.log (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  at timestamptz not null default now(),
  level text not null default 'info' check (level in ('info', 'warn', 'error')),
  who text,
  run_id uuid,
  restore_id uuid,
  message text not null
);
create index if not exists backup_log_tenant on backup.log (tenant_id, at desc);

do $$
declare t text;
begin
  foreach t in array array['settings', 'destinations', 'runs', 'table_list', 'chunks', 'copies', 'restores', 'restore_tables', 'restore_rows', 'undo_rows', 'tickets', 'log'] loop
    execute format('alter table backup.%I enable row level security', t);
    execute format('revoke all on backup.%I from public, anon, authenticated', t);
  end loop;
  -- Signs the contents list of every backup; made once, never shown
  if not exists (select 1 from vault.secrets where name = 'backup_signing_key') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'backup_signing_key', 'Signs ErpJoy backup files (8950)');
  end if;
end $$;

-- Passwords leave the vault with the last thing that needs them: also when a whole company is deleted
create or replace function backup.drop_secret() returns trigger
language plpgsql security definer set search_path to '' as $$
declare v uuid := (to_jsonb(old)->>tg_argv[0])::uuid;
begin
  if v is not null and not exists (select 1 from backup.destinations where secret_id = v) and not exists (select 1 from backup.settings where password_secret_id = v)
     and not exists (select 1 from backup.runs where password_secret_id = v) and not exists (select 1 from backup.restores where password_secret_id = v) then
    delete from vault.secrets where id = v;
  end if;
  return null;
end $$;
-- The password typed for an uploaded file is only needed until its restore is over
create or replace function backup.forget_upload_password() returns trigger
language plpgsql set search_path to '' as $$
begin
  if new.upload_path is not null and new.status in ('done', 'failed', 'cancelled') then new.password_secret_id := null; end if;
  return new;
end $$;
create or replace trigger backup_secret after delete or update of secret_id on backup.destinations for each row execute function backup.drop_secret('secret_id');
create or replace trigger backup_secret after delete or update of password_secret_id on backup.settings for each row execute function backup.drop_secret('password_secret_id');
create or replace trigger backup_secret after delete on backup.runs for each row execute function backup.drop_secret('password_secret_id');
create or replace trigger backup_forget before update on backup.restores for each row execute function backup.forget_upload_password();
create or replace trigger backup_secret after delete or update on backup.restores for each row execute function backup.drop_secret('password_secret_id');

-- ------------------------------------------------------------------ small helpers
create or replace function backup.secret(p_id uuid) returns text
language sql stable security definer set search_path to '' as $$
  select decrypted_secret from vault.decrypted_secrets where id = p_id
$$;

create or replace function backup.note(p_tenant uuid, p_level text, p_message text, p_run uuid default null, p_restore uuid default null, p_who text default null)
returns void language sql security definer set search_path to '' as $$
  insert into backup.log (tenant_id, level, message, run_id, restore_id, who)
  values (p_tenant, p_level, left(p_message, 600), p_run, p_restore,
          coalesce(p_who, (select u.email from auth.users u where u.id = auth.uid())))
$$;

create or replace function backup.alert(p_tenant uuid, p_title text, p_body text, p_dedupe text)
returns void language sql security definer set search_path to '' as $$
  insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  select p_tenant, m.user_id, p_title, left(p_body, 400), '/dashboard/backups', p_dedupe
  from public.tenant_members m where m.tenant_id = p_tenant and m.role in ('owner', 'admin')
  on conflict (tenant_id, user_id, dedupe_key) where dedupe_key is not null do nothing
$$;

-- Owner or admin of the company, and allowed in by its access policy (hours, address, two-step sign-in)
create or replace function backup.need(p_tenant uuid, p_owner_only boolean default false)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  select m.role into v_role from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid();
  if v_role is null then raise exception 'Not found' using errcode = '42501'; end if;
  if v_role not in ('owner', 'admin') then raise exception 'Only an owner or admin can open backups' using errcode = '42501'; end if;
  if p_owner_only and v_role <> 'owner' then raise exception 'Only the company owner can do this'; end if;
  if access.policy_block(p_tenant) is not null then
    raise exception '%', access.deny_message(p_tenant, 'company.export') using errcode = '42501';
  end if;
  if platform.lifecycle_state(p_tenant) = 'deleted' then raise exception 'This company is closed'; end if;
  return v_role;
end $$;

create or replace function backup.need_server(p_key text) returns void
language plpgsql stable security definer set search_path to '' as $$
begin
  if sysadmin.server_key_check(p_key) is distinct from 'backups' then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
end $$;

-- 'schema.table' -> quoted. Names come from the catalogue or a signed backup, and are quoted all the same.
create or replace function backup.q(p_tbl text) returns text
language sql immutable set search_path to '' as $$
  select format('%I.%I', split_part(p_tbl, '.', 1), substr(p_tbl, strpos(p_tbl, '.') + 1))
$$;

-- Proof of what people decided, signed, agreed to or filed. No restore removes any of it, not even along with its record.
create or replace function backup.evidence(p_schema text, p_table text) returns boolean
language sql immutable set search_path to '' as $$
  select p_schema = 'einvoice' or p_table ~ '(approval_(history|log)|_audit|(^|_)consents|(^|_)signatures|sign_events|sign_signers|_filings|_submissions|trust_entries)$'
$$;

-- What a restore may do with a table.
--   restore    put rows back, change them back, and (going back in time) remove newer ones
--   add_only   only bring back rows that are gone: histories, and documents already filed with a tax authority
--   copy_only  in the backup to read, never written back: who may sign in, connections, ErpJoy's own records, and anything
--              that would send a message again
create or replace function backup.table_mode(p_schema text, p_table text) returns text
language sql immutable set search_path to '' as $$
  select case
    when p_schema in ('access', 'security', 'integrations', 'distribution', 'explain', 'platform', 'sysadmin', 'backup', 'mcp', 'temp_access') then 'copy_only'
    -- A read-once message must not open again, an own address must be proven again, and an alert must not be sent again
    when p_schema || '.' || p_table in ('chat.secure_messages', 'core.app_domains', 'core.pushover', 'core.pushover_log') then 'copy_only'
    when p_schema = 'public' and p_table in ('tenants', 'tenant_members', 'tenant_invites', 'tenant_member_lifecycle_events', 'switch_import_keys', 'mobile_sync_queue', 'onboarding_events') then 'copy_only'
    when p_table ~ '(outbox|queue|idempotency|oauth|token|secret|credential|webhook|_hooks$|_connections$|_connectors?$|^notifications?$|_notifications$|push_|scim_|sso_)' then 'copy_only'
    when p_table ~ '^(sends|audit_log|audit_seal|background_runs|shop_sessions|portal_sessions|punchout_sessions|data_exports|data_export_parts|kpi_history|status_checks)$' then 'copy_only'
    when p_table ~ '(_sends|_cache|audit_log)$' then 'copy_only'
    when backup.evidence(p_schema, p_table) or p_table ~ '((^|_)(logs?|history|events|usage)|_changes|_activity)$' then 'add_only'
    else 'restore' end
$$;

create or replace function backup.pk_cols(p_tbl text) returns text[]
language sql stable set search_path to '' as $$
  select array_agg(a.attname::text order by k.ord)
  from pg_catalog.pg_index i cross join lateral unnest(i.indkey) with ordinality k(attnum, ord)
  join pg_catalog.pg_attribute a on a.attrelid = i.indrelid and a.attnum = k.attnum
  where i.indrelid = to_regclass(backup.q(p_tbl)) and i.indisprimary
$$;

-- Rows that belong to two companies at once, like a request from one group company to another. Neither may change them alone.
create or replace function backup.shared(p_tbl text) returns boolean
language sql stable set search_path to '' as $$
  select not exists (select 1 from pg_catalog.pg_attribute a where a.attrelid = to_regclass(backup.q(p_tbl)) and a.attname = 'tenant_id' and not a.attisdropped)
     and (select count(*) from pg_catalog.pg_constraint c where c.contype = 'f' and c.conrelid = to_regclass(backup.q(p_tbl)) and c.confrelid = 'public.tenants'::regclass) > 1
$$;

-- Links and keys that can be switched off or used up. Putting an old row back would open them again.
create or replace function backup.opens_access(p_tbl text) returns boolean
language sql stable set search_path to '' as $$
  select coalesce(bool_or(a.attname in ('revoked_at', 'key_revoked_at')) and bool_or(a.attname in ('token', 'token_hash', 'key_hash', 'code_hash')), false)
      or coalesce(bool_or(a.attname = 'used_at') and bool_or(a.attname = 'token_hash'), false)
  from pg_catalog.pg_attribute a where a.attrelid = to_regclass(backup.q(p_tbl)) and a.attnum > 0 and not a.attisdropped
$$;

create or replace function backup.mode_of(p_tbl text) returns text
language sql stable set search_path to '' as $$
  select case when backup.pk_cols(p_tbl) is null or backup.shared(p_tbl) or backup.opens_access(p_tbl) then 'copy_only'
    else backup.table_mode(split_part(p_tbl, '.', 1), substr(p_tbl, strpos(p_tbl, '.') + 1)) end
$$;

-- One statement over a whole company locks every table in it and all their indexes. Stop before that could fill the lock
-- table, which would fail everybody's work and not only this.
create or replace function backup.need_room(p_tables text[]) returns void
language plpgsql stable set search_path to '' as $$
declare v_need bigint; v_all bigint := current_setting('max_locks_per_transaction')::bigint * (current_setting('max_connections')::bigint + current_setting('max_prepared_transactions')::bigint);
begin
  select count(*) + coalesce(sum((select count(*) from pg_catalog.pg_index i where i.indrelid = to_regclass(backup.q(t)))), 0) into v_need from unnest(p_tables) t;
  if v_need + (select count(*) from pg_catalog.pg_locks where pid <> pg_catalog.pg_backend_pid()) > v_all * 0.8 then raise exception 'ErpJoy is too busy for this right now. Try again in a little while.'; end if;
end $$;

-- The next time a schedule is due, strictly after p_after, in the company's own time zone
create or replace function backup.next_run(p_freq text, p_time time, p_weekday int, p_month_day int, p_tz text, p_anchor date, p_after timestamptz)
returns timestamptz language plpgsql stable set search_path to '' as $$
declare v_day date := (p_after at time zone p_tz)::date; d date; h int; v_step int; v_at timestamptz; v_last int;
begin
  if p_freq = 'off' then return null; end if;
  if p_freq in ('2h', '4h', '8h', '12h') then
    v_step := replace(p_freq, 'h', '')::int;
    -- The same clock times every day, one of them being the chosen time
    for i in 0..2 loop
      h := (extract(hour from p_time)::int) % v_step;
      while h < 24 loop
        v_at := ((v_day + i) + make_interval(hours => h, mins => extract(minute from p_time)::int)) at time zone p_tz;
        if v_at > p_after then return v_at; end if;
        h := h + v_step;
      end loop;
    end loop;
    return null;
  end if;
  for i in 0..63 loop
    d := v_day + i;
    v_last := extract(day from (date_trunc('month', d) + interval '1 month - 1 day'))::int;
    if p_freq = 'daily'
       or (p_freq = 'weekly' and extract(isodow from d)::int = p_weekday)
       or (p_freq = 'fortnightly' and extract(isodow from d)::int = p_weekday
           and (((d - (p_anchor - (extract(isodow from p_anchor)::int - 1))) / 7) % 2) = 0)
       or (p_freq = 'monthly' and extract(day from d)::int = least(p_month_day, v_last)) then
      v_at := (d + p_time) at time zone p_tz;
      if v_at > p_after then return v_at; end if;
    end if;
  end loop;
  return null;
end $$;

-- Wakes the API route that does the work (same wake key every scheduled route uses)
create or replace function backup.wake() returns boolean
language plpgsql security definer set search_path to '' as $$
declare k text := einvoice.get_secret('einvoice_server_key');
begin
  if k is null then return false; end if;
  perform net.http_post(url := accounting.app_url() || '/api/backups/run',
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Einvoice-Key', k),
    body := '{}'::jsonb, timeout_milliseconds := 5000);
  return true;
end $$;

create or replace function backup.new_run(p_tenant uuid, p_reason text, p_user uuid, p_email text)
returns uuid language plpgsql security definer set search_path to '' as $$
declare s backup.settings; v_id uuid := gen_random_uuid();
begin
  select * into s from backup.settings where tenant_id = p_tenant;
  if s.tenant_id is null then raise exception 'Choose your backup settings first'; end if;
  insert into backup.runs (id, tenant_id, reason, include_data, include_files, password_secret_id, file_name, requested_by, requested_email)
  values (v_id, p_tenant, p_reason, s.include_data, s.include_files, s.password_secret_id,
          s.prefix || '-' || to_char(now() at time zone s.timezone, 'YYYY-MM-DD-HH24MI') || '-' || left(v_id::text, 6)
            || case when s.password_secret_id is null then '.zip' else '.zip.enc' end,
          p_user, p_email)
  on conflict (tenant_id) where status in ('queued', 'working') do nothing;
  if not found then return null; end if;
  return v_id;
end $$;

-- Uploaded backups that are finished with: their restore is over, or none was started within a day
create or replace function backup.old_uploads() returns table (tenant_id uuid, path text)
language sql stable security definer set search_path to '' as $$
  select t.id, o.name from storage.objects o join public.tenants t on t.id::text = split_part(o.name, '/', 1)
  where o.bucket_id = 'company-backups' and split_part(o.name, '/', 2) = 'uploads'
    and not exists (select 1 from backup.restores r where r.upload_path = o.name and r.status in ('checking', 'ready', 'applying'))
    and (o.created_at < now() - interval '1 day' or exists (select 1 from backup.restores r where r.upload_path = o.name))
  limit 20
$$;

-- Every 5 minutes: queue what is due, clear what is old, wake the worker only when there is work
create or replace function backup.tick() returns text
language plpgsql security definer set search_path to '' as $$
declare s record; n int := 0;
begin
  for s in select * from backup.settings where frequency <> 'off' and next_run_at <= now()
           order by next_run_at limit 50 for update skip locked
  loop
    update backup.settings set next_run_at = backup.next_run(s.frequency, s.run_time, s.weekday, s.month_day, s.timezone, s.anchor, now())
     where tenant_id = s.tenant_id;
    if platform.lifecycle_state(s.tenant_id) is distinct from 'active' then continue; end if;
    if not exists (select 1 from backup.destinations d where d.tenant_id = s.tenant_id and d.enabled) then
      perform backup.note(s.tenant_id, 'warn', 'The scheduled backup was skipped: no storage is switched on.');
      continue;
    end if;
    if backup.new_run(s.tenant_id, 'scheduled', null, null) is not null then n := n + 1; end if;
  end loop;

  delete from backup.tickets where expires_at < now() - interval '1 hour';
  update backup.restores set status = 'cancelled', error = 'Not confirmed within 24 hours', finished_at = now()
   where status = 'ready' and created_at < now() - interval '24 hours';
  if extract(minute from now()) < 5 then
    delete from backup.restore_rows r where not exists (select 1 from backup.restores x where x.id = r.restore_id and x.status in ('checking', 'ready', 'applying'));
    delete from backup.chunks c where not exists (select 1 from backup.runs x where x.id = c.run_id and x.status = 'working');
    delete from backup.undo_rows u using backup.restores x where x.id = u.restore_id and x.status in ('done', 'undone', 'failed') and x.finished_at < now() - interval '7 days';
    delete from backup.log where at < now() - interval '1 year';
  end if;

  if exists (select 1 from backup.runs where status = 'queued' or (status = 'working' and lease_until < now()))
     or exists (select 1 from backup.restores where status in ('checking', 'applying', 'undoing') and coalesce(lease_until, '-infinity') < now())
     or exists (select 1 from backup.old_uploads()) then
    perform backup.wake();
    return 'woke';
  end if;
  return n::text;
end $$;

-- ------------------------------------------------------------------ finding and copying a company's tables
-- One page of the scan. Returns the last table looked at, or null when finished.
create or replace function backup.scan(p_owner uuid, p_tenant uuid, p_after text)
returns text language plpgsql security definer set search_path to '' set statement_timeout to '100s' as $$
declare q record; v_oid oid; v_n bigint; v_cols text[]; v_out text[]; v_last text := coalesce(p_after, '');
  v_until timestamptz := clock_timestamp() + interval '20 seconds'; v_done int := 0; v_empty text[] := '{}';
begin
  if p_after is null then
    delete from backup.table_list where owner_id = p_owner;
    update backup.runs set empty_tables = '{}' where id = p_owner;
  end if;
  for q in select x.*, x.schema_name || '.' || x.table_name as k from platform.trust_export_queries(p_tenant) x
           where not accounting.portability_skip_schema(x.schema_name) and x.schema_name <> 'backup'
             and (x.schema_name || '.' || x.table_name) collate "C" > v_last collate "C"
           order by (x.schema_name || '.' || x.table_name) collate "C"
  loop
    if v_done > 0 and (clock_timestamp() > v_until or platform.lock_heavy()) then
      update backup.runs set empty_tables = empty_tables || v_empty where id = p_owner;
      return v_last;
    end if;
    v_last := q.k; v_done := v_done + 1;
    v_oid := to_regclass(format('%I.%I', q.schema_name, q.table_name));
    -- Most tables are empty: a table with no pages needs no query
    if v_oid is null or ((select relkind from pg_catalog.pg_class where oid = v_oid) = 'r' and pg_catalog.pg_relation_size(v_oid) = 0) then v_empty := v_empty || q.k; continue; end if;
    execute format('select count(*) from (%s) s', q.select_sql) into v_n;
    if v_n = 0 then v_empty := v_empty || q.k; continue; end if;
    select coalesce(array_agg(a.attname::text order by a.attnum) filter (where not accounting.portability_secret_column(a.attname)), '{}'),
           coalesce(array_agg(a.attname::text order by a.attnum) filter (where accounting.portability_secret_column(a.attname)), '{}')
      into v_cols, v_out
      from pg_catalog.pg_attribute a where a.attrelid = v_oid and a.attnum > 0 and not a.attisdropped and a.attgenerated = '';
    insert into backup.table_list (owner_id, tenant_id, tbl, module, how, mode, row_count, columns, left_out, select_sql)
    values (p_owner, p_tenant, q.k, q.schema_name, q.how,
            backup.mode_of(q.k), v_n, v_cols, v_out, q.select_sql);
  end loop;
  update backup.runs set empty_tables = empty_tables || v_empty where id = p_owner;
  return null;
end $$;

-- Every row of the listed tables as JSON lines, about 1 MB per piece. STABLE on purpose: all the queries inside use the
-- snapshot of the statement that calls it, so the whole backup is one moment in time.
create or replace function backup.read_rows(p_run uuid)
returns table (tbl text, row_count int, lines text) language plpgsql stable security definer
set search_path to '' set timezone to 'UTC' as $$
declare t record;
begin
  for t in select * from backup.table_list l where l.owner_id = p_run order by l.tbl loop
    return query execute format(
      'select %L::text, count(*)::int, string_agg(j, E''\n'') from (select j, div(sum(length(j)) over (rows unbounded preceding), 1000000) as piece '
      || 'from (select (to_jsonb(q) - $1)::text as j from (%s) q) a) b group by piece', t.tbl, t.select_sql) using t.left_out;
  end loop;
end $$;

-- ------------------------------------------------------------------ files: one bucket, and passes that open one company's folder
insert into storage.buckets (id, name, public, file_size_limit) values ('company-backups', 'company-backups', false, 52428800)
on conflict (id) do nothing;

-- The server has no master key. It sends a short pass in a header; the pass opens only its own company's folder.
create or replace function backup.file_pass(p_name text, p_write boolean) returns boolean
language plpgsql stable security definer set search_path to '' as $$
declare v_pass text;
begin
  v_pass := nullif(current_setting('request.headers', true), '')::jsonb ->> 'x-backup-pass';
  if v_pass is null or length(v_pass) <> 64 then return false; end if;
  return exists (select 1 from backup.tickets t where t.hash = extensions.digest(v_pass, 'sha256') and t.kind = 'files'
    and t.expires_at > now() and (t.can_write or not p_write) and t.tenant_id::text = split_part(p_name, '/', 1));
exception when others then return false;
end $$;
create or replace function backup.owner_upload(p_name text) returns boolean
language sql stable security definer set search_path to '' as $$
  select p_name ~ '^[0-9a-f-]{36}/uploads/[0-9a-f-]{36}$' and exists (select 1 from public.tenant_members m
    where m.tenant_id::text = split_part(p_name, '/', 1) and m.user_id = auth.uid() and m.role = 'owner')
    -- Checked files are cleared away, so a pile of them means something is wrong
    and (select count(*) from storage.objects o where o.bucket_id = 'company-backups' and o.name like split_part(p_name, '/', 1) || '/uploads/%') < 5
$$;

drop policy if exists company_backups_pass_read on storage.objects;
create policy company_backups_pass_read on storage.objects for select to anon using (backup.file_pass(name, false));
drop policy if exists company_backups_pass_add on storage.objects;
create policy company_backups_pass_add on storage.objects for insert to anon with check (backup.file_pass(name, true));
drop policy if exists company_backups_pass_delete on storage.objects;
create policy company_backups_pass_delete on storage.objects for delete to anon using (bucket_id = 'company-backups' and backup.file_pass(name, true));
drop policy if exists company_backups_owner_upload on storage.objects;
create policy company_backups_owner_upload on storage.objects for insert to authenticated with check (bucket_id = 'company-backups' and backup.owner_upload(name));

create or replace function backup.new_pass(p_tenant uuid, p_kind text, p_subject uuid, p_write boolean, p_for interval) returns text
language plpgsql security definer set search_path to '' as $$
declare v text := encode(extensions.gen_random_bytes(32), 'hex');
begin
  insert into backup.tickets (hash, tenant_id, kind, subject, can_write, expires_at)
  values (extensions.digest(v, 'sha256'), p_tenant, p_kind, p_subject, p_write, now() + p_for);
  return v;
end $$;

do $$
declare f record;
begin
  -- Nothing in schema backup can be called from outside, except the two checks the storage rules run as the caller
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'backup' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
  end loop;
  grant usage on schema backup to anon, authenticated;
  grant execute on function backup.file_pass(text, boolean) to anon;
  grant execute on function backup.owner_upload(text) to authenticated;
end $$;
