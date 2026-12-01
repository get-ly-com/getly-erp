-- 3100: Zero-trust security, part 1 of 7: the security schema, the role check, ABAC policies and the decision log.
--
-- Re-does the reverted zero-trust build (old 1661-1667, reverted in 8f46e4d1; those numbers now belong to payroll)
-- with the code review fixes:
--   * Tables live in schema security, which is NOT exposed to the API. Nothing on it is granted to anon or
--     authenticated, so there are no RLS policies to get wrong: screens reach the data only through the
--     grc.zt_* functions (3105), and each of those checks the caller's role in public.tenant_members for the
--     tenant passed in (security.require_role below). The old build used USING on INSERT policies (Postgres
--     rejects that), auth.tenant_id() (does not exist) and an EXISTS check that compared tm.tenant_id with itself.
--   * Policy conditions are JSON that is actually matched (security.abac_match). The old evaluator ignored the
--     condition, so any active deny policy denied every request.
--   * No seed rows in the migration (the old seeds used tenants.slug, which does not exist, and auth.uid(), which is
--     null during a migration). An owner installs defaults with grc.zt_install_defaults (3105).
--
-- Additive only. Undo: supabase/rollback/3100_3106_zero_trust_down.sql

create schema if not exists security;
revoke all on schema security from public, anon, authenticated;

-- The caller's role in p_tenant. Raises 42501 when signed out, not a member, or (with p_roles) not one of p_roles.
create or replace function security.require_role(p_tenant uuid, p_roles text[] default null)
returns text
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_role text;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  select tm.role into v_role
  from public.tenant_members tm
  where tm.tenant_id = p_tenant and tm.user_id = auth.uid();
  if v_role is null then raise exception 'Not found' using errcode = '42501'; end if;
  if p_roles is not null and not (v_role = any (p_roles)) then
    raise exception 'Only % can do that', array_to_string(p_roles, ', ') using errcode = '42501';
  end if;
  return v_role;
end;
$function$;

revoke all on function security.require_role(uuid, text[]) from public, anon, authenticated;

-- ABAC policies. conditions is a JSON object of attribute path -> expected value, all of which must match:
--   {"user.role": "accountant", "resource.sensitivity": "high", "time.hour": {"outside": [6, 18]}}
-- A plain value means equal. An object holds operators: eq, ne, in [..], gt, gte, lt, lte, outside [start, end).
-- An empty object never matches, so a half-written policy can never deny everyone.
create table if not exists security.abac_policy (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  policy_name text not null,
  description text,
  conditions jsonb not null default '{}'::jsonb check (jsonb_typeof(conditions) = 'object'),
  action text not null check (action in ('allow', 'deny', 'alert')),
  priority int not null default 50 check (priority between 0 and 100),  -- 0 = evaluated first
  is_active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, policy_name)
);

-- Every access decision. user_id is always the signed-in caller (set by grc.zt_evaluate, never by the client).
create table if not exists security.abac_request_log (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  resource_type text not null,
  resource_id bigint,
  action text not null,
  request_attributes jsonb not null,
  evaluated_policies jsonb not null,
  final_decision text not null check (final_decision in ('allow', 'deny', 'alert')),
  denial_reason text,
  ip_address inet,
  user_location text,
  user_device_fingerprint text,
  created_at timestamptz not null default now()
);

create index if not exists abac_request_log_tenant_time on security.abac_request_log (tenant_id, created_at desc);

alter table security.abac_policy enable row level security;
alter table security.abac_request_log enable row level security;
revoke all on security.abac_policy, security.abac_request_log from public, anon, authenticated;

-- Raises when a conditions object uses an unknown operator or a malformed argument, so bad policies are refused on save.
create or replace function security.abac_check_conditions(p_conditions jsonb)
returns void
language plpgsql
immutable
set search_path to ''
as $function$
declare
  k text;
  want jsonb;
  op text;
  arg jsonb;
begin
  if p_conditions is null or jsonb_typeof(p_conditions) <> 'object' or p_conditions = '{}'::jsonb then
    raise exception 'Add at least one condition, for example {"user.role": "viewer"}';
  end if;
  for k, want in select e.key, e.value from jsonb_each(p_conditions) e loop
    if k !~ '^[a-z_][a-z0-9_]*(\.[a-z_][a-z0-9_]*)*$' then
      raise exception 'Condition name "%" should look like user.role or resource.sensitivity', k;
    end if;
    if jsonb_typeof(want) = 'object' then
      if want = '{}'::jsonb then raise exception 'Condition "%" has no operator', k; end if;
      for op, arg in select e.key, e.value from jsonb_each(want) e loop
        if op in ('eq', 'ne') then
          null;
        elsif op = 'in' then
          if jsonb_typeof(arg) <> 'array' then raise exception 'Condition "%": in needs a list', k; end if;
        elsif op in ('gt', 'gte', 'lt', 'lte') then
          if jsonb_typeof(arg) <> 'number' then raise exception 'Condition "%": % needs a number', k, op; end if;
        elsif op = 'outside' then
          if jsonb_typeof(arg) <> 'array' or jsonb_array_length(arg) <> 2
             or jsonb_typeof(arg -> 0) <> 'number' or jsonb_typeof(arg -> 1) <> 'number' then
            raise exception 'Condition "%": outside needs [start, end], for example [6, 18]', k;
          end if;
        else
          raise exception 'Condition "%": unknown operator "%" (use eq, ne, in, gt, gte, lt, lte, outside)', k, op;
        end if;
      end loop;
    end if;
  end loop;
end;
$function$;

-- True when every condition matches the attributes. A missing attribute never matches.
create or replace function security.abac_match(p_conditions jsonb, p_attrs jsonb)
returns boolean
language plpgsql
immutable
set search_path to ''
as $function$
declare
  k text;
  want jsonb;
  got jsonb;
  op text;
  arg jsonb;
  n numeric;
begin
  if p_conditions is null or jsonb_typeof(p_conditions) <> 'object' or p_conditions = '{}'::jsonb then
    return false;
  end if;
  for k, want in select e.key, e.value from jsonb_each(p_conditions) e loop
    got := p_attrs #> string_to_array(k, '.');
    if got is null or got = 'null'::jsonb then return false; end if;
    if jsonb_typeof(want) <> 'object' then
      if got <> want then return false; end if;
      continue;
    end if;
    for op, arg in select e.key, e.value from jsonb_each(want) e loop
      if op = 'eq' then
        if got <> arg then return false; end if;
      elsif op = 'ne' then
        if got = arg then return false; end if;
      elsif op = 'in' then
        if jsonb_typeof(arg) <> 'array' or not (arg @> jsonb_build_array(got)) then return false; end if;
      elsif op in ('gt', 'gte', 'lt', 'lte', 'outside') then
        if jsonb_typeof(got) <> 'number' then return false; end if;
        n := (got #>> '{}')::numeric;
        if op = 'gt' and not (n > (arg #>> '{}')::numeric) then return false; end if;
        if op = 'gte' and not (n >= (arg #>> '{}')::numeric) then return false; end if;
        if op = 'lt' and not (n < (arg #>> '{}')::numeric) then return false; end if;
        if op = 'lte' and not (n <= (arg #>> '{}')::numeric) then return false; end if;
        if op = 'outside' and n >= (arg ->> 0)::numeric and n < (arg ->> 1)::numeric then return false; end if;
      else
        return false;  -- unknown operator: abac_check_conditions refuses these on save
      end if;
    end loop;
  end loop;
  return true;
end;
$function$;

-- Caller's IP from the API request headers, or null. Never raises.
create or replace function security.request_ip()
returns inet
language plpgsql
stable
set search_path to ''
as $function$
begin
  return nullif(trim(split_part(coalesce(current_setting('request.headers', true)::json ->> 'x-forwarded-for', ''), ',', 1)), '')::inet;
exception when others then
  return null;
end;
$function$;

revoke all on function security.abac_check_conditions(jsonb) from public, anon, authenticated;
revoke all on function security.abac_match(jsonb, jsonb) from public, anon, authenticated;
revoke all on function security.request_ip() from public, anon, authenticated;
