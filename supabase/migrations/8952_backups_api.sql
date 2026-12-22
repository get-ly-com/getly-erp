-- 8952 Backups, part 3: the functions the screens call (as the signed-in person) and the ones the server calls (with its own
-- key, p_key). See 8950 for how it all fits together. Undo: supabase/rollback/8950_backups_down.sql

-- ------------------------------------------------------------------ screens
create or replace function core.backup_overview(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v_role text := backup.need(p_tenant);
begin
  return jsonb_build_object(
    'role', v_role,
    'company', (select t.name from public.tenants t where t.id = p_tenant),
    'settings', (select to_jsonb(s) - 'tenant_id' - 'password_secret_id' - 'updated_by' - 'anchor' || jsonb_build_object('has_password', s.password_secret_id is not null, 'run_time', to_char(s.run_time, 'HH24:MI'))
                 from backup.settings s where s.tenant_id = p_tenant),
    'destinations', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'kind', d.kind, 'name', d.name, 'config', d.config, 'secret_hint', d.secret_hint,
        'enabled', d.enabled, 'last_ok', d.last_ok, 'last_error', d.last_error, 'last_used_at', d.last_used_at) order by d.created_at)
      from backup.destinations d where d.tenant_id = p_tenant), '[]'::jsonb),
    'runs', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'reason', r.reason, 'status', r.status, 'file_name', r.file_name, 'bytes', r.bytes,
        'encrypted', r.password_secret_id is not null, 'include_data', r.include_data, 'include_files', r.include_files,
        'table_count', r.table_count, 'row_count', r.row_count, 'file_count', r.file_count, 'files_left_out', r.files_left_out, 'warnings', r.warnings,
        'error', r.error, 'requested_email', r.requested_email, 'taken_at', r.taken_at, 'created_at', r.created_at, 'finished_at', r.finished_at,
        'copies', coalesce((select jsonb_agg(jsonb_build_object('kind', c.kind, 'name', c.name, 'status', c.status, 'error', c.error) order by c.created_at)
                            from backup.copies c where c.run_id = r.id), '[]'::jsonb),
        'readable', exists (select 1 from backup.copies c where c.run_id = r.id and c.status = 'stored' and c.destination_id is not null)) order by r.created_at desc)
      from (select * from backup.runs where tenant_id = p_tenant order by created_at desc limit 60) r), '[]'::jsonb),
    'restores', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'file_name', x.file_name, 'mode', x.mode, 'modules', x.modules, 'include_files', x.include_files,
        'status', x.status, 'taken_at', x.taken_at, 'result', x.result, 'error', x.error, 'files_missing', x.files_missing, 'files_restored', x.files_restored,
        'requested_email', x.requested_email, 'created_at', x.created_at, 'finished_at', x.finished_at,
        'can_undo', x.status = 'done' and x.finished_at > now() - interval '7 days' and exists (select 1 from backup.undo_rows u where u.restore_id = x.id)) order by x.created_at desc)
      from (select * from backup.restores where tenant_id = p_tenant order by created_at desc limit 20) x), '[]'::jsonb));
end $$;

create or replace function core.backup_log(p_tenant uuid, p_before bigint default null) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform backup.need(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'at', l.at, 'level', l.level, 'who', l.who, 'message', l.message) order by l.id desc)
    from (select * from backup.log where tenant_id = p_tenant and (p_before is null or id < p_before) order by id desc limit 100) l), '[]'::jsonb);
end $$;

-- p_password: null keeps what is there, '' removes it, anything else replaces it
create or replace function core.backup_settings_save(p_tenant uuid, p_prefix text, p_include_data boolean, p_include_files boolean, p_frequency text,
  p_run_time text, p_weekday int, p_month_day int, p_timezone text, p_keep_count int, p_password text default null) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v_secret uuid; v_anchor date; v_time time; v_next timestamptz;
begin
  perform backup.need(p_tenant, true);
  if coalesce(p_prefix, '') !~ '^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$' then raise exception 'The file name start can use letters, numbers, - and _, up to 40 characters'; end if;
  if not (coalesce(p_include_data, false) or coalesce(p_include_files, false)) then raise exception 'Choose records, files or both'; end if;
  if coalesce(p_frequency, '') not in ('off', '2h', '4h', '8h', '12h', 'daily', 'weekly', 'fortnightly', 'monthly') then raise exception 'Choose how often to back up'; end if;
  if not exists (select 1 from pg_catalog.pg_timezone_names where name = p_timezone) then raise exception 'Choose a time zone'; end if;
  if coalesce(p_run_time, '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then raise exception 'Enter the time like 02:00'; end if;
  if coalesce(p_keep_count, 0) not between 1 and 60 then raise exception 'Keep between 1 and 60 backups'; end if;
  if coalesce(p_weekday, 0) not between 1 and 7 or coalesce(p_month_day, 0) not between 1 and 31 then raise exception 'Choose a day'; end if;
  if p_password is not null and p_password <> '' and length(p_password) < 12 then raise exception 'Use a password of at least 12 characters'; end if;
  v_time := p_run_time::time;
  select password_secret_id into v_secret from backup.settings where tenant_id = p_tenant;
  -- Old backups keep pointing at the password they were made with, so changing it never locks them
  if p_password = '' then v_secret := null;
  elsif p_password is not null then v_secret := vault.create_secret(p_password, 'backup_password_' || gen_random_uuid()::text, 'Backup file password (8950)'); end if;
  v_anchor := (now() at time zone p_timezone)::date;
  -- Fortnightly counts from the week of the first run
  if p_frequency = 'fortnightly' and backup.next_run('weekly', v_time, p_weekday, 1, p_timezone, v_anchor, now()) is not null then
    v_anchor := (backup.next_run('weekly', v_time, p_weekday, 1, p_timezone, v_anchor, now()) at time zone p_timezone)::date;
  end if;
  v_next := backup.next_run(p_frequency, v_time, p_weekday, p_month_day, p_timezone, v_anchor, now());
  insert into backup.settings as s (tenant_id, prefix, include_data, include_files, frequency, run_time, weekday, month_day, timezone, anchor, keep_count, password_secret_id, next_run_at, updated_by)
  values (p_tenant, p_prefix, coalesce(p_include_data, false), coalesce(p_include_files, false), p_frequency, v_time, p_weekday, p_month_day, p_timezone, v_anchor, p_keep_count, v_secret, v_next, auth.uid())
  on conflict (tenant_id) do update set prefix = excluded.prefix, include_data = excluded.include_data, include_files = excluded.include_files, frequency = excluded.frequency,
    run_time = excluded.run_time, weekday = excluded.weekday, month_day = excluded.month_day, timezone = excluded.timezone, anchor = excluded.anchor,
    keep_count = excluded.keep_count, password_secret_id = excluded.password_secret_id, next_run_at = excluded.next_run_at, updated_by = excluded.updated_by, updated_at = now();
  perform backup.note(p_tenant, 'info', 'Backup settings changed' || case when p_frequency = 'off' then '. The schedule is off.' else '.' end
    || case when p_password = '' then ' The file password was removed.' when p_password is not null then ' The file password was changed.' else '' end);
  return jsonb_build_object('next_run_at', v_next);
end $$;

create or replace function backup.clean_config(p_kind text, c jsonb) returns jsonb
language plpgsql immutable set search_path to '' as $$
declare h text := lower(btrim(coalesce(c->>'host', ''))); v_folder text := btrim(coalesce(c->>'folder', ''), ' '); v_port int; v_bad text;
begin
  if v_folder ~ '(^|/)\.\.(/|$)' or v_folder ~ '[[:cntrl:]\\]' or length(v_folder) > 200 then raise exception 'That folder name can''t be used'; end if;
  if p_kind in ('ftp', 'sftp') then
    if h !~ '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$' then raise exception 'Enter the server name, like backup.example.com'; end if;
    if coalesce(c->>'port', '') !~ '^[0-9]{1,5}$' or (c->>'port')::int not between 1 and 65535 then raise exception 'Enter a port number'; end if;
    v_port := (c->>'port')::int;
    if btrim(coalesce(c->>'user', '')) = '' then raise exception 'Enter the user name'; end if;
    return jsonb_build_object('host', h, 'port', v_port, 'user', left(btrim(c->>'user'), 200), 'folder', v_folder)
      || case p_kind when 'ftp' then jsonb_build_object('secure', coalesce((c->>'secure')::boolean, true))
                     else jsonb_build_object('auth', case when c->>'auth' = 'key' then 'key' else 'password' end) end;
  elsif p_kind = 'webdav' then
    v_bad := integrations.url_problem(btrim(c->>'url'));
    if v_bad is not null then raise exception '%', v_bad; end if;
    return jsonb_build_object('url', rtrim(btrim(c->>'url'), '/'), 'user', left(btrim(coalesce(c->>'user', '')), 200), 'folder', v_folder);
  elsif p_kind = 's3' then
    if btrim(coalesce(c->>'endpoint', '')) <> '' then
      v_bad := integrations.url_problem(btrim(c->>'endpoint'));
      if v_bad is not null then raise exception '%', v_bad; end if;
    end if;
    if coalesce(c->>'bucket', '') !~ '^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$' then raise exception 'Enter the bucket name'; end if;
    if coalesce(c->>'region', '') !~ '^[a-z0-9-]{2,30}$' then raise exception 'Enter the region, like eu-west-1'; end if;
    if coalesce(c->>'access_key', '') !~ '^[A-Za-z0-9_-]{8,128}$' then raise exception 'Enter the access key ID'; end if;
    return jsonb_build_object('endpoint', rtrim(btrim(coalesce(c->>'endpoint', '')), '/'), 'bucket', c->>'bucket', 'region', c->>'region', 'access_key', c->>'access_key', 'folder', v_folder);
  elsif p_kind = 'email' then
    if lower(btrim(coalesce(c->>'to', ''))) !~ '^[^@[:space:]<>",;]+@[^@[:space:]<>",;]+\.[^@[:space:]<>",;]+$' then raise exception 'Enter one email address'; end if;
    return jsonb_build_object('to', lower(btrim(c->>'to')));
  end if;
  return '{}'::jsonb;
end $$;

create or replace function core.backup_destination_save(p_tenant uuid, p_id uuid, p_kind text, p_name text, p_config jsonb, p_secret text, p_enabled boolean) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare d backup.destinations; v_config jsonb; v_secret uuid; v_id uuid := p_id; v_same boolean;
begin
  perform backup.need(p_tenant, true);
  if coalesce(demo.is_demo_tenant(p_tenant), false) and p_kind <> 'erpjoy' then raise exception 'The demo company can only use ErpJoy storage'; end if;
  if coalesce(btrim(p_name), '') = '' or length(btrim(p_name)) > 80 then raise exception 'Give this storage a name of up to 80 characters'; end if;
  if p_kind is null or p_kind not in ('erpjoy', 'ftp', 'sftp', 'webdav', 's3', 'email') then raise exception 'Choose a kind of storage'; end if;
  if p_id is not null then
    select * into d from backup.destinations where id = p_id and tenant_id = p_tenant for update;
    if d.id is null then raise exception 'Not found'; end if;
    if d.kind <> p_kind then raise exception 'Add a new storage instead of changing its kind'; end if;
  elsif (select count(*) from backup.destinations where tenant_id = p_tenant) >= 10 then raise exception 'You can have up to 10 storage places';
  end if;
  v_config := backup.clean_config(p_kind, coalesce(p_config, '{}'::jsonb));
  v_same := d.id is not null and (d.config - 'folder' - 'secure') = (v_config - 'folder' - 'secure') and not (coalesce((d.config->>'secure')::boolean, false) and not coalesce((v_config->>'secure')::boolean, false));
  if p_kind in ('ftp', 'sftp', 's3') or (p_kind = 'webdav' and v_config->>'user' <> '') then
    if coalesce(p_secret, '') = '' then
      -- A saved password is never sent to a different server, or over a less safe connection
      if d.secret_id is null or not v_same then raise exception 'Enter the password or key'; end if;
      v_secret := d.secret_id;
    else
      if length(p_secret) > 20000 then raise exception 'That key is too long'; end if;
      v_secret := vault.create_secret(p_secret, 'backup_destination_' || gen_random_uuid()::text, 'Backup storage password (8950)');
      if d.secret_id is not null then delete from vault.secrets where id = d.secret_id; end if;
    end if;
  end if;
  if p_id is null then
    if p_kind = 'erpjoy' and exists (select 1 from backup.destinations where tenant_id = p_tenant and kind = 'erpjoy') then raise exception 'ErpJoy storage is already in the list'; end if;
    insert into backup.destinations (tenant_id, kind, name, config, secret_id, secret_hint, enabled, created_by)
    values (p_tenant, p_kind, btrim(p_name), v_config, v_secret, case when v_secret is not null then 'saved' end, coalesce(p_enabled, true), auth.uid()) returning id into v_id;
    perform backup.alert(p_tenant, 'New backup storage added', 'Backups can now be sent to "' || btrim(p_name) || '". If this was not expected, check Backups.', 'backup-dest-' || v_id);
  else
    update backup.destinations set name = btrim(p_name), config = v_config, secret_id = v_secret, enabled = coalesce(p_enabled, true),
      host_key = case when d.config->>'host' is distinct from v_config->>'host' or d.config->>'port' is distinct from v_config->>'port' then null else host_key end,
      last_ok = case when v_same and coalesce(p_secret, '') = '' then last_ok end, last_error = null where id = p_id;
  end if;
  perform backup.note(p_tenant, 'info', 'Storage "' || btrim(p_name) || '" was ' || case when p_id is null then 'added.' else 'changed.' end);
  return jsonb_build_object('id', v_id);
end $$;

-- Forgets the storage and its password. Files already there stay there.
create or replace function core.backup_destination_delete(p_tenant uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare d backup.destinations;
begin
  perform backup.need(p_tenant, true);
  select * into d from backup.destinations where id = p_id and tenant_id = p_tenant for update;
  if d.id is null then raise exception 'Not found'; end if;
  if d.kind = 'erpjoy' and exists (select 1 from backup.copies where destination_id = d.id and status = 'stored') then
    raise exception 'ErpJoy storage still holds backups. Switch it off instead.';
  end if;
  if d.secret_id is not null then delete from vault.secrets where id = d.secret_id; end if;
  delete from backup.destinations where id = p_id;
  perform backup.note(p_tenant, 'warn', 'Storage "' || d.name || '" was removed.');
  return jsonb_build_object('ok', true);
end $$;

-- "Trust this server again" after its SFTP key changed for a good reason
create or replace function core.backup_destination_forget_key(p_tenant uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path to '' as $$
begin
  perform backup.need(p_tenant, true);
  update backup.destinations set host_key = null, last_error = null where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Not found'; end if;
  perform backup.note(p_tenant, 'warn', 'The remembered SFTP server key was cleared.');
  return jsonb_build_object('ok', true);
end $$;

create or replace function core.backup_run_now(p_tenant uuid) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform backup.need(p_tenant);
  if not exists (select 1 from backup.destinations where tenant_id = p_tenant and enabled) then raise exception 'Switch on at least one storage first'; end if;
  if (select count(*) from backup.runs where tenant_id = p_tenant and reason = 'manual' and created_at > now() - interval '1 hour') >= 6 then
    raise exception 'You can start 6 backups an hour. Try again a little later.';
  end if;
  v_id := backup.new_run(p_tenant, 'manual', auth.uid(), (select u.email from auth.users u where u.id = auth.uid()));
  if v_id is null then raise exception 'A backup is already being made'; end if;
  perform backup.wake();
  return jsonb_build_object('id', v_id);
end $$;

-- What is inside one backup, by module and list
create or replace function core.backup_contents(p_tenant uuid, p_run uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform backup.need(p_tenant);
  if not exists (select 1 from backup.runs where id = p_run and tenant_id = p_tenant) then raise exception 'Not found'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('tbl', l.tbl, 'module', l.module, 'module_label', accounting.portability_module_label(l.module),
      'rows', l.row_count, 'left_out', l.left_out, 'mode', l.mode) order by accounting.portability_module_label(l.module), l.tbl)
    from backup.table_list l where l.owner_id = p_run and l.tenant_id = p_tenant), '[]'::jsonb);
end $$;

create or replace function core.backup_pass(p_tenant uuid, p_kind text, p_id uuid) returns text
language plpgsql security definer set search_path to '' as $$
begin
  perform backup.need(p_tenant, p_kind = 'test');
  if p_kind = 'test' and not exists (select 1 from backup.destinations where id = p_id and tenant_id = p_tenant) then raise exception 'Not found'; end if;
  if p_kind in ('download', 'look') and not exists (select 1 from backup.runs where id = p_id and tenant_id = p_tenant) then raise exception 'Not found'; end if;
  if p_kind is null or p_kind not in ('test', 'download', 'look') then raise exception 'Not found'; end if;
  if (select count(*) from backup.tickets where tenant_id = p_tenant and kind = p_kind and expires_at > now() - interval '3 minutes') >= 40 then raise exception 'Too many tries. Wait a few minutes.'; end if;
  if p_kind = 'download' then
    perform backup.note(p_tenant, 'info', 'Backup ' || (select file_name from backup.runs where id = p_id) || ' was downloaded.', p_id);
    insert into access.events (tenant_id, user_id, kind, detail) values (p_tenant, auth.uid(), 'backup_downloaded', jsonb_build_object('run', p_id));
  end if;
  return backup.new_pass(p_tenant, p_kind, p_id, false, interval '2 minutes');
end $$;

-- Starts the check. Nothing changes until core.backup_restore_confirm.
create or replace function core.backup_restore_start(p_tenant uuid, p_run uuid, p_upload text, p_file_name text, p_password text, p_mode text) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare r backup.runs; v_id uuid; v_secret uuid;
begin
  perform backup.need(p_tenant, true);
  if p_mode is null or p_mode not in ('add', 'rewind') then raise exception 'Choose how to restore'; end if;
  if exists (select 1 from backup.restores where tenant_id = p_tenant and status in ('checking', 'ready', 'applying', 'undoing')) then raise exception 'Finish or cancel the restore that is already open'; end if;
  if p_run is not null then
    select * into r from backup.runs where id = p_run and tenant_id = p_tenant and status not in ('queued', 'working');
    if r.id is null then raise exception 'That backup can''t be restored'; end if;
    if not exists (select 1 from backup.copies where run_id = p_run and status = 'stored' and destination_id is not null) then
      raise exception 'ErpJoy can''t reach a copy of this backup. Upload the file instead.';
    end if;
    if p_mode = 'rewind' and not r.include_data then raise exception 'That backup holds files only, so there are no records to go back to. Choose "Bring back deleted records" to get the files.'; end if;
    v_secret := r.password_secret_id;
  else
    if coalesce(p_upload, '') !~ ('^' || p_tenant::text || '/uploads/[0-9a-f-]{36}$') then raise exception 'Upload the backup file first'; end if;
    if coalesce(p_password, '') <> '' then v_secret := vault.create_secret(p_password, 'backup_password_' || gen_random_uuid()::text, 'Backup upload password (8950)'); end if;
  end if;
  insert into backup.restores (tenant_id, run_id, upload_path, file_name, password_secret_id, mode, requested_by, requested_email)
  values (p_tenant, p_run, case when p_run is null then p_upload end, left(coalesce(r.file_name, nullif(btrim(p_file_name), ''), 'uploaded file'), 200), v_secret, p_mode, auth.uid(),
          (select u.email from auth.users u where u.id = auth.uid())) returning id into v_id;
  perform backup.note(p_tenant, 'info', 'Checking what a restore from ' || left(coalesce(r.file_name, p_file_name, 'an uploaded file'), 200) || ' would change.', p_run, v_id);
  perform backup.wake();
  return jsonb_build_object('id', v_id);
end $$;

create or replace function core.backup_restore_view(p_tenant uuid, p_restore uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare x backup.restores;
begin
  perform backup.need(p_tenant);
  select * into x from backup.restores where id = p_restore and tenant_id = p_tenant;
  if x.id is null then raise exception 'Not found'; end if;
  return jsonb_build_object('id', x.id, 'status', x.status, 'mode', x.mode, 'file_name', x.file_name, 'taken_at', x.taken_at, 'files_missing', x.files_missing, 'files_restored', x.files_restored,
    'error', x.error, 'result', x.result,
    'tables', coalesce((select jsonb_agg(jsonb_build_object('tbl', t.tbl, 'module', t.module, 'module_label', accounting.portability_module_label(t.module), 'mode', t.mode,
        'rows', t.row_count, 'missing', t.missing, 'changed', t.changed, 'newer', t.newer, 'goes_with', t.goes_with, 'blocked', t.blocked, 'note', t.note) order by accounting.portability_module_label(t.module), t.tbl)
      from backup.restore_tables t where t.restore_id = p_restore), '[]'::jsonb));
end $$;

create or replace function core.backup_restore_confirm(p_tenant uuid, p_restore uuid, p_modules text[], p_files boolean, p_company text) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare x backup.restores;
begin
  perform backup.need(p_tenant, true);
  select * into x from backup.restores where id = p_restore and tenant_id = p_tenant for update;
  if x.id is null then raise exception 'Not found'; end if;
  if x.status <> 'ready' then raise exception 'This restore is not waiting for you'; end if;
  if lower(btrim(coalesce(p_company, ''))) <> lower(btrim((select name from public.tenants where id = p_tenant))) then raise exception 'Type your company name exactly to confirm'; end if;
  if cardinality(coalesce(p_modules, '{}')) = 0 and not coalesce(p_files, false) then raise exception 'Choose at least one part to restore'; end if;
  update backup.restores set status = 'applying', modules = case when cardinality(coalesce(p_modules, '{}')) = 0 then array['-'] else p_modules end,
    include_files = coalesce(p_files, false), confirmed_at = now(), attempts = 0, lease_until = null, requested_by = auth.uid(),
    requested_email = (select u.email from auth.users u where u.id = auth.uid()) where id = p_restore;
  insert into access.events (tenant_id, user_id, kind, detail) values (p_tenant, auth.uid(), 'backup_restore_confirmed', jsonb_build_object('restore', p_restore, 'file', x.file_name, 'mode', x.mode, 'modules', p_modules));
  perform backup.note(p_tenant, 'warn', 'Restore from ' || x.file_name || ' was confirmed.', x.run_id, p_restore);
  perform backup.wake();
  return jsonb_build_object('ok', true);
end $$;

create or replace function core.backup_restore_cancel(p_tenant uuid, p_restore uuid) returns jsonb
language plpgsql security definer set search_path to '' as $$
begin
  perform backup.need(p_tenant, true);
  update backup.restores set status = 'cancelled', finished_at = now() where id = p_restore and tenant_id = p_tenant and status in ('checking', 'ready');
  if not found then raise exception 'This restore can''t be cancelled now'; end if;
  perform backup.note(p_tenant, 'info', 'The restore was cancelled. Nothing was changed.', null, p_restore);
  return jsonb_build_object('ok', true);
end $$;

create or replace function core.backup_restore_undo(p_tenant uuid, p_restore uuid) returns jsonb
language plpgsql security definer set search_path to '' as $$
begin
  perform backup.need(p_tenant, true);
  if exists (select 1 from backup.restores where tenant_id = p_tenant and status in ('checking', 'ready', 'applying', 'undoing')) then raise exception 'Finish or cancel the restore that is already open'; end if;
  if exists (select 1 from backup.restores a join backup.restores b on b.tenant_id = a.tenant_id and b.status = 'done' and b.finished_at > a.finished_at where a.id = p_restore and a.tenant_id = p_tenant) then
    raise exception 'Undo the newer restore first';
  end if;
  update backup.restores set status = 'undoing', attempts = 0, lease_until = null, error = null
   where id = p_restore and tenant_id = p_tenant and status = 'done' and finished_at > now() - interval '7 days'
     and exists (select 1 from backup.undo_rows u where u.restore_id = p_restore);
  if not found then raise exception 'This restore can''t be undone any more'; end if;
  insert into access.events (tenant_id, user_id, kind, detail) values (p_tenant, auth.uid(), 'backup_restore_undo', jsonb_build_object('restore', p_restore));
  perform backup.note(p_tenant, 'warn', 'Undoing a restore.', null, p_restore);
  perform backup.wake();
  return jsonb_build_object('ok', true);
end $$;

-- ------------------------------------------------------------------ server (p_key = SERVER_KEY_BACKUPS)
create or replace function backup.destination_doc(d backup.destinations) returns jsonb
language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('id', d.id, 'kind', d.kind, 'name', d.name, 'config', d.config, 'secret', backup.secret(d.secret_id), 'host_key', d.host_key)
$$;

-- Ends a run with what was really stored. Returns the older copies that can go now.
create or replace function backup.close_run(p_run uuid, p_error text) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare r backup.runs; s backup.settings; v_good int; v_bad int; v_status text; v_old jsonb;
begin
  select * into r from backup.runs where id = p_run and status = 'working' for update;
  if r.id is null then return '[]'::jsonb; end if;
  select count(*) filter (where status in ('stored', 'sent')), count(*) filter (where status = 'failed') into v_good, v_bad from backup.copies where run_id = p_run;
  v_status := case when v_good = 0 then 'failed' when p_error is not null or v_bad > 0 or r.files_left_out > 0 then 'partial' else 'done' end;
  update backup.runs set status = v_status, error = left(coalesce(p_error, case when v_good = 0 then 'It could not be saved to any storage.' end), 400), finished_at = now(), lease_until = null
   where id = p_run returning * into r;
  delete from backup.chunks where run_id = p_run;
  perform backup.note(r.tenant_id, case v_status when 'done' then 'info' when 'partial' then 'warn' else 'error' end,
    'Backup ' || r.file_name || case v_status when 'done' then ' finished: ' when 'partial' then ' finished with problems: ' else ' failed: ' end
      || case when v_status = 'failed' then r.error else r.row_count || ' records and ' || r.file_count || ' files.' || coalesce(' ' || r.error, '') end, p_run);
  if v_status <> 'done' then
    perform backup.alert(r.tenant_id, case v_status when 'failed' then 'A backup failed' else 'A backup finished with problems' end, r.file_name || '. ' || coalesce(r.error, 'Open Backups to see which part.'), 'backup-fail-' || r.id);
  end if;
  -- Copies past the number to keep, in the storages this backup reached. The newest complete one with records and the newest
  -- complete one with files always stay, however many incomplete ones came after. ErpJoy storage holds 5.
  select * into s from backup.settings where tenant_id = r.tenant_id;
  select coalesce(jsonb_agg(jsonb_build_object('id', z.id, 'path', z.path, 'destination', backup.destination_doc(d))), '[]'::jsonb) into v_old
    from (select y.*, min(y.n) filter (where y.whole and y.include_data) over w as best_data, min(y.n) filter (where y.whole and y.include_files) over w as best_files
          from (select c.id, c.path, c.destination_id, u.include_data, u.include_files, u.status in ('done', 'partial') and u.files_left_out = 0 as whole,
                       row_number() over (partition by c.destination_id order by c.created_at desc, c.id) as n
                from backup.copies c join backup.runs u on u.id = c.run_id where c.tenant_id = r.tenant_id and c.status = 'stored') y
          window w as (partition by y.destination_id)) z
    join backup.destinations d on d.id = z.destination_id
   where exists (select 1 from backup.copies c where c.run_id = p_run and c.destination_id = d.id and c.status = 'stored')
     and z.n > case when d.kind = 'erpjoy' then least(coalesce(s.keep_count, 5), 5) else coalesce(s.keep_count, 7) end
     and z.n is distinct from z.best_data and z.n is distinct from z.best_files;
  return v_old;
end $$;

-- One job, held for 10 minutes. A job that dies three times is marked failed.
create or replace function planning.backup_srv_claim(p_key text) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare r backup.runs; x backup.restores; f record;
begin
  perform backup.need_server(p_key);
  -- A backup that already reached a storage is finished as it is. Starting over would make a second, different file under one name.
  for f in select r1.id, r1.tenant_id from backup.runs r1 where r1.status = 'working' and r1.lease_until < now()
             and exists (select 1 from backup.copies c where c.run_id = r1.id and c.status in ('stored', 'sent')) for update skip locked loop
    insert into backup.copies (run_id, tenant_id, destination_id, kind, name, status, error)
    select f.id, f.tenant_id, d.id, d.kind, d.name, 'failed', 'It did not answer in time' from backup.destinations d where d.tenant_id = f.tenant_id and d.enabled
    on conflict (run_id, destination_id) do nothing;
    perform backup.close_run(f.id, 'It stopped before every storage had its copy.');
  end loop;
  for f in update backup.runs set status = 'failed', error = 'The backup stopped three times before it finished.', finished_at = now()
           where status = 'working' and lease_until < now() and attempts >= 3 returning * loop
    perform backup.note(f.tenant_id, 'error', 'Backup ' || f.file_name || ' failed: it stopped three times before it finished.', f.id);
    perform backup.alert(f.tenant_id, 'A backup failed', f.file_name || ' did not finish.', 'backup-fail-' || f.id);
  end loop;
  for f in update backup.restores set status = case when status = 'undoing' or result is not null then 'done' else 'failed' end,
             error = 'It stopped three times before it finished. ' || case when status = 'applying' and result is not null then 'The records are back, but some files may still be missing.' else 'Nothing was changed.' end, finished_at = coalesce(finished_at, now())
           where status in ('checking', 'applying', 'undoing') and lease_until < now() and attempts >= 3 returning * loop
    perform backup.note(f.tenant_id, 'error', 'Restore from ' || f.file_name || ': ' || f.error, f.run_id, f.id);
    delete from backup.restore_rows where restore_id = f.id;
  end loop;

  select * into x from backup.restores where status in ('checking', 'applying', 'undoing') and coalesce(lease_until, '-infinity') < now()
    order by created_at limit 1 for update skip locked;
  if x.id is not null then
    update backup.restores set lease_until = now() + interval '10 minutes', attempts = attempts + 1 where id = x.id;
    return jsonb_build_object('type', 'restore', 'id', x.id, 'tenant', x.tenant_id, 'step', x.status, 'mode', x.mode, 'include_files', x.include_files, 'modules', x.modules, 'run', x.run_id,
      'upload_path', x.upload_path, 'file_name', x.file_name, 'password', backup.secret(x.password_secret_id), 'applied', x.result is not null,
      'pass', backup.new_pass(x.tenant_id, 'files', x.id, true, interval '10 minutes'),
      'copies', coalesce((select jsonb_agg(jsonb_build_object('path', c.path, 'destination', backup.destination_doc(d)) order by (d.kind = 'erpjoy') desc)
        from backup.copies c join backup.destinations d on d.id = c.destination_id where c.run_id = x.run_id and c.status = 'stored'), '[]'::jsonb));
  end if;

  select * into r from backup.runs where status = 'queued' or (status = 'working' and lease_until < now()) order by created_at limit 1 for update skip locked;
  if r.id is null then return null; end if;
  update backup.runs set status = 'working', lease_until = now() + interval '10 minutes', attempts = attempts + 1 where id = r.id;
  delete from backup.chunks where run_id = r.id;
  return jsonb_build_object('type', 'run', 'id', r.id, 'tenant', r.tenant_id, 'company', (select name from public.tenants where id = r.tenant_id),
    'file_name', r.file_name, 'include_data', r.include_data, 'include_files', r.include_files, 'password', backup.secret(r.password_secret_id), 'encrypted', r.password_secret_id is not null,
    'pass', backup.new_pass(r.tenant_id, 'files', r.id, true, interval '10 minutes'),
    'destinations', coalesce((select jsonb_agg(backup.destination_doc(d) order by d.created_at) from backup.destinations d where d.tenant_id = r.tenant_id and d.enabled
      and not exists (select 1 from backup.copies c where c.run_id = r.id and c.destination_id = d.id and c.status in ('stored', 'sent'))), '[]'::jsonb));
end $$;

create or replace function planning.backup_srv_scan(p_key text, p_type text, p_id uuid, p_after text) returns text
language plpgsql security definer set search_path to '' set statement_timeout to '100s' as $$
declare v_tenant uuid;
begin
  perform backup.need_server(p_key);
  if p_type = 'run' then select tenant_id into v_tenant from backup.runs where id = p_id and status = 'working';
  else select tenant_id into v_tenant from backup.restores where id = p_id and status in ('checking', 'applying'); end if;
  if v_tenant is null then raise exception 'That job is not open'; end if;
  return backup.scan(p_id, v_tenant, p_after);
end $$;

create or replace function planning.backup_srv_capture(p_key text, p_run uuid) returns jsonb
language plpgsql security definer set search_path to '' set statement_timeout to '110s' as $$
declare v_bytes bigint; v_rows bigint; v_tables int;
begin
  perform backup.need_server(p_key);
  if not exists (select 1 from backup.runs where id = p_run and status = 'working') then raise exception 'That job is not open'; end if;
  perform backup.need_room(array(select tbl from backup.table_list where owner_id = p_run));
  delete from backup.chunks where run_id = p_run;
  insert into backup.chunks (run_id, tbl, row_count, lines) select p_run, x.tbl, x.row_count, x.lines from backup.read_rows(p_run) x;
  select coalesce(sum(length(lines)), 0), coalesce(sum(row_count), 0), count(distinct tbl) into v_bytes, v_rows, v_tables from backup.chunks where run_id = p_run;
  -- The list now says exactly what is in the file
  update backup.table_list l set row_count = coalesce((select sum(c.row_count) from backup.chunks c where c.run_id = p_run and c.tbl = l.tbl), 0) where l.owner_id = p_run;
  delete from backup.table_list where owner_id = p_run and row_count = 0;
  update backup.runs set taken_at = now(), row_count = v_rows, table_count = v_tables where id = p_run;
  return jsonb_build_object('bytes', v_bytes, 'rows', v_rows, 'taken_at', now(), 'last', (select max(seq) from backup.chunks where run_id = p_run),
    'empty', (select to_jsonb(empty_tables) from backup.runs where id = p_run),
    'tables', coalesce((select jsonb_agg(jsonb_build_object('tbl', tbl, 'module', module, 'mode', mode, 'rows', row_count, 'columns', columns, 'left_out', left_out) order by tbl)
      from backup.table_list where owner_id = p_run), '[]'::jsonb));
end $$;

create or replace function planning.backup_srv_chunks(p_key text, p_run uuid, p_after bigint) returns table (seq bigint, tbl text, row_count int, lines text)
language plpgsql stable security definer set search_path to '' set statement_timeout to '60s' as $$
begin
  perform backup.need_server(p_key);
  return query select c.seq, c.tbl, c.row_count, c.lines from (select x.seq, x.tbl, x.row_count, x.lines, sum(length(x.lines)) over (order by x.seq) - length(x.lines) as before
      from (select * from backup.chunks y where y.run_id = p_run and y.seq > coalesce(p_after, 0) order by y.seq limit 40) x) c
    where c.before < 8000000 order by c.seq;
end $$;

-- The company's uploaded files (its own backups are not backed up again)
create or replace function planning.backup_srv_files(p_key text, p_run uuid) returns jsonb
language plpgsql stable security definer set search_path to '' set statement_timeout to '60s' as $$
declare v_tenant uuid;
begin
  perform backup.need_server(p_key);
  select tenant_id into v_tenant from backup.runs where id = p_run;
  return coalesce((select jsonb_agg(jsonb_build_object('bucket', o.bucket_id, 'path', o.name, 'size', coalesce((o.metadata->>'size')::bigint, 0), 'type', o.metadata->>'mimetype') order by o.bucket_id, o.name)
    from storage.objects o where o.bucket_id <> 'company-backups' and o.name like v_tenant::text || '/%'), '[]'::jsonb);
end $$;

create or replace function planning.backup_srv_sign(p_key text, p_tenant uuid, p_digest text) returns text
language plpgsql stable security definer set search_path to '' as $$
begin
  perform backup.need_server(p_key);
  if p_digest !~ '^[0-9a-f]{64}$' then raise exception 'Bad digest'; end if;
  return encode(extensions.hmac(p_tenant::text || ':' || p_digest, (select decrypted_secret from vault.decrypted_secrets where name = 'backup_signing_key'), 'sha256'), 'hex');
end $$;

-- Before anything is sent: what the one file of this backup is, so every copy can be checked against it
create or replace function planning.backup_srv_made(p_key text, p_run uuid, p_bytes bigint, p_sha256 text, p_files int, p_left_out int, p_warnings text[]) returns void
language plpgsql security definer set search_path to '' as $$
begin
  perform backup.need_server(p_key);
  update backup.runs set bytes = p_bytes, sha256 = p_sha256, file_count = coalesce(p_files, 0), files_left_out = coalesce(p_left_out, 0), warnings = coalesce(p_warnings, '{}')
   where id = p_run and status = 'working';
  if not found then raise exception 'That job is not open'; end if;
end $$;

create or replace function planning.backup_srv_copy(p_key text, p_run uuid, p_destination uuid, p_status text, p_path text, p_error text, p_host_key text) returns void
language plpgsql security definer set search_path to '' as $$
declare r backup.runs; d backup.destinations;
begin
  perform backup.need_server(p_key);
  select * into r from backup.runs where id = p_run;
  select * into d from backup.destinations where id = p_destination and tenant_id = r.tenant_id;
  if d.id is null then return; end if;
  insert into backup.copies (run_id, tenant_id, destination_id, kind, name, path, status, error)
  values (p_run, r.tenant_id, d.id, d.kind, d.name, p_path, p_status, left(p_error, 400))
  on conflict (run_id, destination_id) do update set path = excluded.path, status = excluded.status, error = excluded.error, created_at = now();
  update backup.destinations set last_ok = p_status in ('stored', 'sent'), last_error = left(p_error, 400), last_used_at = now(), host_key = coalesce(host_key, p_host_key) where id = d.id;
  if p_status = 'failed' then
    perform backup.note(r.tenant_id, 'error', 'Could not send ' || r.file_name || ' to "' || d.name || '": ' || coalesce(p_error, 'no reason given'), p_run);
  else
    perform backup.note(r.tenant_id, 'info', r.file_name || ' was ' || case when p_status = 'sent' then 'emailed through "' else 'saved to "' end || d.name || '".', p_run);
  end if;
end $$;

create or replace function planning.backup_srv_copy_removed(p_key text, p_copy uuid) returns void
language plpgsql security definer set search_path to '' as $$
begin
  perform backup.need_server(p_key);
  update backup.copies set status = 'removed' where id = p_copy;
end $$;

create or replace function planning.backup_srv_finish(p_key text, p_run uuid, p_error text) returns jsonb
language plpgsql security definer set search_path to '' as $$
begin
  perform backup.need_server(p_key);
  return backup.close_run(p_run, p_error);
end $$;

-- Uploaded backups to clear away, each with a pass for its company's folder. Only the storage service can delete a file.
create or replace function planning.backup_srv_old_uploads(p_key text) returns jsonb
language plpgsql security definer set search_path to '' as $$
begin
  perform backup.need_server(p_key);
  return coalesce((select jsonb_agg(jsonb_build_object('tenant', u.tenant_id, 'path', u.path, 'pass', backup.new_pass(u.tenant_id, 'files', u.tenant_id, true, interval '5 minutes'))) from backup.old_uploads() u), '[]'::jsonb);
end $$;

-- Spends a one-use pass from core.backup_pass
create or replace function planning.backup_srv_open(p_key text, p_pass text, p_kind text) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare t backup.tickets; r backup.runs; d backup.destinations;
begin
  perform backup.need_server(p_key);
  update backup.tickets set used_at = now() where hash = extensions.digest(coalesce(p_pass, ''), 'sha256') and kind = p_kind and used_at is null and expires_at > now() and kind <> 'files' returning * into t;
  if t.hash is null then raise exception 'That link has run out. Try again.'; end if;
  if p_kind = 'test' then
    select * into d from backup.destinations where id = t.subject;
    return jsonb_build_object('tenant', t.tenant_id, 'destination', backup.destination_doc(d), 'pass', backup.new_pass(t.tenant_id, 'files', t.subject, true, interval '2 minutes'));
  end if;
  select * into r from backup.runs where id = t.subject;
  return jsonb_build_object('tenant', t.tenant_id, 'run', r.id, 'file_name', r.file_name, 'sha256', r.sha256, 'password', backup.secret(r.password_secret_id),
    'pass', backup.new_pass(t.tenant_id, 'files', r.id, false, interval '5 minutes'),
    'copies', coalesce((select jsonb_agg(jsonb_build_object('path', c.path, 'destination', backup.destination_doc(x)) order by (x.kind = 'erpjoy') desc)
      from backup.copies c join backup.destinations x on x.id = c.destination_id where c.run_id = r.id and c.status = 'stored'), '[]'::jsonb));
end $$;

create or replace function planning.backup_srv_tested(p_key text, p_destination uuid, p_ok boolean, p_error text, p_host_key text) returns void
language plpgsql security definer set search_path to '' as $$
begin
  perform backup.need_server(p_key);
  update backup.destinations set last_ok = p_ok, last_error = left(p_error, 400), last_used_at = now(), host_key = coalesce(host_key, case when p_ok then p_host_key end) where id = p_destination;
end $$;

-- Email goes out the way every other ErpJoy email does. Returns the request to look up with the next function.
create or replace function planning.backup_srv_email(p_key text, p_destination uuid, p_file_name text, p_content text, p_encrypted boolean) returns bigint
language plpgsql security definer set search_path to '' set statement_timeout to '60s' as $$
declare d backup.destinations; v_company text; api_key text := einvoice.get_secret('resend_api_key'); sender text := einvoice.get_secret('reminder_email_from'); v_id bigint;
begin
  perform backup.need_server(p_key);
  select * into d from backup.destinations where id = p_destination and kind = 'email';
  if d.id is null then raise exception 'Not found'; end if;
  if api_key is null or sender is null then raise exception 'Email sending isn''t set up yet'; end if;
  if coalesce(demo.is_demo_tenant(d.tenant_id), false) then raise exception 'Emails aren''t sent from the demo company'; end if;
  select name into v_company from public.tenants where id = d.tenant_id;
  v_id := net.http_post(url := 'https://api.resend.com/emails',
    headers := jsonb_build_object('Authorization', 'Bearer ' || api_key, 'Content-Type', 'application/json'),
    body := jsonb_strip_nulls(jsonb_build_object('from', '"' || replace(left(coalesce(v_company, 'ErpJoy'), 80), '"', '') || '" <' || sender || '>', 'to', jsonb_build_array(d.config->>'to'),
      'subject', case when p_content is null then 'ErpJoy backup test: ' else 'Backup of ' end || left(coalesce(v_company, 'your company'), 100),
      'text', case when p_content is null then 'Backups of ' || coalesce(v_company, 'your company') || ' will be sent to this address. Nothing else to do.'
        else 'The backup ' || p_file_name || ' is attached.' || chr(10) || chr(10) || 'It holds private company records, so keep it somewhere safe.'
          || case when p_encrypted then ' It opens only with your backup password.' else '' end || chr(10) || 'To restore it, open ErpJoy > Backups > Restore and upload the file.' end,
      'attachments', case when p_content is not null then jsonb_build_array(jsonb_build_object('filename', p_file_name, 'content', p_content)) end)),
    timeout_milliseconds := 60000);
  return v_id;
end $$;

create or replace function planning.backup_srv_email_answer(p_key text, p_request bigint) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform backup.need_server(p_key);
  return (select jsonb_build_object('status', h.status_code, 'error', h.error_msg) from net._http_response h where h.id = p_request);
end $$;

create or replace function planning.backup_srv_restore_tables(p_key text, p_restore uuid, p_tables jsonb, p_empty jsonb, p_records boolean, p_taken_at timestamptz) returns void
language plpgsql security definer set search_path to '' as $$
declare v_tenant uuid; v_mode text;
begin
  perform backup.need_server(p_key);
  select tenant_id, mode into v_tenant, v_mode from backup.restores where id = p_restore and status in ('checking', 'applying');
  if v_tenant is null then raise exception 'That job is not open'; end if;
  if v_mode = 'rewind' and p_records is not true then raise exception 'That backup holds files only, so there are no records to go back to. Choose "Bring back deleted records" to get the files.'; end if;
  delete from backup.restore_rows where restore_id = p_restore;
  delete from backup.restore_tables where restore_id = p_restore;
  update backup.restores set taken_at = p_taken_at, empty_tables = array(select jsonb_array_elements_text(coalesce(p_empty, '[]'::jsonb))) where id = p_restore;
  -- The rule for each table is today's rule, not the one written in the file
  insert into backup.restore_tables (restore_id, tenant_id, tbl, module, mode, columns, row_count)
  select p_restore, v_tenant, t->>'tbl', split_part(t->>'tbl', '.', 1),
    backup.mode_of(t->>'tbl'),
    array(select jsonb_array_elements_text(t->'columns')), (t->>'rows')::bigint
  from jsonb_array_elements(p_tables) t;
end $$;

create or replace function planning.backup_srv_restore_rows(p_key text, p_restore uuid, p_tbl text, p_lines text) returns void
language plpgsql security definer set search_path to '' set statement_timeout to '60s' as $$
declare x backup.restores; v_has_tenant boolean;
begin
  perform backup.need_server(p_key);
  select * into x from backup.restores where id = p_restore and status in ('checking', 'applying');
  if x.id is null then raise exception 'That job is not open'; end if;
  select 'tenant_id' = any(columns) into v_has_tenant from backup.restore_tables where restore_id = p_restore and tbl = p_tbl and mode <> 'copy_only';
  if v_has_tenant is null then return; end if;
  if v_has_tenant and exists (select 1 from unnest(string_to_array(p_lines, E'\n')) l where l <> '' and (l::jsonb->>'tenant_id') is distinct from x.tenant_id::text) then
    raise exception 'That backup holds another company''s records';
  end if;
  insert into backup.restore_rows (restore_id, tbl, row_data) select p_restore, p_tbl, l::jsonb from unnest(string_to_array(p_lines, E'\n')) l where l <> '';
end $$;

-- p_files: what the backup holds, as "bucket/path". Counts those that are gone.
create or replace function planning.backup_srv_files_missing(p_key text, p_restore uuid, p_files jsonb) returns jsonb
language plpgsql security definer set search_path to '' set statement_timeout to '60s' as $$
declare v_tenant uuid; v_out jsonb;
begin
  perform backup.need_server(p_key);
  select tenant_id into v_tenant from backup.restores where id = p_restore;
  select coalesce(jsonb_agg(f), '[]'::jsonb) into v_out from jsonb_array_elements(p_files) f
   where split_part(f->>'path', '/', 1) = v_tenant::text and f->>'bucket' <> 'company-backups' and exists (select 1 from storage.buckets b where b.id = f->>'bucket')
     and not exists (select 1 from storage.objects o where o.bucket_id = f->>'bucket' and o.name = f->>'path');
  update backup.restores set files_missing = jsonb_array_length(v_out) where id = p_restore and status = 'checking';
  return v_out;
end $$;

create or replace function planning.backup_srv_restore_step(p_key text, p_restore uuid, p_step text, p_files int default 0, p_error text default null) returns jsonb
language plpgsql security definer set search_path to '' set statement_timeout to '110s' set lock_timeout to '20s' as $$
declare x backup.restores; v jsonb; v_seen jsonb;
begin
  perform backup.need_server(p_key);
  select * into x from backup.restores where id = p_restore for update;
  if p_step = 'compare' and x.status in ('checking', 'applying') then
    select jsonb_object_agg(tbl, changed + newer) into v_seen from backup.restore_tables where restore_id = p_restore;
    perform backup.compare(p_restore);
    if x.status = 'checking' then update backup.restores set status = 'ready', lease_until = null, attempts = 0 where id = p_restore;
    -- The owner agreed to the numbers on the screen. If more would change now, they look again.
    elsif x.mode = 'rewind' and exists (select 1 from backup.restore_tables t where t.restore_id = p_restore and t.mode = 'restore' and t.module = any(x.modules)
            and t.changed + t.newer > coalesce((v_seen->>t.tbl)::bigint, 0)) then
      update backup.restores set status = 'ready', lease_until = null, attempts = 0, confirmed_at = null, error = 'Records were added or changed since you checked. Nothing was changed yet. Look at the numbers again.' where id = p_restore;
      perform backup.note(x.tenant_id, 'warn', 'The restore from ' || x.file_name || ' was held back: records changed since it was checked. Nothing was changed.', x.run_id, p_restore, x.requested_email);
      v := jsonb_build_object('again', true);
    end if;
  elsif p_step = 'apply' and x.status = 'applying' then
    -- Saved with the change itself, so a second try knows the records are already back
    if x.result is null then
      v := case when x.modules = array['-'] then '{}'::jsonb else backup.apply(p_restore) end;
      update backup.restores set result = v where id = p_restore;
    end if;
  elsif p_step = 'done' and x.status = 'applying' then
    update backup.restores set status = 'done', files_restored = p_files, error = p_error, lease_until = null, finished_at = now() where id = p_restore;
    delete from backup.restore_rows where restore_id = p_restore;
    perform backup.note(x.tenant_id, 'warn', 'Restore from ' || x.file_name || ' finished: ' || coalesce(x.result->>'added', '0') || ' records brought back, ' || coalesce(x.result->>'changed', '0')
      || ' changed back, ' || coalesce(x.result->>'removed', '0') || ' newer ones removed, ' || p_files || ' files brought back.', x.run_id, p_restore, x.requested_email);
    perform backup.alert(x.tenant_id, 'A restore finished', 'Records were restored from ' || x.file_name || ' by ' || coalesce(x.requested_email, 'the owner') || '.', 'backup-restore-' || p_restore);
  elsif p_step = 'undo' and x.status = 'undoing' then
    v := backup.undo(p_restore);
    update backup.restores set status = 'undone', lease_until = null, finished_at = now() where id = p_restore;
    perform backup.note(x.tenant_id, 'warn', 'The restore from ' || x.file_name || ' was undone.', x.run_id, p_restore, x.requested_email);
  elsif p_step = 'fail' and x.status in ('checking', 'applying', 'undoing') then
    -- Records already back stay back and can still be undone; a failed undo leaves the restore as it was
    update backup.restores set status = case when x.status = 'undoing' or x.result is not null then 'done' else 'failed' end, error = left(p_error, 600), lease_until = null, finished_at = case when x.status = 'undoing' then finished_at else now() end where id = p_restore;
    delete from backup.restore_rows where restore_id = p_restore;
    perform backup.note(x.tenant_id, 'error', case when x.status = 'undoing' then 'The undo failed: ' else 'The restore failed: ' end || coalesce(p_error, 'no reason given'), x.run_id, p_restore, x.requested_email);
  end if;
  -- The pass goes when the job is over. After the second look at confirm it is still needed, to bring the files back.
  if p_step in ('done', 'undo', 'fail') or (v ? 'again') then delete from backup.tickets where subject = p_restore and kind = 'files'; end if;
  return coalesce(v, '{}'::jsonb);
end $$;

do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('core', 'planning') and p.proname like 'backup\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    execute format('grant execute on function %s to %s', f.sig, case when f.proname like 'backup\_srv\_%' then 'anon' else 'authenticated' end);
  end loop;
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'backup' and p.proname in ('clean_config', 'destination_doc', 'close_run') loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
  end loop;
  -- Offset minutes, so it does not start with the other 5-minute jobs
  perform cron.schedule('company-backups', '3,8,13,18,23,28,33,38,43,48,53,58 * * * *', 'select backup.tick()');
end $$;
notify pgrst, 'reload schema';
