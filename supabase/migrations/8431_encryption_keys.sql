-- 8431 Encryption settings and key rotation log.
--
-- One screen that says how company data is protected at rest, and a register of the company's own encryption keys
-- with an append-only log of every rotation.
--
--   at rest      the platform facts (database disk, backups and file storage are AES-256 encrypted by the host;
--                stored secrets sit in Supabase Vault). Shown as fixed facts, not settings anyone can turn off.
--   key register name, what it protects, algorithm, where the key lives (vault / provider KMS / HSM / other),
--                how often it should rotate. Only metadata: no key material is ever stored or returned here.
--   due          rules: overdue when last rotation + rotation days has passed; due soon within 14 days;
--                retired keys are never due. Each row carries a Why? line.
--   rotation log this table's rotations plus secret rotations from the 3104 secrets vault, newest first.
--
-- Owners and admins only. Tables have RLS on and no client grants; reachable only through the functions below.

create table if not exists security.enc_keys (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 80),
  protects text not null default '' check (length(protects) <= 200),
  algorithm text not null default 'AES-256-GCM' check (algorithm in ('AES-256-GCM', 'AES-256-CBC', 'RSA-2048', 'RSA-4096', 'ECDSA-P256', 'ChaCha20-Poly1305')),
  custody text not null default 'vault' check (custody in ('vault', 'provider_kms', 'hsm', 'other')),
  rotation_days int not null default 365 check (rotation_days between 30 and 1095),
  version int not null default 1,
  status text not null default 'active' check (status in ('active', 'retired')),
  last_rotated_at timestamptz not null default now(),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (tenant_id, name)
);

create table if not exists security.enc_key_rotations (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  key_id uuid not null references security.enc_keys(id) on delete cascade,
  from_version int not null,
  to_version int not null,
  reason text not null check (reason in ('scheduled', 'compromise_suspected', 'employee_departure', 'manual')),
  note text check (note is null or length(note) <= 300),
  rotated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists enc_key_rotations_tenant_time on security.enc_key_rotations (tenant_id, created_at desc);

create or replace function security.enc_rotations_append_only() returns trigger language plpgsql set search_path to '' as $$
begin
  raise exception 'The key rotation log cannot be changed';
end $$;
drop trigger if exists enc_key_rotations_no_change on security.enc_key_rotations;
create trigger enc_key_rotations_no_change before update or delete on security.enc_key_rotations
  for each row when (pg_trigger_depth() = 0) execute function security.enc_rotations_append_only();

alter table security.enc_keys enable row level security;
alter table security.enc_key_rotations enable row level security;
revoke all on security.enc_keys, security.enc_key_rotations from public, anon, authenticated;

-- Everything the Encryption screen shows.
create or replace function public.enc_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_keys jsonb; v_log jsonb; v_secret_log jsonb := '[]'::jsonb;
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', k.id, 'name', k.name, 'protects', k.protects, 'algorithm', k.algorithm, 'custody', k.custody,
           'rotation_days', k.rotation_days, 'version', k.version, 'status', k.status,
           'last_rotated_at', k.last_rotated_at, 'next_due', d.next_due, 'days_left', d.days_left, 'state', d.state,
           'why', case d.state
                    when 'retired' then 'Retired keys are kept for old data only and never fall due.'
                    when 'overdue' then format('Last rotated %s days ago; the rule is every %s days.', (current_date - k.last_rotated_at::date), k.rotation_days)
                    when 'soon' then format('Due in %s days (every %s days).', d.days_left, k.rotation_days)
                    else format('Next rotation in %s days.', d.days_left) end)
         order by d.days_left), '[]'::jsonb)
    into v_keys
    from security.enc_keys k
    cross join lateral (select (k.last_rotated_at + make_interval(days => k.rotation_days))::date next_due,
                               ((k.last_rotated_at + make_interval(days => k.rotation_days))::date - current_date) days_left) d0
    cross join lateral (select d0.next_due, d0.days_left,
                               case when k.status = 'retired' then 'retired' when d0.days_left < 0 then 'overdue'
                                    when d0.days_left <= 14 then 'soon' else 'ok' end state) d
   where k.tenant_id = p_tenant;

  select coalesce(jsonb_agg(x order by x ->> 'at' desc), '[]'::jsonb) into v_log from (
    select jsonb_build_object('source', 'key', 'name', k.name, 'from_version', r.from_version, 'to_version', r.to_version,
                              'reason', r.reason, 'note', r.note, 'by', u.email, 'at', r.created_at) x
      from security.enc_key_rotations r
      join security.enc_keys k on k.id = r.key_id
      left join auth.users u on u.id = r.rotated_by
     where r.tenant_id = p_tenant
     order by r.created_at desc limit 200) t;

  if to_regclass('security.secret_rotation_history') is not null then
    execute $q$
      select coalesce(jsonb_agg(x order by x ->> 'at' desc), '[]'::jsonb) from (
        select jsonb_build_object('source', 'secret', 'name', v.service_name || ' (' || v.environment || ')',
                                  'reason', h.rotation_reason, 'by', u.email, 'at', h.created_at) x
          from security.secret_rotation_history h
          join security.secrets_vault v on v.id = h.secret_id
          left join auth.users u on u.id = h.rotated_by
         where h.tenant_id = $1
         order by h.created_at desc limit 200) t $q$
      into v_secret_log using p_tenant;
  end if;

  return jsonb_build_object(
    'at_rest', jsonb_build_array(
      jsonb_build_object('area', 'Database', 'state', 'Encrypted', 'how', 'AES-256 disk encryption by the hosting provider'),
      jsonb_build_object('area', 'Backups', 'state', 'Encrypted', 'how', 'AES-256, same as the database'),
      jsonb_build_object('area', 'Uploaded files', 'state', 'Encrypted', 'how', 'AES-256 storage encryption'),
      jsonb_build_object('area', 'Saved passwords and API keys', 'state', 'Encrypted', 'how', 'Kept in the secrets vault; only a fingerprint is shown'),
      jsonb_build_object('area', 'Data in transit', 'state', 'Encrypted', 'how', 'TLS 1.2 or newer on every connection')),
    'keys', v_keys,
    'log', (select coalesce(jsonb_agg(x order by x ->> 'at' desc), '[]'::jsonb)
              from jsonb_array_elements(v_log || coalesce(v_secret_log, '[]'::jsonb)) x));
end $$;

-- Add or edit a key's details (never its material).
create or replace function public.enc_key_save(p_tenant uuid, p_id uuid, p_name text, p_protects text, p_algorithm text,
                                               p_custody text, p_rotation_days int, p_status text default 'active')
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  if p_id is null then
    insert into security.enc_keys (tenant_id, name, protects, algorithm, custody, rotation_days, status, created_by)
    values (p_tenant, btrim(p_name), coalesce(p_protects, ''), p_algorithm, p_custody, p_rotation_days, coalesce(p_status, 'active'), auth.uid())
    returning id into v_id;
  else
    update security.enc_keys set name = btrim(p_name), protects = coalesce(p_protects, ''), algorithm = p_algorithm,
           custody = p_custody, rotation_days = p_rotation_days, status = coalesce(p_status, status)
     where id = p_id and tenant_id = p_tenant
    returning id into v_id;
    if v_id is null then raise exception 'Not found'; end if;
  end if;
  return v_id;
end $$;

-- Record that a key was rotated: bumps the version, restarts the clock and writes the log line.
create or replace function public.enc_key_rotate(p_tenant uuid, p_id uuid, p_reason text, p_note text default null)
returns int language plpgsql security definer set search_path to '' as $$
declare v_from int;
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  select version into v_from from security.enc_keys where id = p_id and tenant_id = p_tenant and status = 'active' for update;
  if v_from is null then raise exception 'Not found, or the key is retired'; end if;
  update security.enc_keys set version = v_from + 1, last_rotated_at = now() where id = p_id;
  insert into security.enc_key_rotations (tenant_id, key_id, from_version, to_version, reason, note, rotated_by)
  values (p_tenant, p_id, v_from, v_from + 1, p_reason, nullif(btrim(coalesce(p_note, '')), ''), auth.uid());
  return v_from + 1;
end $$;

revoke all on function public.enc_overview(uuid) from public, anon;
revoke all on function public.enc_key_save(uuid, uuid, text, text, text, text, int, text) from public, anon;
revoke all on function public.enc_key_rotate(uuid, uuid, text, text) from public, anon;
grant execute on function public.enc_overview(uuid) to authenticated;
grant execute on function public.enc_key_save(uuid, uuid, text, text, text, text, int, text) to authenticated;
grant execute on function public.enc_key_rotate(uuid, uuid, text, text) to authenticated;
revoke all on function security.enc_rotations_append_only() from public, anon, authenticated;
