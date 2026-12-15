-- 8440 Audit log controls: tamper seal, retention, alerts on sensitive changes, person activity timeline.
--
-- Reuses the one audit log there already is: accounting.audit_log (written by the accounting.audit_row trigger, read
-- by Setup > Audit trail through accounting.audit_trail / audit_trail_options from migration 885, which already give
-- the unified viewer, filters and CSV export). This adds:
--
--   seal        Every new audit entry gets a SHA-256 hash that includes the hash of the entry before it (per company),
--               kept in accounting.audit_seal. If anyone edits or removes an entry later, the chain no longer adds up
--               and "Check the seal" says which entry and when. Entries from before this migration are not sealed and
--               are reported as such. Entries removed by the company's own retention clean-up are expected gaps.
--   retention   accounting.audit_settings.keep_days: keep forever (null) or at least 365 days. Only the owner can
--               change it or run the clean-up, and both are themselves written to the audit log (and sealed).
--   alerts      accounting.audit_alert_rules: "tell me when <table> gets <action> touching <field>". A trigger on the
--               audit log writes matches to accounting.audit_alerts with a plain "Why?" line. Suggested rules cover
--               bank details, credit limits, prices, roles and deletions. Values of private HR records are never
--               copied into an alert.
--   timeline    accounting.audit_user_timeline: one person's changes per day and per module (counts only; the
--               entries themselves come from audit_trail with p_user, which keeps its privacy masking).
--
-- Access: owner or admin (accounting.audit_require). Retention changes and clean-up: owner only.
-- Rules only, no AI. Writes to the trail never fail because of this migration: seal and alert errors are caught.

-- ============================================================ tables
create table if not exists accounting.audit_seal (
  seq bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  audit_id uuid not null unique,
  prev_hash text,
  hash text not null,
  sealed_at timestamp not null default now()
);
create index if not exists idx_audit_seal_tenant on accounting.audit_seal (tenant_id, seq);

create table if not exists accounting.audit_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  keep_days int check (keep_days is null or keep_days between 365 and 36500),
  purged_before timestamp,
  updated_by uuid,
  updated_at timestamptz not null default now()
);

create table if not exists accounting.audit_alert_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 120),
  table_key text,            -- 'schema.table', null = any table
  action text check (action is null or action in ('insert', 'update', 'delete')),
  field text,                -- a field name that must be in the change, null = any
  enabled boolean not null default true,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists idx_audit_alert_rules_tenant on accounting.audit_alert_rules (tenant_id) where enabled;

create table if not exists accounting.audit_alerts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  rule_id uuid references accounting.audit_alert_rules(id) on delete set null,
  audit_id uuid not null,
  rule_name text not null,
  why text not null,
  user_id uuid,
  user_email text,
  created_at timestamp not null default now(),
  seen_at timestamptz,
  seen_by uuid
);
create index if not exists idx_audit_alerts_tenant on accounting.audit_alerts (tenant_id, created_at desc);

alter table accounting.audit_seal enable row level security;
alter table accounting.audit_settings enable row level security;
alter table accounting.audit_alert_rules enable row level security;
alter table accounting.audit_alerts enable row level security;

-- Read for owners and admins of the company; every write goes through the functions below.
drop policy if exists audit_seal_read on accounting.audit_seal;
create policy audit_seal_read on accounting.audit_seal for select to authenticated using (
  tenant_id in (select m.tenant_id from public.tenant_members m where m.user_id = auth.uid() and m.role in ('owner', 'admin')));
drop policy if exists audit_settings_read on accounting.audit_settings;
create policy audit_settings_read on accounting.audit_settings for select to authenticated using (
  tenant_id in (select m.tenant_id from public.tenant_members m where m.user_id = auth.uid() and m.role in ('owner', 'admin')));
drop policy if exists audit_alert_rules_read on accounting.audit_alert_rules;
create policy audit_alert_rules_read on accounting.audit_alert_rules for select to authenticated using (
  tenant_id in (select m.tenant_id from public.tenant_members m where m.user_id = auth.uid() and m.role in ('owner', 'admin')));
drop policy if exists audit_alerts_read on accounting.audit_alerts;
create policy audit_alerts_read on accounting.audit_alerts for select to authenticated using (
  tenant_id in (select m.tenant_id from public.tenant_members m where m.user_id = auth.uid() and m.role in ('owner', 'admin')));

revoke all on accounting.audit_seal, accounting.audit_settings, accounting.audit_alert_rules, accounting.audit_alerts from public, anon;
grant select on accounting.audit_seal, accounting.audit_settings, accounting.audit_alert_rules, accounting.audit_alerts to authenticated;

-- ============================================================ seal
-- The hash of one entry, given the hash before it. Same inputs, same hash, so the check can recompute it.
create or replace function accounting.audit8440_hash(p_prev text, l accounting.audit_log)
returns text language sql immutable set search_path = '' as $$
  select encode(extensions.digest(convert_to(concat_ws('|',
    coalesce(p_prev, 'start'), l.id::text, l.tenant_id::text, coalesce(l.schema_name, ''), l.table_name,
    coalesce(l.row_id, ''), coalesce(l.label, ''), l.action, coalesce(l.user_id::text, ''), coalesce(l.user_email, ''),
    coalesce(l.changes::text, ''), coalesce(l.created_at::text, '')), 'UTF8'), 'sha256'), 'hex');
$$;

create or replace function accounting.audit8440_after_insert()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_prev text; r record; v_table text; v_lvl text;
begin
  -- Seal: one writer per company at a time so the chain has no forks
  begin
    perform pg_advisory_xact_lock(hashtextextended('audit_seal:' || new.tenant_id::text, 0));
    select s.hash into v_prev from accounting.audit_seal s where s.tenant_id = new.tenant_id order by s.seq desc limit 1;
    insert into accounting.audit_seal (tenant_id, audit_id, prev_hash, hash)
    values (new.tenant_id, new.id, v_prev, accounting.audit8440_hash(v_prev, new));
  exception when others then
    raise warning 'audit seal skipped for %: %', new.id, sqlerrm;
  end;

  -- Alerts
  begin
    if exists (select 1 from accounting.audit_alert_rules a where a.tenant_id = new.tenant_id and a.enabled) then
      v_table := coalesce(new.schema_name, '') || '.' || new.table_name;
      v_lvl := accounting.audit_privacy(coalesce(new.schema_name, ''), new.table_name);
      for r in
        select a.* from accounting.audit_alert_rules a
         where a.tenant_id = new.tenant_id and a.enabled
           and (a.table_key is null or a.table_key = v_table)
           and (a.action is null or a.action = new.action)
           and (a.field is null or coalesce(new.changes, '{}'::jsonb) ? a.field)
      loop
        insert into accounting.audit_alerts (tenant_id, rule_id, audit_id, rule_name, why, user_id, user_email)
        values (new.tenant_id, r.id, new.id, r.name,
          format('%s %s %s%s. Your rule "%s" watches %s%s%s.',
            coalesce(new.user_email, 'The system'),
            case new.action when 'insert' then 'added' when 'update' then 'changed' else 'deleted' end,
            replace(new.table_name, '_', ' '),
            case when v_lvl = 'none' and new.label is not null then ' "' || left(new.label, 80) || '"' else '' end,
            r.name,
            coalesce(replace(split_part(r.table_key, '.', 2), '_', ' '), 'every table'),
            case when r.action is null then '' else ' for ' || case r.action when 'insert' then 'additions' when 'update' then 'changes' else 'deletions' end end,
            case when r.field is null then '' else ' touching ' || replace(r.field, '_', ' ') end),
          new.user_id, new.user_email);
      end loop;
    end if;
  exception when others then
    raise warning 'audit alert skipped for %: %', new.id, sqlerrm;
  end;
  return null;
end $$;

drop trigger if exists audit8440_after_insert on accounting.audit_log;
create trigger audit8440_after_insert after insert on accounting.audit_log
  for each row execute function accounting.audit8440_after_insert();

-- Walk the chain and say whether it holds.
create or replace function accounting.audit_seal_check(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  s record; l accounting.audit_log; v_prev text; v_expect text; v_n int := 0; v_purged int := 0;
  v_breaks jsonb := '[]'::jsonb; v_cut timestamp; v_first timestamp; v_unsealed_new bigint; v_unsealed_old bigint;
begin
  perform accounting.audit_require(p_tenant);
  select st.purged_before into v_cut from accounting.audit_settings st where st.tenant_id = p_tenant;

  for s in select * from accounting.audit_seal x where x.tenant_id = p_tenant order by x.seq loop
    v_n := v_n + 1;
    if v_first is null then v_first := s.sealed_at; end if;
    if s.prev_hash is distinct from v_prev and jsonb_array_length(v_breaks) < 20 then
      v_breaks := v_breaks || jsonb_build_object('audit_id', s.audit_id, 'at', s.sealed_at, 'kind', 'chain',
        'why', 'This entry does not follow on from the one before it. A sealed entry was taken out of the chain.');
    end if;
    select * into l from accounting.audit_log a where a.id = s.audit_id;
    if not found then
      if v_cut is not null and s.sealed_at < v_cut then
        v_purged := v_purged + 1;
      elsif jsonb_array_length(v_breaks) < 20 then
        v_breaks := v_breaks || jsonb_build_object('audit_id', s.audit_id, 'at', s.sealed_at, 'kind', 'removed',
          'why', 'This entry was sealed but is no longer in the audit log, and no retention clean-up explains it.');
      end if;
    else
      v_expect := accounting.audit8440_hash(s.prev_hash, l);
      if v_expect <> s.hash and jsonb_array_length(v_breaks) < 20 then
        v_breaks := v_breaks || jsonb_build_object('audit_id', s.audit_id, 'at', s.sealed_at, 'kind', 'edited',
          'label', l.label, 'table', l.table_name,
          'why', 'This entry was changed after it was written: its contents no longer match its seal.');
      end if;
    end if;
    v_prev := s.hash;
  end loop;

  select count(*) into v_unsealed_new from accounting.audit_log a
   where a.tenant_id = p_tenant and v_first is not null and a.created_at >= v_first
     and not exists (select 1 from accounting.audit_seal x where x.audit_id = a.id);
  select count(*) into v_unsealed_old from accounting.audit_log a
   where a.tenant_id = p_tenant and (v_first is null or a.created_at < v_first)
     and not exists (select 1 from accounting.audit_seal x where x.audit_id = a.id);

  return jsonb_build_object(
    'ok', jsonb_array_length(v_breaks) = 0,
    'checked', v_n, 'purged', v_purged, 'sealed_since', v_first,
    'unsealed_new', v_unsealed_new, 'unsealed_old', v_unsealed_old,
    'last_hash', v_prev, 'breaks', v_breaks, 'checked_at', now());
end $$;

-- ============================================================ retention
create or replace function accounting.audit_retention(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare st accounting.audit_settings; v_cut timestamp;
begin
  perform accounting.audit_require(p_tenant);
  select * into st from accounting.audit_settings x where x.tenant_id = p_tenant;
  if st.keep_days is not null then v_cut := (current_date - st.keep_days)::timestamp; end if;
  return jsonb_build_object(
    'keep_days', st.keep_days, 'purged_before', st.purged_before, 'updated_at', st.updated_at,
    'is_owner', coalesce(access.base_role(p_tenant, auth.uid()), '') = 'owner',
    'total', (select count(*) from accounting.audit_log a where a.tenant_id = p_tenant),
    'oldest', (select min(a.created_at) from accounting.audit_log a where a.tenant_id = p_tenant),
    'cutoff', v_cut,
    'due', case when v_cut is null then 0 else (select count(*) from accounting.audit_log a where a.tenant_id = p_tenant and a.created_at < v_cut) end);
end $$;

create or replace function accounting.audit8440_owner(p_tenant uuid)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if coalesce(access.base_role(p_tenant, auth.uid()), '') <> 'owner' then
    raise exception 'Only the owner can change how long the audit log is kept' using errcode = '42501';
  end if;
end $$;

-- An entry in the audit log about the audit log itself (so it is sealed like any other)
create or replace function accounting.audit8440_note(p_tenant uuid, p_label text, p_action text, p_changes jsonb)
returns void language plpgsql security definer set search_path = '' as $$
begin
  insert into accounting.audit_log (tenant_id, schema_name, table_name, row_id, label, action, user_id, user_email, changes)
  values (p_tenant, 'accounting', 'audit_settings', p_tenant::text, p_label, p_action, auth.uid(),
          (select u.email from auth.users u where u.id = auth.uid()), p_changes);
end $$;

create or replace function accounting.audit_retention_set(p_tenant uuid, p_keep_days int)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_old int;
begin
  perform accounting.audit8440_owner(p_tenant);
  if p_keep_days is not null and (p_keep_days < 365 or p_keep_days > 36500) then
    raise exception 'Keep entries for at least 1 year (365 days)' using errcode = '22023';
  end if;
  select keep_days into v_old from accounting.audit_settings where tenant_id = p_tenant;
  insert into accounting.audit_settings (tenant_id, keep_days, updated_by, updated_at)
  values (p_tenant, p_keep_days, auth.uid(), now())
  on conflict (tenant_id) do update set keep_days = excluded.keep_days, updated_by = excluded.updated_by, updated_at = now();
  perform accounting.audit8440_note(p_tenant, 'How long the audit log is kept', 'update',
    jsonb_build_object('keep_days', jsonb_build_object('from', v_old, 'to', p_keep_days)));
  return accounting.audit_retention(p_tenant);
end $$;

create or replace function accounting.audit_retention_purge(p_tenant uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_keep int; v_cut timestamp; v_n bigint;
begin
  perform accounting.audit8440_owner(p_tenant);
  select keep_days into v_keep from accounting.audit_settings where tenant_id = p_tenant;
  if v_keep is null then
    raise exception 'The audit log is set to keep everything, so there is nothing to clear' using errcode = '22023';
  end if;
  v_cut := (current_date - v_keep)::timestamp;
  delete from accounting.audit_log a where a.tenant_id = p_tenant and a.created_at < v_cut;
  get diagnostics v_n = row_count;
  update accounting.audit_settings set purged_before = greatest(coalesce(purged_before, v_cut), v_cut) where tenant_id = p_tenant;
  perform accounting.audit8440_note(p_tenant, 'Old audit entries cleared', 'delete',
    jsonb_build_object('entries', v_n, 'older_than', v_cut, 'keep_days', v_keep));
  return jsonb_build_object('removed', v_n, 'cutoff', v_cut);
end $$;

-- ============================================================ alerts
create or replace function accounting.audit_alert_rules_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform accounting.audit_require(p_tenant);
  return (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'table_key', r.table_key,
      'action', r.action, 'field', r.field, 'enabled', r.enabled,
      'hits_30d', (select count(*) from accounting.audit_alerts x where x.rule_id = r.id and x.created_at > now() - interval '30 days'))
    order by r.created_at), '[]'::jsonb)
    from accounting.audit_alert_rules r where r.tenant_id = p_tenant);
end $$;

create or replace function accounting.audit_alert_rule_save(
  p_tenant uuid, p_id uuid, p_name text, p_table_key text, p_action text, p_field text, p_enabled boolean default true)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform accounting.audit_require(p_tenant);
  if nullif(btrim(coalesce(p_name, '')), '') is null then raise exception 'Give the alert a name' using errcode = '22023'; end if;
  if nullif(p_action, '') is not null and p_action not in ('insert', 'update', 'delete') then
    raise exception 'Pick added, changed or deleted' using errcode = '22023';
  end if;
  if nullif(p_table_key, '') is not null and p_table_key !~ '^[a-z_][a-z0-9_]*\.[a-z_][a-z0-9_]*$' then
    raise exception 'Pick a table from the list' using errcode = '22023';
  end if;
  if nullif(p_field, '') is not null and p_field !~ '^[a-z_][a-z0-9_]*$' then
    raise exception 'A field name uses lower-case letters, digits and underscores' using errcode = '22023';
  end if;
  if p_id is null then
    insert into accounting.audit_alert_rules (tenant_id, name, table_key, action, field, enabled, created_by)
    values (p_tenant, btrim(p_name), nullif(p_table_key, ''), nullif(p_action, ''), nullif(btrim(p_field), ''), coalesce(p_enabled, true), auth.uid())
    returning id into v_id;
  else
    update accounting.audit_alert_rules set name = btrim(p_name), table_key = nullif(p_table_key, ''), action = nullif(p_action, ''),
      field = nullif(btrim(p_field), ''), enabled = coalesce(p_enabled, true)
     where id = p_id and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'That alert was not found' using errcode = 'P0002'; end if;
  end if;
  return v_id;
end $$;

create or replace function accounting.audit_alert_rule_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform accounting.audit_require(p_tenant);
  delete from accounting.audit_alert_rules where id = p_id and tenant_id = p_tenant;
end $$;

-- Add the suggested rules that are not there yet; only for tables that are actually audited.
create or replace function accounting.audit_alert_suggest(p_tenant uuid)
returns int language plpgsql security definer set search_path = '' as $$
declare v_n int;
begin
  perform accounting.audit_require(p_tenant);
  with audited as (
    select distinct n.nspname || '.' || c.relname as k from pg_trigger tr
      join pg_class c on c.oid = tr.tgrelid join pg_namespace n on n.oid = c.relnamespace
     where tr.tgfoid = 'accounting.audit_row()'::regprocedure and not tr.tgisinternal),
  sugg(name, table_key, action, field) as (values
    ('Supplier bank details changed', 'accounting.vendors', 'update', 'bank_account'),
    ('Customer credit limit changed', 'accounting.customers', 'update', 'credit_limit'),
    ('Someone''s role changed', 'public.tenant_members', 'update', 'role'),
    ('Someone added to the company', 'public.tenant_members', 'insert', null),
    ('Invoice deleted', 'accounting.invoices', 'delete', null),
    ('Journal entry deleted', 'accounting.journal_entries', 'delete', null),
    ('Price changed', 'revenue.price_list_items', 'update', 'price'))
  insert into accounting.audit_alert_rules (tenant_id, name, table_key, action, field, created_by)
  select p_tenant, s.name, s.table_key, s.action, s.field, auth.uid() from sugg s
   where s.table_key in (select k from audited)
     and not exists (select 1 from accounting.audit_alert_rules r where r.tenant_id = p_tenant and r.name = s.name);
  get diagnostics v_n = row_count;
  return v_n;
end $$;

create or replace function accounting.audit_alerts_list(p_tenant uuid, p_unseen_only boolean default false, p_limit int default 100)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform accounting.audit_require(p_tenant);
  return jsonb_build_object(
    'unseen', (select count(*) from accounting.audit_alerts x where x.tenant_id = p_tenant and x.seen_at is null),
    'rows', (select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc), '[]'::jsonb) from (
      select x.id, x.rule_name, x.why, x.audit_id, x.user_id, x.user_email, x.created_at, x.seen_at
        from accounting.audit_alerts x
       where x.tenant_id = p_tenant and (not coalesce(p_unseen_only, false) or x.seen_at is null)
       order by x.created_at desc limit least(greatest(coalesce(p_limit, 100), 1), 500)) t));
end $$;

create or replace function accounting.audit_alerts_seen(p_tenant uuid, p_id uuid default null)
returns int language plpgsql security definer set search_path = '' as $$
declare v_n int;
begin
  perform accounting.audit_require(p_tenant);
  update accounting.audit_alerts set seen_at = now(), seen_by = auth.uid()
   where tenant_id = p_tenant and seen_at is null and (p_id is null or id = p_id);
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- ============================================================ timeline
create or replace function accounting.audit_user_timeline(p_tenant uuid, p_user uuid, p_days int default 30)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_days int := least(greatest(coalesce(p_days, 30), 1), 365); v_from date;
begin
  perform accounting.audit_require(p_tenant);
  if p_user is null then raise exception 'Pick a person' using errcode = '22023'; end if;
  v_from := current_date - (v_days - 1);
  return jsonb_build_object(
    'from', v_from, 'days', v_days,
    'total', (select count(*) from accounting.audit_log a where a.tenant_id = p_tenant and a.user_id = p_user and a.created_at >= v_from),
    'first_ever', (select min(a.created_at) from accounting.audit_log a where a.tenant_id = p_tenant and a.user_id = p_user),
    'last_ever', (select max(a.created_at) from accounting.audit_log a where a.tenant_id = p_tenant and a.user_id = p_user),
    'by_day', (select coalesce(jsonb_agg(jsonb_build_object('day', d.day, 'total', d.total, 'added', d.added, 'changed', d.changed,
        'deleted', d.deleted, 'modules', d.modules, 'first', d.first_at, 'last', d.last_at) order by d.day desc), '[]'::jsonb)
      from (
        with ev as (
          select a.created_at::date as day, a.action, a.created_at,
                 accounting.audit_module(coalesce(a.schema_name, ''), a.table_name) as m
            from accounting.audit_log a
           where a.tenant_id = p_tenant and a.user_id = p_user and a.created_at >= v_from),
        per_mod as (select x.day, jsonb_object_agg(x.m, x.n) as modules
                      from (select e.day, e.m, count(*) as n from ev e group by e.day, e.m) x
                     group by x.day)
        select e.day, count(*) as total,
               count(*) filter (where e.action = 'insert') as added,
               count(*) filter (where e.action = 'update') as changed,
               count(*) filter (where e.action = 'delete') as deleted,
               min(e.created_at) as first_at, max(e.created_at) as last_at,
               (select pm.modules from per_mod pm where pm.day = e.day) as modules
          from ev e
         group by e.day) d),
    'alerts', (select count(*) from accounting.audit_alerts x where x.tenant_id = p_tenant and x.user_id = p_user and x.created_at >= v_from));
end $$;

-- ============================================================ grants
revoke all on function accounting.audit8440_hash(text, accounting.audit_log) from public, anon;
revoke all on function accounting.audit8440_after_insert() from public, anon, authenticated;
revoke all on function accounting.audit8440_owner(uuid) from public, anon;
revoke all on function accounting.audit8440_note(uuid, text, text, jsonb) from public, anon, authenticated;
revoke all on function accounting.audit_seal_check(uuid) from public, anon;
revoke all on function accounting.audit_retention(uuid) from public, anon;
revoke all on function accounting.audit_retention_set(uuid, int) from public, anon;
revoke all on function accounting.audit_retention_purge(uuid) from public, anon;
revoke all on function accounting.audit_alert_rules_list(uuid) from public, anon;
revoke all on function accounting.audit_alert_rule_save(uuid, uuid, text, text, text, text, boolean) from public, anon;
revoke all on function accounting.audit_alert_rule_delete(uuid, uuid) from public, anon;
revoke all on function accounting.audit_alert_suggest(uuid) from public, anon;
revoke all on function accounting.audit_alerts_list(uuid, boolean, int) from public, anon;
revoke all on function accounting.audit_alerts_seen(uuid, uuid) from public, anon;
revoke all on function accounting.audit_user_timeline(uuid, uuid, int) from public, anon;

grant execute on function accounting.audit_seal_check(uuid) to authenticated;
grant execute on function accounting.audit_retention(uuid) to authenticated;
grant execute on function accounting.audit_retention_set(uuid, int) to authenticated;
grant execute on function accounting.audit_retention_purge(uuid) to authenticated;
grant execute on function accounting.audit_alert_rules_list(uuid) to authenticated;
grant execute on function accounting.audit_alert_rule_save(uuid, uuid, text, text, text, text, boolean) to authenticated;
grant execute on function accounting.audit_alert_rule_delete(uuid, uuid) to authenticated;
grant execute on function accounting.audit_alert_suggest(uuid) to authenticated;
grant execute on function accounting.audit_alerts_list(uuid, boolean, int) to authenticated;
grant execute on function accounting.audit_alerts_seen(uuid, uuid) to authenticated;
grant execute on function accounting.audit_user_timeline(uuid, uuid, int) to authenticated;
