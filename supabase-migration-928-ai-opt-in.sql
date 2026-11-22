-- 928: AI is opt-in per company (Settings → AI)
--
-- Founder decision 2026-11-21: rules first, no AI by default. Features that cannot work without AI ask the
-- company to switch it on, with two choices:
--   own_key  the company's own Anthropic API key; their provider bills them, Get-ly charges nothing
--   getly    Get-ly's key, model claude-haiku-5-5, charged at 3x Get-ly's provider cost
-- Every call goes through core.ai_begin (choice, cap, key) and core.ai_record (meter). A hard monthly cap stops
-- calls once the month's charge (getly) or provider cost (own_key) reaches it. Nothing is charged to a card yet:
-- Stripe is not connected for in-app charges, so the amount owed is metered and shown only.
--
-- Keys: the API route encrypts the key with AES-256-GCM using AI_KEYS_SECRET (server env) before it reaches
-- the database, so the database and the browser only ever see ciphertext and the last 4 characters.

create table if not exists core.ai_settings (
  tenant_id uuid primary key,
  mode text not null default 'off' check (mode in ('off','own_key','getly')),
  key_cipher text,
  key_last4 text,
  key_added_at timestamptz,
  key_tested_at timestamptz,
  monthly_cap_usd numeric not null default 25 check (monthly_cap_usd >= 0 and monthly_cap_usd <= 10000),
  getly_terms_accepted_at timestamptz,
  getly_terms_accepted_by uuid,
  updated_by uuid,
  updated_at timestamptz not null default now()
);
alter table core.ai_settings enable row level security;

create table if not exists core.ai_prices (
  model text primary key,
  input_per_mtok numeric not null,     -- provider price, USD per million input tokens
  output_per_mtok numeric not null,    -- provider price, USD per million output tokens
  long_input_per_mtok numeric,         -- above long_from input tokens, if the provider prices long prompts higher
  long_output_per_mtok numeric,
  long_from int,
  markup numeric not null default 3,   -- Get-ly AI price = provider cost x markup
  updated_at timestamptz not null default now()
);
alter table core.ai_prices enable row level security;
insert into core.ai_prices(model, input_per_mtok, output_per_mtok, long_input_per_mtok, long_output_per_mtok, long_from, markup)
values ('claude-haiku-5-5', 0.10, 0.50, 0.50, 2.50, 100000, 3)
on conflict (model) do update set input_per_mtok = excluded.input_per_mtok, output_per_mtok = excluded.output_per_mtok,
  long_input_per_mtok = excluded.long_input_per_mtok, long_output_per_mtok = excluded.long_output_per_mtok,
  long_from = excluded.long_from, markup = excluded.markup, updated_at = now();

create table if not exists core.ai_usage (
  id bigint generated always as identity primary key,
  tenant_id uuid not null,
  user_id uuid,
  feature text not null,
  mode text not null,
  model text not null,
  input_tokens int not null,
  output_tokens int not null,
  provider_cost_usd numeric not null,
  charge_usd numeric not null,           -- what Get-ly charges (0 with the company's own key)
  created_at timestamptz not null default now()
);
create index if not exists ai_usage_tenant_month on core.ai_usage(tenant_id, created_at);
alter table core.ai_usage enable row level security;

create or replace function core.ai_member_role(p_tenant uuid)
returns text language plpgsql stable security definer set search_path = '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null then raise exception 'Not a member of this company' using errcode = '42501'; end if;
  return r;
end $$;

create or replace function core.ai_month_spend(p_tenant uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'calls', count(*),
    'charge', round(coalesce(sum(charge_usd),0), 4),
    'provider_cost', round(coalesce(sum(provider_cost_usd),0), 4),
    'counted', round(coalesce(sum(case when mode = 'getly' then charge_usd else provider_cost_usd end),0), 4))
  from core.ai_usage where tenant_id = p_tenant and created_at >= date_trunc('month', now());
$$;

-- What the page shows. Any member sees whether AI is on; owners and admins also see usage.
create or replace function core.ai_status(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := core.ai_member_role(p_tenant); s core.ai_settings; p core.ai_prices; manage boolean;
begin
  select * into s from core.ai_settings where tenant_id = p_tenant;
  select * into p from core.ai_prices where model = 'claude-haiku-5-5';
  manage := v_role in ('owner','admin');
  return jsonb_build_object(
    'mode', coalesce(s.mode, 'off'),
    'can_manage', manage,
    'has_key', s.key_cipher is not null,
    'key_last4', s.key_last4,
    'key_added_at', s.key_added_at,
    'key_tested_at', s.key_tested_at,
    'cap', coalesce(s.monthly_cap_usd, 25),
    'terms_accepted_at', s.getly_terms_accepted_at,
    'model', 'claude-haiku-5-5',
    'price', jsonb_build_object('input', p.input_per_mtok * p.markup, 'output', p.output_per_mtok * p.markup,
                                'provider_input', p.input_per_mtok, 'provider_output', p.output_per_mtok, 'markup', p.markup),
    'month', core.ai_month_spend(p_tenant),
    'recent', case when manage then coalesce((select jsonb_agg(x order by x->>'at' desc) from (
        select jsonb_build_object('at', u.created_at, 'feature', u.feature, 'mode', u.mode, 'input', u.input_tokens, 'output', u.output_tokens,
                                  'charge', round(u.charge_usd, 4), 'provider_cost', round(u.provider_cost_usd, 4),
                                  'by', (select email from auth.users where id = u.user_id)) x
        from core.ai_usage u where u.tenant_id = p_tenant order by u.created_at desc limit 25) q), '[]'::jsonb) end,
    'by_feature', case when manage then coalesce((select jsonb_object_agg(feature, jsonb_build_object('calls', n, 'charge', c))
        from (select feature, count(*) n, round(sum(charge_usd),4) c from core.ai_usage
              where tenant_id = p_tenant and created_at >= date_trunc('month', now()) group by feature) f), '{}'::jsonb) end);
end $$;

create or replace function core.ai_configure(p_tenant uuid, p_mode text, p_cap numeric, p_accept_getly boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := core.ai_member_role(p_tenant); s core.ai_settings;
begin
  if v_role not in ('owner','admin') then raise exception 'Only the owner or an admin can change AI settings' using errcode = '42501'; end if;
  if p_mode not in ('off','own_key','getly') then raise exception 'Choose off, your own key, or Get-ly AI'; end if;
  if p_cap is null or p_cap < 0 or p_cap > 10000 then raise exception 'Monthly limit must be between 0 and 10,000 USD'; end if;
  select * into s from core.ai_settings where tenant_id = p_tenant;
  if p_mode = 'own_key' and (s.key_cipher is null) then raise exception 'Add and test your API key first'; end if;
  if p_mode = 'getly' and not coalesce(p_accept_getly, false) and s.getly_terms_accepted_at is null then
    raise exception 'Confirm the Get-ly AI price first';
  end if;
  insert into core.ai_settings(tenant_id, mode, monthly_cap_usd, updated_by, updated_at,
                               getly_terms_accepted_at, getly_terms_accepted_by)
  values (p_tenant, p_mode, p_cap, (select auth.uid()), now(),
          case when p_mode = 'getly' and p_accept_getly then now() end, case when p_mode = 'getly' and p_accept_getly then (select auth.uid()) end)
  on conflict (tenant_id) do update set mode = excluded.mode, monthly_cap_usd = excluded.monthly_cap_usd,
    updated_by = excluded.updated_by, updated_at = now(),
    getly_terms_accepted_at = coalesce(case when p_mode = 'getly' and p_accept_getly then now() end, core.ai_settings.getly_terms_accepted_at),
    getly_terms_accepted_by = coalesce(case when p_mode = 'getly' and p_accept_getly then (select auth.uid()) end, core.ai_settings.getly_terms_accepted_by);
  return jsonb_build_object('success', true);
end $$;

-- Called by the API route after it has tested and encrypted the key; the browser never sends the plain key here
create or replace function core.ai_set_key(p_tenant uuid, p_cipher text, p_last4 text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := core.ai_member_role(p_tenant);
begin
  if v_role not in ('owner','admin') then raise exception 'Only the owner or an admin can add an API key' using errcode = '42501'; end if;
  if p_cipher !~ '^v1:[A-Za-z0-9+/=]+:[A-Za-z0-9+/=]+:[A-Za-z0-9+/=]+$' or length(p_cipher) > 2000 then raise exception 'That key could not be stored'; end if;
  if p_last4 !~ '^[A-Za-z0-9_-]{4}$' then raise exception 'That key could not be stored'; end if;
  insert into core.ai_settings(tenant_id, key_cipher, key_last4, key_added_at, key_tested_at, updated_by)
  values (p_tenant, p_cipher, p_last4, now(), now(), (select auth.uid()))
  on conflict (tenant_id) do update set key_cipher = excluded.key_cipher, key_last4 = excluded.key_last4,
    key_added_at = now(), key_tested_at = now(), updated_by = excluded.updated_by, updated_at = now();
  return jsonb_build_object('success', true);
end $$;

create or replace function core.ai_key_tested(p_tenant uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := core.ai_member_role(p_tenant);
begin
  if v_role not in ('owner','admin') then raise exception 'Only the owner or an admin can test the key' using errcode = '42501'; end if;
  update core.ai_settings set key_tested_at = now() where tenant_id = p_tenant;
  return jsonb_build_object('success', true);
end $$;

create or replace function core.ai_remove_key(p_tenant uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := core.ai_member_role(p_tenant);
begin
  if v_role not in ('owner','admin') then raise exception 'Only the owner or an admin can remove the key' using errcode = '42501'; end if;
  update core.ai_settings set key_cipher = null, key_last4 = null, key_added_at = null, key_tested_at = null,
    mode = case when mode = 'own_key' then 'off' else mode end, updated_by = (select auth.uid()), updated_at = now()
  where tenant_id = p_tenant;
  return jsonb_build_object('success', true);
end $$;

-- Gate for every AI call: is AI on for this company, is the month's limit left, which key to use.
-- Returns the encrypted key only (own_key); only the server holds AI_KEYS_SECRET to decrypt it.
create or replace function core.ai_begin(p_tenant uuid, p_feature text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := core.ai_member_role(p_tenant); s core.ai_settings; spent numeric;
begin
  select * into s from core.ai_settings where tenant_id = p_tenant;
  if s.mode is null or s.mode = 'off' then
    return jsonb_build_object('allowed', false, 'reason', 'off', 'can_manage', v_role in ('owner','admin'));
  end if;
  spent := (core.ai_month_spend(p_tenant)->>'counted')::numeric;
  if spent >= s.monthly_cap_usd then
    return jsonb_build_object('allowed', false, 'reason', 'cap', 'cap', s.monthly_cap_usd, 'spent', spent, 'can_manage', v_role in ('owner','admin'));
  end if;
  return jsonb_build_object('allowed', true, 'mode', s.mode, 'model', 'claude-haiku-5-5',
    'key_cipher', case when s.mode = 'own_key' then s.key_cipher end, 'left', round(s.monthly_cap_usd - spent, 4));
end $$;

-- Meter one call. Cost comes from core.ai_prices, never from the caller.
create or replace function core.ai_record(p_tenant uuid, p_feature text, p_model text, p_input int, p_output int)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := core.ai_member_role(p_tenant); s core.ai_settings; p core.ai_prices; cost numeric; long boolean;
begin
  if p_input is null or p_output is null or p_input < 0 or p_output < 0 or p_input > 2000000 or p_output > 200000 then
    raise exception 'Bad token counts';
  end if;
  if p_feature !~ '^[a-z_]{2,40}$' then raise exception 'Bad feature name'; end if;
  select * into s from core.ai_settings where tenant_id = p_tenant;
  if s.mode is null or s.mode = 'off' then raise exception 'AI is off for this company'; end if;
  select * into p from core.ai_prices where model = p_model;
  if p.model is null then raise exception 'Unknown model'; end if;
  long := p.long_from is not null and p_input > p.long_from;
  cost := (p_input * case when long then coalesce(p.long_input_per_mtok, p.input_per_mtok) else p.input_per_mtok end
         + p_output * case when long then coalesce(p.long_output_per_mtok, p.output_per_mtok) else p.output_per_mtok end) / 1000000.0;
  insert into core.ai_usage(tenant_id, user_id, feature, mode, model, input_tokens, output_tokens, provider_cost_usd, charge_usd)
  values (p_tenant, (select auth.uid()), p_feature, s.mode, p_model, p_input, p_output, cost,
          case when s.mode = 'getly' then cost * p.markup else 0 end);
  return jsonb_build_object('success', true, 'charge', case when s.mode = 'getly' then round(cost * p.markup, 6) else 0 end);
end $$;

revoke all on function core.ai_member_role(uuid), core.ai_month_spend(uuid), core.ai_status(uuid), core.ai_configure(uuid, text, numeric, boolean),
  core.ai_set_key(uuid, text, text), core.ai_key_tested(uuid), core.ai_remove_key(uuid), core.ai_begin(uuid, text),
  core.ai_record(uuid, text, text, int, int) from public, anon;
grant execute on function core.ai_status(uuid), core.ai_configure(uuid, text, numeric, boolean), core.ai_set_key(uuid, text, text),
  core.ai_key_tested(uuid), core.ai_remove_key(uuid), core.ai_begin(uuid, text), core.ai_record(uuid, text, text, int, int) to authenticated;
