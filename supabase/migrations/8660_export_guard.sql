-- 8660 Export guard: data-loss prevention for exports (CSV / Excel downloads made in the app).
--
--   export_rules     per company: which roles may export at all, a row limit per export and per person per day,
--                    what happens over a limit (ask the owner, or stop), which kinds of sensitive columns are
--                    hidden (emails, phones, bank/IBAN, card, salary, national IDs) and which roles still see them,
--                    and a watermark line (who + when) on the file. A company with no row gets the defaults:
--                    every role may export, no limits, nothing hidden, no watermark. Exports work as before but
--                    are logged.
--   export_log       every export and every stopped attempt: who, what, format, rows, columns, hidden columns,
--                    outcome, when. Append-only. Allowed exports are also copied to accounting.data_exports (807),
--                    so the threat watch 'bulk_export' rule (8600) and the access alerts (1651) see them too.
--   export_requests  "this export needs the owner's OK": pending -> approved / denied, approved -> used.
--
-- Blocks and approval requests raise a security.threat_alerts row (rule 'bulk_export', 8600).
--
-- Where it runs: frontend/lib/exportGate.ts, called from downloadCsv (lib/csv.ts) and downloadXlsx
-- (lib/xlsxWrite.ts), the two helpers almost every export in the app goes through. The browser already holds the
-- data when it asks, so this is an accountability and policy guard, not a hard wall against a person who copies
-- rows off the screen. The row count, columns and detected sensitive columns are reported by the app.
--
-- Owners are never stopped by limits (they approve), and owners can always export.
-- Tables have RLS on and no client grants; reachable only through the functions below.
--
-- NOT APPLIED. Live database apply needs the founder's yes. Needs 3100 (security.require_role) and 8600.
-- Undo: supabase/rollback/8660_export_guard_down.sql

create schema if not exists security;

create table if not exists security.export_rules (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  export_roles text[] not null default array['owner', 'admin', 'accountant', 'viewer'],
  max_rows_per_export int check (max_rows_per_export is null or max_rows_per_export > 0),
  max_rows_per_day int check (max_rows_per_day is null or max_rows_per_day > 0),
  over_limit text not null default 'approve' check (over_limit in ('approve', 'block')),
  sensitive_kinds text[] not null default '{}',
  unmasked_roles text[] not null default array['owner', 'admin'],
  watermark boolean not null default false,
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  check (sensitive_kinds <@ array['EMAIL', 'PHONE', 'IBAN', 'CARD', 'SALARY', 'ID']),
  check (export_roles <@ array['owner', 'admin', 'accountant', 'viewer'] and 'owner' = any (export_roles)),
  check (unmasked_roles <@ array['owner', 'admin', 'accountant', 'viewer'])
);

create table if not exists security.export_requests (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null,
  email text,
  source text not null check (length(source) between 1 and 200),
  format text not null check (format in ('csv', 'xlsx', 'pdf', 'json', 'other')),
  row_count int not null check (row_count >= 0),
  columns text[] not null default '{}',
  reason text check (reason is null or length(reason) <= 500),
  status text not null default 'pending' check (status in ('pending', 'approved', 'denied', 'used')),
  decided_by uuid,
  decided_at timestamptz,
  decision_note text check (decision_note is null or length(decision_note) <= 500),
  used_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists export_requests_tenant on security.export_requests (tenant_id, status, created_at desc);

create table if not exists security.export_log (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid,
  email text,
  role text,
  source text not null,
  format text not null,
  row_count int not null default 0,
  columns text[] not null default '{}',
  masked_columns text[] not null default '{}',
  outcome text not null check (outcome in ('allowed', 'masked', 'approved', 'needs_approval', 'blocked')),
  reason text,
  request_id uuid,
  created_at timestamptz not null default now()
);
create index if not exists export_log_tenant_time on security.export_log (tenant_id, created_at desc);
create index if not exists export_log_user_day on security.export_log (tenant_id, user_id, created_at desc);

create or replace function security.export_log_append_only() returns trigger language plpgsql set search_path to '' as $$
begin
  raise exception 'The export log cannot be changed';
end $$;
drop trigger if exists export_log_no_change on security.export_log;
create trigger export_log_no_change before update on security.export_log
  for each row execute function security.export_log_append_only();
-- Deletes are left to the tenant cascade (company removed); no client can reach the table.

alter table security.export_rules enable row level security;
alter table security.export_requests enable row level security;
alter table security.export_log enable row level security;
revoke all on security.export_rules, security.export_requests, security.export_log from public, anon, authenticated;

-- accounting.data_exports took json/csv/zip (zip added on live). Allow the formats the app downloads (additive: old rows still pass).
alter table accounting.data_exports drop constraint if exists data_exports_format_check;
alter table accounting.data_exports add constraint data_exports_format_check
  check (format in ('json', 'csv', 'zip', 'xlsx', 'pdf', 'other'));

-- ---------- Helpers (not callable by clients) ----------

create or replace function security.export_rules_of(p_tenant uuid) returns jsonb
language sql stable security definer set search_path to '' as $$
  select jsonb_build_object(
    'export_roles', to_jsonb(coalesce(r.export_roles, array['owner', 'admin', 'accountant', 'viewer'])),
    'max_rows_per_export', r.max_rows_per_export,
    'max_rows_per_day', r.max_rows_per_day,
    'over_limit', coalesce(r.over_limit, 'approve'),
    'sensitive_kinds', to_jsonb(coalesce(r.sensitive_kinds, '{}'::text[])),
    'unmasked_roles', to_jsonb(coalesce(r.unmasked_roles, array['owner', 'admin'])),
    'watermark', coalesce(r.watermark, false),
    'updated_at', r.updated_at)
  from (select 1) one left join security.export_rules r on r.tenant_id = p_tenant;
$$;

create or replace function security.export_clean_format(p_format text) returns text
language sql immutable set search_path to '' as $$
  select case when lower(coalesce(p_format, '')) in ('csv', 'xlsx', 'pdf', 'json') then lower(p_format) else 'other' end;
$$;

create or replace function security.export_clean_columns(p_columns text[]) returns text[]
language sql immutable set search_path to '' as $$
  select coalesce(array(select left(c, 80) from unnest(coalesce(p_columns, '{}'::text[])) with ordinality u(c, n)
                         where c is not null order by n limit 200), '{}');
$$;

create or replace function security.export_alert(p_tenant uuid, p_user uuid, p_email text, p_severity text,
  p_title text, p_what text, p_why text, p_evidence jsonb, p_fingerprint text) returns void
language plpgsql security definer set search_path to '' as $$
begin
  insert into security.threat_alerts (tenant_id, rule, severity, user_id, email, title, what, why, evidence, fingerprint, happened_at)
  values (p_tenant, 'bulk_export', p_severity, p_user, p_email, p_title, p_what, p_why, p_evidence, p_fingerprint, now())
  on conflict (tenant_id, fingerprint) do nothing;
end $$;

revoke all on function security.export_rules_of(uuid), security.export_clean_format(text), security.export_clean_columns(text[]),
  security.export_alert(uuid, uuid, text, text, text, text, text, jsonb, text) from public, anon, authenticated;

-- ---------- Check before an export ----------
-- p_sensitive: {"Column name": "EMAIL" | "PHONE" | "IBAN" | "CARD" | "SALARY" | "ID"} as detected by the app.
-- Returns {decision: allow | needs_approval | block, mask: [columns to hide], reason, watermark, request_id}.
-- Writes a log row (and a threat alert) only when the export is stopped; allowed exports are logged by
-- export_guard_record once the file is made.
create or replace function public.export_guard_check(p_tenant uuid, p_source text, p_format text, p_rows int,
  p_columns text[] default '{}', p_sensitive jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  v_role text := security.require_role(p_tenant);
  v_uid uuid := auth.uid();
  v_email text := (select u.email from auth.users u where u.id = auth.uid());
  v_rules jsonb := security.export_rules_of(p_tenant);
  v_rows int := greatest(coalesce(p_rows, 0), 0);
  v_source text := left(coalesce(nullif(trim(p_source), ''), 'export'), 200);
  v_format text := security.export_clean_format(p_format);
  v_cols text[] := security.export_clean_columns(p_columns);
  v_mask text[];
  v_today bigint;
  v_max_one int := (v_rules ->> 'max_rows_per_export')::int;
  v_max_day int := (v_rules ->> 'max_rows_per_day')::int;
  v_reason text;
  v_request uuid;
  v_log bigint;
begin
  if not (v_role = any (array(select jsonb_array_elements_text(v_rules -> 'export_roles')))) then
    v_reason := 'People with the ' || v_role || ' role may not export data in this company. Ask an owner if you need a copy.';
    insert into security.export_log (tenant_id, user_id, email, role, source, format, row_count, columns, outcome, reason)
    values (p_tenant, v_uid, v_email, v_role, v_source, v_format, v_rows, v_cols, 'blocked', v_reason) returning id into v_log;
    perform security.export_alert(p_tenant, v_uid, v_email, 'medium', 'Export stopped by the export guard',
      coalesce(v_email, 'Someone') || ' tried to export ' || v_rows || ' rows (' || v_source || ')', v_reason,
      jsonb_build_array(jsonb_build_object('source', 'security.export_log', 'id', v_log, 'rows', v_rows)), 'export_guard_block:' || v_log);
    return jsonb_build_object('decision', 'block', 'mask', '[]'::jsonb, 'reason', v_reason, 'watermark', false, 'request_id', null);
  end if;

  -- Columns to hide: a sensitive kind the company hides, for a role that may not see it
  if not (v_role = any (array(select jsonb_array_elements_text(v_rules -> 'unmasked_roles')))) then
    select coalesce(array_agg(s.key order by s.key), '{}') into v_mask
      from jsonb_each_text(case when jsonb_typeof(p_sensitive) = 'object' then p_sensitive else '{}'::jsonb end) s
     where s.value in (select jsonb_array_elements_text(v_rules -> 'sensitive_kinds'));
  else
    v_mask := '{}';
  end if;

  if v_role <> 'owner' and (v_max_one is not null or v_max_day is not null) then
    select coalesce(sum(l.row_count), 0) into v_today from security.export_log l
     where l.tenant_id = p_tenant and l.user_id = v_uid and l.outcome in ('allowed', 'masked', 'approved')
       and l.created_at >= date_trunc('day', now());
    if v_max_one is not null and v_rows > v_max_one then
      v_reason := 'This export has ' || v_rows || ' rows. Your company allows up to ' || v_max_one || ' rows in one export.';
    elsif v_max_day is not null and v_today + v_rows > v_max_day then
      v_reason := 'You have exported ' || v_today || ' rows today. With these ' || v_rows || ' rows you would pass your company''s daily limit of ' || v_max_day || ' rows.';
    end if;
  end if;

  if v_reason is not null then
    -- An approval the owner already gave for this export (same source, at least this many rows, last 24 hours)
    select r.id into v_request from security.export_requests r
     where r.tenant_id = p_tenant and r.user_id = v_uid and r.status = 'approved' and r.source = v_source
       and r.row_count >= v_rows and r.decided_at >= now() - interval '24 hours'
     order by r.decided_at desc limit 1;
    if v_request is not null then
      return jsonb_build_object('decision', 'allow', 'mask', to_jsonb(v_mask), 'reason', 'Approved by the owner.',
        'watermark', (v_rules ->> 'watermark')::boolean, 'request_id', v_request);
    end if;
    if v_rules ->> 'over_limit' = 'block' then
      insert into security.export_log (tenant_id, user_id, email, role, source, format, row_count, columns, outcome, reason)
      values (p_tenant, v_uid, v_email, v_role, v_source, v_format, v_rows, v_cols, 'blocked', v_reason) returning id into v_log;
      perform security.export_alert(p_tenant, v_uid, v_email, 'medium', 'Export stopped by the export guard',
        coalesce(v_email, 'Someone') || ' tried to export ' || v_rows || ' rows (' || v_source || ')', v_reason,
        jsonb_build_array(jsonb_build_object('source', 'security.export_log', 'id', v_log, 'rows', v_rows)), 'export_guard_block:' || v_log);
      return jsonb_build_object('decision', 'block', 'mask', '[]'::jsonb, 'reason', v_reason || ' Exports over the limit are not allowed.',
        'watermark', false, 'request_id', null);
    end if;
    insert into security.export_log (tenant_id, user_id, email, role, source, format, row_count, columns, outcome, reason)
    values (p_tenant, v_uid, v_email, v_role, v_source, v_format, v_rows, v_cols, 'needs_approval', v_reason);
    return jsonb_build_object('decision', 'needs_approval', 'mask', to_jsonb(v_mask), 'reason', v_reason || ' An owner has to approve it first.',
      'watermark', false, 'request_id', null);
  end if;

  return jsonb_build_object('decision', 'allow', 'mask', to_jsonb(v_mask), 'reason', null,
    'watermark', (v_rules ->> 'watermark')::boolean, 'request_id', null);
end $$;

-- ---------- Record an export that was made ----------
create or replace function public.export_guard_record(p_tenant uuid, p_source text, p_format text, p_rows int,
  p_columns text[] default '{}', p_masked text[] default '{}', p_request uuid default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  v_role text := security.require_role(p_tenant);
  v_uid uuid := auth.uid();
  v_email text := (select u.email from auth.users u where u.id = auth.uid());
  v_source text := left(coalesce(nullif(trim(p_source), ''), 'export'), 200);
  v_format text := security.export_clean_format(p_format);
  v_rows int := greatest(coalesce(p_rows, 0), 0);
  v_masked text[] := security.export_clean_columns(p_masked);
  v_req uuid;
  v_id bigint;
begin
  if p_request is not null then
    update security.export_requests r set status = 'used', used_at = now()
     where r.id = p_request and r.tenant_id = p_tenant and r.user_id = v_uid and r.status = 'approved'
       and r.row_count >= v_rows
    returning r.id into v_req;
    if v_req is null then raise exception 'That approval is not valid for this export' using errcode = '42501'; end if;
  end if;
  insert into security.export_log (tenant_id, user_id, email, role, source, format, row_count, columns, masked_columns, outcome, request_id)
  values (p_tenant, v_uid, v_email, v_role, v_source, v_format, v_rows, security.export_clean_columns(p_columns), v_masked,
          case when v_req is not null then 'approved' when cardinality(v_masked) > 0 then 'masked' else 'allowed' end, v_req)
  returning id into v_id;
  -- Threat watch (8600) and access alerts (1651) read this table
  insert into accounting.data_exports (tenant_id, user_id, user_email, format, tables, row_count)
  values (p_tenant, v_uid, v_email, v_format, array[v_source], v_rows);
  return jsonb_build_object('id', v_id);
end $$;

-- ---------- Ask the owner ----------
create or replace function public.export_guard_request(p_tenant uuid, p_source text, p_format text, p_rows int,
  p_columns text[] default '{}', p_reason text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  v_role text := security.require_role(p_tenant);
  v_uid uuid := auth.uid();
  v_email text := (select u.email from auth.users u where u.id = auth.uid());
  v_source text := left(coalesce(nullif(trim(p_source), ''), 'export'), 200);
  v_rows int := greatest(coalesce(p_rows, 0), 0);
  v_id uuid;
begin
  -- One open request per export: asking again returns the one that is waiting
  select r.id into v_id from security.export_requests r
   where r.tenant_id = p_tenant and r.user_id = v_uid and r.status = 'pending' and r.source = v_source and r.row_count >= v_rows;
  if v_id is not null then return jsonb_build_object('id', v_id, 'status', 'pending', 'already', true); end if;
  if (select count(*) from security.export_requests r where r.tenant_id = p_tenant and r.user_id = v_uid and r.status = 'pending') >= 20 then
    raise exception 'You already have 20 export requests waiting. Wait for the owner to answer them.';
  end if;
  insert into security.export_requests (tenant_id, user_id, email, source, format, row_count, columns, reason)
  values (p_tenant, v_uid, v_email, v_source, security.export_clean_format(p_format), v_rows,
          security.export_clean_columns(p_columns), nullif(left(trim(coalesce(p_reason, '')), 500), ''))
  returning id into v_id;
  perform security.export_alert(p_tenant, v_uid, v_email, 'low', 'Export waiting for approval',
    coalesce(v_email, 'Someone') || ' (' || v_role || ') asked to export ' || v_rows || ' rows (' || v_source || ')',
    'The export is over the company''s export limit, so it waits for an owner. Approve or deny it on the Export guard screen.',
    jsonb_build_array(jsonb_build_object('source', 'security.export_requests', 'id', v_id, 'rows', v_rows)), 'export_guard_request:' || v_id);
  return jsonb_build_object('id', v_id, 'status', 'pending', 'already', false);
end $$;

-- ---------- Owner answers ----------
create or replace function public.export_guard_decide(p_tenant uuid, p_request uuid, p_approve boolean, p_note text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  v_req security.export_requests;
begin
  perform security.require_role(p_tenant, array['owner']);
  select * into v_req from security.export_requests r where r.id = p_request and r.tenant_id = p_tenant for update;
  if v_req.id is null then raise exception 'Not found' using errcode = '42501'; end if;
  if v_req.status <> 'pending' then raise exception 'This request was already answered'; end if;
  if v_req.user_id = auth.uid() then raise exception 'You cannot approve your own export request'; end if;
  update security.export_requests set status = case when p_approve then 'approved' else 'denied' end,
         decided_by = auth.uid(), decided_at = now(), decision_note = nullif(left(trim(coalesce(p_note, '')), 500), '')
   where id = p_request;
  return jsonb_build_object('id', p_request, 'status', case when p_approve then 'approved' else 'denied' end);
end $$;

-- ---------- Settings ----------
create or replace function public.export_guard_settings_get(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform security.require_role(p_tenant);
  return security.export_rules_of(p_tenant);
end $$;

create or replace function public.export_guard_settings_save(p_tenant uuid, p_export_roles text[], p_max_rows_per_export int,
  p_max_rows_per_day int, p_over_limit text, p_sensitive_kinds text[], p_unmasked_roles text[], p_watermark boolean)
returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  perform security.require_role(p_tenant, array['owner']);
  if p_over_limit not in ('approve', 'block') then raise exception 'Over the limit must be approve or block'; end if;
  insert into security.export_rules as r (tenant_id, export_roles, max_rows_per_export, max_rows_per_day, over_limit,
    sensitive_kinds, unmasked_roles, watermark, updated_by, updated_at)
  values (p_tenant,
          -- Owners can always export
          array(select distinct x from unnest(coalesce(p_export_roles, '{}') || array['owner']) x order by x),
          nullif(p_max_rows_per_export, 0), nullif(p_max_rows_per_day, 0), p_over_limit,
          array(select distinct x from unnest(coalesce(p_sensitive_kinds, '{}')) x order by x),
          array(select distinct x from unnest(coalesce(p_unmasked_roles, '{}') || array['owner']) x order by x),
          coalesce(p_watermark, false), auth.uid(), now())
  on conflict (tenant_id) do update set export_roles = excluded.export_roles, max_rows_per_export = excluded.max_rows_per_export,
    max_rows_per_day = excluded.max_rows_per_day, over_limit = excluded.over_limit, sensitive_kinds = excluded.sensitive_kinds,
    unmasked_roles = excluded.unmasked_roles, watermark = excluded.watermark, updated_by = excluded.updated_by, updated_at = now();
  return security.export_rules_of(p_tenant);
end $$;

-- ---------- Screen ----------
create or replace function public.export_guard_overview(p_tenant uuid, p_limit int default 100)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_limit int := least(greatest(coalesce(p_limit, 100), 1), 500);
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  return jsonb_build_object(
    'rules', security.export_rules_of(p_tenant),
    'counts', (select jsonb_build_object(
        'exports_30d', count(*) filter (where l.outcome in ('allowed', 'masked', 'approved')),
        'rows_30d', coalesce(sum(l.row_count) filter (where l.outcome in ('allowed', 'masked', 'approved')), 0),
        'masked_30d', count(*) filter (where l.outcome = 'masked'),
        'stopped_30d', count(*) filter (where l.outcome in ('blocked', 'needs_approval')))
      from security.export_log l where l.tenant_id = p_tenant and l.created_at >= now() - interval '30 days'),
    'pending', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'by', r.email, 'source', r.source, 'format', r.format,
        'rows', r.row_count, 'columns', to_jsonb(r.columns), 'reason', r.reason, 'at', r.created_at, 'mine', r.user_id = auth.uid())
        order by r.created_at)
      from security.export_requests r where r.tenant_id = p_tenant and r.status = 'pending'), '[]'::jsonb),
    'answered', coalesce((select jsonb_agg(x order by x ->> 'decided_at' desc) from (
        select jsonb_build_object('id', r.id, 'by', r.email, 'source', r.source, 'rows', r.row_count, 'status', r.status,
          'note', r.decision_note, 'decided_at', r.decided_at) x
          from security.export_requests r where r.tenant_id = p_tenant and r.status <> 'pending'
         order by r.decided_at desc nulls last limit 30) a), '[]'::jsonb),
    'log', coalesce((select jsonb_agg(x order by (x ->> 'id')::bigint desc) from (
        select jsonb_build_object('id', l.id, 'by', l.email, 'role', l.role, 'source', l.source, 'format', l.format, 'rows', l.row_count,
          'columns', to_jsonb(l.columns[1:30]), 'column_count', cardinality(l.columns), 'masked', to_jsonb(l.masked_columns),
          'outcome', l.outcome, 'reason', l.reason, 'at', l.created_at) x
          from security.export_log l where l.tenant_id = p_tenant order by l.id desc limit v_limit) b), '[]'::jsonb));
end $$;

-- The person's own requests, so they can see whether the owner answered
create or replace function public.export_guard_my_requests(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform security.require_role(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'source', r.source, 'rows', r.row_count, 'status', r.status,
      'note', r.decision_note, 'at', r.created_at, 'decided_at', r.decided_at) order by r.created_at desc)
    from (select * from security.export_requests r where r.tenant_id = p_tenant and r.user_id = auth.uid()
           order by r.created_at desc limit 30) r), '[]'::jsonb);
end $$;

revoke all on function public.export_guard_check(uuid, text, text, int, text[], jsonb),
  public.export_guard_record(uuid, text, text, int, text[], text[], uuid),
  public.export_guard_request(uuid, text, text, int, text[], text),
  public.export_guard_decide(uuid, uuid, boolean, text),
  public.export_guard_settings_get(uuid),
  public.export_guard_settings_save(uuid, text[], int, int, text, text[], text[], boolean),
  public.export_guard_overview(uuid, int),
  public.export_guard_my_requests(uuid) from public, anon;
grant execute on function public.export_guard_check(uuid, text, text, int, text[], jsonb),
  public.export_guard_record(uuid, text, text, int, text[], text[], uuid),
  public.export_guard_request(uuid, text, text, int, text[], text),
  public.export_guard_decide(uuid, uuid, boolean, text),
  public.export_guard_settings_get(uuid),
  public.export_guard_settings_save(uuid, text[], int, int, text, text[], text[], boolean),
  public.export_guard_overview(uuid, int),
  public.export_guard_my_requests(uuid) to authenticated;
