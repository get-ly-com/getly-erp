-- 9040: for platform admins: what each company really earns us, file space limits that can be changed,
-- and copying one company's setup into another.
--   Profit   what a company pays, less AI, messages, file space and its share of common costs. A cost nobody has
--            entered is reported as missing, never counted as zero.
--   Space    was a fixed 5 GB in the code. Now a limit per plan, with an optional limit for one company.
--   Setup    adds only what is missing and never changes what is there. A live company's owner must agree first.
begin;

-- ---------------------------------------------------------------- what things cost us
create table platform.unit_costs (
  kind text primary key check (kind in ('email', 'sms', 'whatsapp', 'storage_gb')),
  usd numeric not null check (usd >= 0 and usd < 1000 and usd <> 'NaN'),
  set_by uuid, set_at timestamptz not null default now()
);
alter table platform.unit_costs enable row level security;
revoke all on platform.unit_costs from public, anon, authenticated;

create function public.platform_unit_cost_save(p_kind text, p_usd numeric) returns void
language plpgsql security definer set search_path to '' as $$
declare me uuid := sysadmin.require_admin(); v_old numeric;
begin
  if p_kind is null or p_kind not in ('email', 'sms', 'whatsapp', 'storage_gb') then raise exception 'Choose a cost'; end if;
  if p_usd < 0 or p_usd = 'NaN' or p_usd >= 1000 then raise exception 'Enter an amount from 0 to 999 in US dollars'; end if;
  select usd into v_old from platform.unit_costs where kind = p_kind;
  if p_usd is null then
    delete from platform.unit_costs where kind = p_kind;
  else
    insert into platform.unit_costs (kind, usd, set_by) values (p_kind, round(p_usd, 6), me)
    on conflict (kind) do update set usd = excluded.usd, set_by = me, set_at = now();
  end if;
  perform sysadmin.log('unit_cost', null, null, jsonb_build_object('kind', p_kind, 'before', v_old, 'after', round(p_usd, 6)));
end $$;

-- The last 30 days for every company, in US dollars
create function public.platform_company_profit(p_env text default 'live') returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare
  v_since timestamptz := now() - interval '30 days';
  v_month date; v_shared numeric; v_fees numeric; v_rates jsonb;
begin
  perform sysadmin.require_admin();
  perform platform.cc_check_env(p_env);
  select coalesce(jsonb_object_agg(kind, usd), '{}'::jsonb) into v_rates from platform.unit_costs;
  -- Common costs come from the latest month someone entered
  select max(month) into v_month from platform.cost_months where line = 'hosting';
  select sum(amount_usd) filter (where line in ('hosting', 'support')), sum(amount_usd) filter (where line = 'payment_fees')
    into v_shared, v_fees from platform.cost_months where month = v_month;

  return (with c as (
      select t.id, t.name, sysadmin.tenant_plan(t.id) as plan from public.tenants t where platform.env_of(t.id) = p_env
    ), pay as (
      select k.tenant_id, sum(k.monthly * k.usd_rate) as usd from platform.contracts k where k.status = 'active' group by 1
    ), ai as (
      select u.tenant_id, sum(u.provider_cost_usd) as cost, sum(u.charge_usd) as charged from core.ai_usage u where u.created_at >= v_since group by 1
    ), sent as (
      select s.tenant_id, sum(s.n) filter (where s.kind = 'email') as emails, sum(s.n) filter (where s.kind = 'sms') as texts,
        sum(s.n) filter (where s.kind = 'whatsapp') as whatsapps
      from (
        select o.tenant_id, o.channel as kind, count(*) as n from core.msg_outbox o where o.sent_at >= v_since and not o.simulated group by 1, 2
        union all
        select m.tenant_id, 'sms', sum(coalesce(m.segments, 1)) from marketing.sms_messages m where m.sent_at >= v_since and not m.simulated group by 1
        union all
        select e.tenant_id, 'email', count(*) from docs.sign_events e where e.event = 'emailed' and e.created_at >= v_since group by 1
      ) s group by 1
    ), space as (
      select split_part(o.name, '/', 1) as folder, sum(coalesce((o.metadata->>'size')::bigint, 0)) as bytes from storage.objects o group by 1
    ), used as (
      select d.tenant_id, sum(d.actions)::numeric as actions from platform.usage_daily d where d.day >= v_since::date group by 1
    ), base as (
      select c.*, coalesce(pay.usd, 0) + coalesce(ai.charged, 0) as revenue, coalesce(ai.cost, 0) as ai_cost,
        coalesce(sent.emails, 0) as emails, coalesce(sent.texts, 0) as texts, coalesce(sent.whatsapps, 0) as whatsapps,
        coalesce(space.bytes, 0) as bytes, coalesce(used.actions, 0) as actions
      from c left join pay on pay.tenant_id = c.id left join ai on ai.tenant_id = c.id left join sent on sent.tenant_id = c.id
        left join space on space.folder = c.id::text left join used on used.tenant_id = c.id
    ), priced as (
      select b.*,
        case when b.emails = 0 then 0 else b.emails * (v_rates->>'email')::numeric end
          + case when b.texts = 0 then 0 else b.texts * (v_rates->>'sms')::numeric end
          + case when b.whatsapps = 0 then 0 else b.whatsapps * (v_rates->>'whatsapp')::numeric end as messages_cost,
        case when b.bytes = 0 then 0 else b.bytes / 1073741824.0 * (v_rates->>'storage_gb')::numeric end as storage_cost,
        -- Shared by how much each company used the app; card fees by what each one pays
        v_shared * coalesce(b.actions / nullif((select sum(actions) from used), 0), 0)
          + case when b.revenue = 0 then 0 else v_fees * b.revenue / (select sum(revenue) from base) end as shared_cost
      from base b
    )
    select jsonb_build_object('days', 30, 'environment', p_env, 'rates', v_rates, 'shared_month', to_char(v_month, 'YYYY-MM'),
      'companies', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'plan', p.plan, 'revenue', round(p.revenue, 2),
          'ai_cost', round(p.ai_cost, 4), 'emails', p.emails, 'texts', p.texts, 'whatsapps', p.whatsapps, 'messages_cost', round(p.messages_cost, 4),
          'bytes', p.bytes, 'space_limit', docs.space_limit(p.id), 'storage_cost', round(p.storage_cost, 4), 'actions', p.actions, 'shared_cost', round(p.shared_cost, 4),
          'profit', round(p.revenue - p.ai_cost - p.messages_cost - p.storage_cost - p.shared_cost, 2)) order by p.revenue desc, p.actions desc, p.name) from priced p), '[]'::jsonb)));
end $$;

-- ---------------------------------------------------------------- file space
alter table sysadmin.plan_limits add column max_storage_gb numeric not null default 5 check (max_storage_gb > 0 and max_storage_gb <= 10000);
create table sysadmin.storage_limits (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  gb numeric not null check (gb > 0 and gb <= 10000),
  reason text not null check (length(btrim(reason)) between 3 and 300),
  set_by uuid, set_at timestamptz not null default now()
);
alter table sysadmin.storage_limits enable row level security;
revoke all on sysadmin.storage_limits from public, anon, authenticated;

create function docs.space_limit(p_tenant uuid) returns bigint language sql stable security definer set search_path to '' as $$
  select (coalesce((select gb from sysadmin.storage_limits where tenant_id = p_tenant),
    (select max_storage_gb from sysadmin.plan_limits where plan = sysadmin.tenant_plan(p_tenant)), 5) * 1073741824)::bigint;
$$;
create function docs.space_check(p_tenant uuid, p_more bigint) returns void language plpgsql stable security definer set search_path to '' as $$
declare v_limit bigint := docs.space_limit(p_tenant);
begin
  if docs.space_used(p_tenant) + p_more > v_limit then
    raise exception 'Your company has used its % GB of file space. Move old files to Trash and empty it, or contact support.', trim_scale(round(v_limit / 1073741824.0, 2));
  end if;
end $$;

-- Only the fixed limit inside the live function changes. If its text is not what we expect, stop rather than guess.
do $patch$
declare
  v_def text := pg_get_functiondef('docs.upload_start(uuid,text,bigint,uuid)'::regprocedure);
  v_new text := regexp_replace(v_def, 'IF docs\.space_used\(p_tenant\) \+ p_size > 5368709120 THEN\s+RAISE EXCEPTION ''[^'']*'';\s+END IF;', 'PERFORM docs.space_check(p_tenant, p_size);');
begin
  if v_new = v_def then raise exception 'docs.upload_start is not the version this change was written for'; end if;
  execute v_new;
end $patch$;

create function docs.space_status(p_tenant uuid) returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  return jsonb_build_object('used', docs.space_used(p_tenant), 'limit', docs.space_limit(p_tenant));
end $$;

create function public.platform_storage_plans() returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform sysadmin.require_admin();
  return jsonb_build_object(
    'plans', (select jsonb_agg(jsonb_build_object('plan', plan, 'gb', max_storage_gb) order by plan) from sysadmin.plan_limits),
    'companies', coalesce((select jsonb_agg(jsonb_build_object('id', s.tenant_id, 'name', t.name, 'gb', s.gb, 'reason', s.reason, 'set_at', s.set_at) order by t.name)
      from sysadmin.storage_limits s join public.tenants t on t.id = s.tenant_id), '[]'::jsonb));
end $$;

create function public.platform_storage_plan_save(p_plan text, p_gb numeric) returns void language plpgsql security definer set search_path to '' as $$
declare v_old numeric;
begin
  perform sysadmin.require_admin();
  if p_gb is null or p_gb <= 0 or p_gb > 10000 then raise exception 'Enter a size from 0.1 to 10,000 GB'; end if;
  select max_storage_gb into v_old from sysadmin.plan_limits where plan = p_plan for update;
  if not found then raise exception 'Unknown plan'; end if;
  update sysadmin.plan_limits set max_storage_gb = p_gb where plan = p_plan;
  perform sysadmin.log('storage_plan', null, null, jsonb_build_object('plan', p_plan, 'before', v_old, 'after', p_gb));
end $$;

-- p_gb null goes back to the plan's limit
create function public.platform_storage_company_save(p_tenant uuid, p_gb numeric, p_reason text) returns void
language plpgsql security definer set search_path to '' as $$
declare me uuid := sysadmin.require_admin(); v_old numeric;
begin
  if not exists (select 1 from public.tenants where id = p_tenant) then raise exception 'Company not found'; end if;
  select gb into v_old from sysadmin.storage_limits where tenant_id = p_tenant;
  if p_gb is null then
    delete from sysadmin.storage_limits where tenant_id = p_tenant;
  else
    if p_gb <= 0 or p_gb > 10000 then raise exception 'Enter a size from 0.1 to 10,000 GB'; end if;
    if length(btrim(coalesce(p_reason, ''))) not between 3 and 300 then raise exception 'Say why in a few words'; end if;
    insert into sysadmin.storage_limits (tenant_id, gb, reason, set_by) values (p_tenant, p_gb, btrim(p_reason), me)
    on conflict (tenant_id) do update set gb = excluded.gb, reason = excluded.reason, set_by = me, set_at = now();
  end if;
  perform sysadmin.log('storage_company', null, p_tenant, jsonb_build_object('before', v_old, 'after', p_gb, 'reason', p_reason));
end $$;

-- ---------------------------------------------------------------- copy a setup into an existing company
create table sysadmin.setup_copies (
  id uuid primary key default gen_random_uuid(),
  source_id uuid not null references public.tenants(id) on delete cascade,
  target_id uuid not null references public.tenants(id) on delete cascade,
  parts text[] not null check (cardinality(parts) between 1 and 10),
  note text not null default '' check (length(note) <= 500),
  status text not null default 'waiting' check (status in ('waiting', 'done', 'refused', 'cancelled')),
  copied jsonb not null default '{}'::jsonb,
  created_by uuid not null, created_at timestamptz not null default now(),
  decided_by uuid, decided_at timestamptz,
  check (source_id <> target_id)
);
create unique index setup_copies_one_waiting on sysadmin.setup_copies (target_id) where status = 'waiting';
create index setup_copies_source on sysadmin.setup_copies (source_id);
create index setup_copies_recent on sysadmin.setup_copies (created_at desc);
alter table sysadmin.setup_copies enable row level security;
revoke all on sysadmin.setup_copies from public, anon, authenticated;

create function core.setup_parts() returns text[] language sql immutable set search_path to '' as $$
  select array['accounts', 'cost_centers', 'payment_terms', 'tax_rates', 'departments', 'roles', 'items', 'services', 'email_templates', 'price_book'];
$$;

create function core.setup_counts(p_tenant uuid) returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object(
    'accounts', (select count(*) from accounting.accounts where tenant_id = p_tenant),
    'cost_centers', (select count(*) from accounting.cost_centers where tenant_id = p_tenant),
    'payment_terms', (select count(*) from accounting.payment_terms where tenant_id = p_tenant),
    'tax_rates', (select count(*) from accounting.tax_rates where tenant_id = p_tenant),
    'departments', (select count(*) from hr.departments where tenant_id = p_tenant),
    'roles', (select count(*) from access.roles where tenant_id = p_tenant),
    'items', (select count(*) from inventory.items where tenant_id = p_tenant),
    'services', (select count(*) from scheduler.services where tenant_id = p_tenant),
    'email_templates', (select count(*) from crm.email_templates where tenant_id = p_tenant),
    'price_book', (select count(*) from field.pb_services where tenant_id = p_tenant));
$$;

-- One customer's prices and wording must never reach another. The source belongs to the same customer, or is one of our own test
-- companies: nobody outside ErpJoy is a member, and it is not a practice copy of a customer.
create function core.setup_source_ok(p_source uuid, p_target uuid) returns boolean language sql stable security definer set search_path to '' as $$
  select (platform.env_of(p_source) = 'test'
      and not exists (select 1 from public.tenant_members m where m.tenant_id = p_source and not exists (select 1 from sysadmin.admins a where a.user_id = m.user_id))
      and not exists (select 1 from sandbox.test_companies c where c.test_tenant_id = p_source))
    or exists (select 1 from platform.account_tenants a join platform.account_tenants b on b.account_id = a.account_id where a.tenant_id = p_source and b.tenant_id = p_target);
$$;

-- Books and departments: everything matched on its code or name
create function core.setup_copy_books(p_source uuid, p_target uuid, p_parts text[]) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare n jsonb := '{}'; c int;
begin
  if 'accounts' = any (p_parts) then
    insert into accounting.accounts (tenant_id, code, name, type, is_system, is_active, is_cash)
    select p_target, s.code, s.name, s.type, false, s.is_active, s.is_cash from accounting.accounts s
    where s.tenant_id = p_source and not exists (select 1 from accounting.accounts x where x.tenant_id = p_target and x.code = s.code);
    get diagnostics c = row_count; n := n || jsonb_build_object('accounts', c);
  end if;
  if 'cost_centers' = any (p_parts) then
    insert into accounting.cost_centers (tenant_id, code, name, is_active)
    select p_target, s.code, s.name, s.is_active from accounting.cost_centers s
    where s.tenant_id = p_source and not exists (select 1 from accounting.cost_centers x where x.tenant_id = p_target and x.code = s.code);
    get diagnostics c = row_count; n := n || jsonb_build_object('cost_centers', c);
  end if;
  if 'payment_terms' = any (p_parts) then
    insert into accounting.payment_terms (tenant_id, term_code, description, net_days, discount_percent, discount_days, is_active, notes)
    select p_target, s.term_code, s.description, s.net_days, s.discount_percent, s.discount_days, s.is_active, s.notes from accounting.payment_terms s
    where s.tenant_id = p_source and not exists (select 1 from accounting.payment_terms x where x.tenant_id = p_target and x.term_code = s.term_code);
    get diagnostics c = row_count; n := n || jsonb_build_object('payment_terms', c);
  end if;
  if 'tax_rates' = any (p_parts) then
    insert into accounting.tax_rates (tenant_id, name, rate, is_active)
    select p_target, s.name, s.rate, s.is_active from accounting.tax_rates s
    where s.tenant_id = p_source and not exists (select 1 from accounting.tax_rates x where x.tenant_id = p_target and x.name = s.name);
    get diagnostics c = row_count; n := n || jsonb_build_object('tax_rates', c);
  end if;
  if 'departments' = any (p_parts) then
    insert into hr.departments (tenant_id, name) select p_target, s.name from hr.departments s
    where s.tenant_id = p_source and not exists (select 1 from hr.departments x where x.tenant_id = p_target and lower(x.name) = lower(s.name));
    get diagnostics c = row_count; n := n || jsonb_build_object('departments', c);
  end if;
  return n;
end $$;

-- Roles the target does not have, with what they may do. People are not moved into them.
create function core.setup_copy_roles(p_source uuid, p_target uuid, p_actor uuid) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v_map jsonb; c int;
begin
  select coalesce(jsonb_object_agg(r.id, gen_random_uuid()), '{}'::jsonb) into v_map from access.roles r
    where r.tenant_id = p_source and not exists (select 1 from access.roles x where x.tenant_id = p_target and lower(x.name) = lower(r.name));
  insert into access.roles (id, tenant_id, name, description, tier, inherits_from, industry, mfa_required, created_by)
    select (v_map->>r.id::text)::uuid, p_target, r.name, r.description, r.tier, null, r.industry, r.mfa_required, p_actor
    from access.roles r where r.tenant_id = p_source and v_map ? r.id::text;
  get diagnostics c = row_count;
  -- A copied role follows the copy of its parent, or the target's own role of the same name
  update access.roles r set inherits_from = coalesce((v_map->>src.inherits_from::text)::uuid,
      (select x.id from access.roles x join access.roles ps on lower(ps.name) = lower(x.name) where ps.id = src.inherits_from and x.tenant_id = p_target limit 1))
    from access.roles src where src.tenant_id = p_source and v_map ? src.id::text and r.id = (v_map->>src.id::text)::uuid and src.inherits_from is not null;
  insert into access.role_permissions (role_id, perm_key, effect, scope, conditions)
    select (v_map->>p.role_id::text)::uuid, p.perm_key, p.effect, p.scope, p.conditions from access.role_permissions p where v_map ? p.role_id::text on conflict do nothing;
  insert into access.field_rules (role_id, module, field, mode)
    select (v_map->>f.role_id::text)::uuid, f.module, f.field, f.mode from access.field_rules f where v_map ? f.role_id::text on conflict do nothing;
  return jsonb_build_object('roles', c);
end $$;

-- Items start with no stock
create function core.setup_copy_sales(p_source uuid, p_target uuid, p_parts text[], p_actor uuid) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare n jsonb := '{}'; c int;
begin
  if 'items' = any (p_parts) then
    insert into inventory.categories (tenant_id, name) select distinct p_target, s.name from inventory.categories s
      where s.tenant_id = p_source and not exists (select 1 from inventory.categories x where x.tenant_id = p_target and lower(x.name) = lower(s.name));
    insert into inventory.items (tenant_id, sku, name, quantity, price, reorder_level, reorder_to, category_id, unit, barcode, tracks_lots, weight_kg)
      select p_target, s.sku, s.name, 0, s.price, s.reorder_level, s.reorder_to,
        (select x.id from inventory.categories x join inventory.categories sc on lower(sc.name) = lower(x.name) where sc.id = s.category_id and x.tenant_id = p_target limit 1),
        s.unit, case when not exists (select 1 from inventory.items b where b.tenant_id = p_target and b.barcode = s.barcode) then s.barcode end, s.tracks_lots, s.weight_kg
      from inventory.items s where s.tenant_id = p_source and not exists (select 1 from inventory.items x where x.tenant_id = p_target and x.sku = s.sku);
    get diagnostics c = row_count; n := n || jsonb_build_object('items', c);
  end if;
  if 'services' = any (p_parts) then
    insert into scheduler.services (tenant_id, name, description, duration_minutes, buffer_minutes, price, location_type, location_detail, is_active, capacity,
        questions, recall_months, late_cancel_hours, late_cancel_fee, no_show_fee, deposit_pct, credits_per_booking)
      select p_target, s.name, s.description, s.duration_minutes, s.buffer_minutes, s.price, s.location_type, s.location_detail, s.is_active, s.capacity,
        s.questions, s.recall_months, s.late_cancel_hours, s.late_cancel_fee, s.no_show_fee, s.deposit_pct, s.credits_per_booking
      from scheduler.services s where s.tenant_id = p_source and not exists (select 1 from scheduler.services x where x.tenant_id = p_target and lower(x.name) = lower(s.name));
    get diagnostics c = row_count; n := n || jsonb_build_object('services', c);
  end if;
  if 'email_templates' = any (p_parts) then
    insert into crm.email_templates (tenant_id, name, subject, body, created_by) select p_target, s.name, s.subject, s.body, p_actor from crm.email_templates s
      where s.tenant_id = p_source and not exists (select 1 from crm.email_templates x where x.tenant_id = p_target and lower(x.name) = lower(s.name));
    get diagnostics c = row_count; n := n || jsonb_build_object('email_templates', c);
  end if;
  if 'price_book' = any (p_parts) then
    insert into field.pb_services (tenant_id, code, name, customer_description, category, family, tier, price, labour_hours, active, created_by)
      select p_target, s.code, s.name, s.customer_description, s.category, s.family,
        -- One "good", "better" or "best" in each family
        case when not exists (select 1 from field.pb_services b where b.tenant_id = p_target and lower(b.family) = lower(s.family) and b.tier = s.tier) then s.tier end,
        s.price, s.labour_hours, s.active, p_actor from field.pb_services s
      where s.tenant_id = p_source and not exists (select 1 from field.pb_services x where x.tenant_id = p_target and lower(x.code) = lower(s.code));
    get diagnostics c = row_count; n := n || jsonb_build_object('price_book', c);
  end if;
  return n;
end $$;

create function core.setup_copy_run(p_id uuid, p_actor uuid) returns jsonb language plpgsql security definer set search_path to '' as $$
declare r sysadmin.setup_copies; n jsonb;
begin
  select * into r from sysadmin.setup_copies where id = p_id and status = 'waiting' for update;
  if not found then raise exception 'That copy has already been decided'; end if;
  if not core.setup_source_ok(r.source_id, r.target_id) then raise exception 'The company to copy from is no longer one of ErpJoy''s own test companies or part of the same customer'; end if;
  n := core.setup_copy_books(r.source_id, r.target_id, r.parts) || core.setup_copy_sales(r.source_id, r.target_id, r.parts, p_actor);
  if 'roles' = any (r.parts) then n := n || core.setup_copy_roles(r.source_id, r.target_id, p_actor); end if;
  update sysadmin.setup_copies set status = 'done', copied = n, decided_by = p_actor, decided_at = now() where id = p_id;
  return n;
end $$;

create function public.platform_setup_preview(p_source uuid, p_target uuid) returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform sysadmin.require_admin();
  if (select count(*) from public.tenants where id in (p_source, p_target)) <> 2 then raise exception 'Choose two different companies'; end if;
  return jsonb_build_object('allowed', core.setup_source_ok(p_source, p_target), 'asks_owner', platform.env_of(p_target) = 'live',
    'source', core.setup_counts(p_source), 'target', core.setup_counts(p_target),
    'source_currency', (select base_currency from accounting.settings where tenant_id = p_source), 'target_currency', (select base_currency from accounting.settings where tenant_id = p_target));
end $$;

create function public.platform_setup_copy(p_source uuid, p_target uuid, p_parts text[], p_note text default '') returns jsonb
language plpgsql security definer set search_path to '' as $$
declare me uuid := sysadmin.require_admin(); v_id uuid; v_parts text[]; v_live boolean; n jsonb;
begin
  if (select count(*) from public.tenants where id in (p_source, p_target)) <> 2 then raise exception 'Choose two different companies'; end if;
  select array_agg(distinct x) into v_parts from unnest(p_parts) x where x = any (core.setup_parts());
  if v_parts is null then raise exception 'Choose at least one thing to copy'; end if;
  if not core.setup_source_ok(p_source, p_target) then raise exception 'You can copy from one of ErpJoy''s own test companies, or between companies of the same customer. One customer''s setup is never given to another.'; end if;
  if exists (select 1 from sysadmin.setup_copies where target_id = p_target and status = 'waiting') then raise exception 'A copy is already waiting for this company''s answer'; end if;
  v_live := platform.env_of(p_target) = 'live';
  insert into sysadmin.setup_copies (source_id, target_id, parts, note, created_by) values (p_source, p_target, v_parts, left(btrim(coalesce(p_note, '')), 500), me) returning id into v_id;
  if v_live then
    perform sysadmin.tell_company(p_target, 'ErpJoy offers to add a ready setup', 'Nothing is added until you agree, and nothing you already have is changed. Open Access to see what it includes.', 'setup:' || v_id);
  else
    n := core.setup_copy_run(v_id, me);
  end if;
  perform sysadmin.log('setup_copy', null, p_target, jsonb_build_object('id', v_id, 'source', p_source, 'parts', v_parts, 'copied', n));
  return jsonb_build_object('id', v_id, 'status', case when v_live then 'waiting' else 'done' end, 'copied', n);
end $$;

create function public.platform_setup_copies() returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform sysadmin.require_admin();
  return coalesce((select jsonb_agg(x order by x.created_at desc) from (
    select c.id, s.name as source, t.name as target, c.parts, c.status, c.copied, c.created_at, c.decided_at
    from sysadmin.setup_copies c join public.tenants s on s.id = c.source_id join public.tenants t on t.id = c.target_id order by c.created_at desc limit 50) x), '[]'::jsonb);
end $$;

create function public.platform_setup_cancel(p_id uuid) returns void language plpgsql security definer set search_path to '' as $$
declare me uuid := sysadmin.require_admin(); v_target uuid;
begin
  update sysadmin.setup_copies set status = 'cancelled', decided_by = me, decided_at = now() where id = p_id and status = 'waiting' returning target_id into v_target;
  if v_target is null then raise exception 'That copy has already been decided'; end if;
  perform sysadmin.log('setup_copy_cancelled', null, v_target, jsonb_build_object('id', p_id));
end $$;

-- The company's side: its owner sees the offer and decides
create function core.setup_offers(p_tenant uuid) returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid() and role = 'owner') or not access.signin_ok(p_tenant) then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'note', c.note, 'created_at', c.created_at,
      'parts', (select jsonb_object_agg(k, core.setup_counts(c.source_id)->k) from unnest(c.parts) k)))
    from sysadmin.setup_copies c where c.target_id = p_tenant and c.status = 'waiting'), '[]'::jsonb);
end $$;

create function core.setup_offer_decide(p_tenant uuid, p_id uuid, p_accept boolean) returns jsonb language plpgsql security definer set search_path to '' as $$
declare n jsonb;
begin
  if not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid() and role = 'owner') or not access.signin_ok(p_tenant) then raise exception 'Only an owner can decide this'; end if;
  if p_accept is null then raise exception 'Choose yes or no'; end if;
  perform 1 from sysadmin.setup_copies where id = p_id and target_id = p_tenant and status = 'waiting' for update;
  if not found then raise exception 'That offer is no longer open'; end if;
  if p_accept then
    n := core.setup_copy_run(p_id, auth.uid());
  else
    update sysadmin.setup_copies set status = 'refused', decided_by = auth.uid(), decided_at = now() where id = p_id;
  end if;
  perform access.log(p_tenant, case when p_accept then 'setup_copy_accepted' else 'setup_copy_refused' end, null, auth.uid(), jsonb_build_object('id', p_id, 'copied', n));
  return jsonb_build_object('copied', n);
end $$;

-- ---------------------------------------------------------------- who may call what
do $grants$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, n.nspname || '.' || p.proname as name from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'public' and p.proname in ('platform_unit_cost_save', 'platform_company_profit', 'platform_storage_plans', 'platform_storage_plan_save', 'platform_storage_company_save',
        'platform_setup_preview', 'platform_setup_copy', 'platform_setup_copies', 'platform_setup_cancel'))
      or (n.nspname = 'docs' and p.proname in ('space_limit', 'space_check', 'space_status'))
      or (n.nspname = 'core' and p.proname in ('setup_parts', 'setup_counts', 'setup_source_ok', 'setup_copy_books', 'setup_copy_roles', 'setup_copy_sales', 'setup_copy_run', 'setup_offers', 'setup_offer_decide')) loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.name like 'public.%' or f.name in ('docs.space_status', 'core.setup_offers', 'core.setup_offer_decide') then execute format('grant execute on function %s to authenticated', f.sig); end if;
  end loop;
end $grants$;
notify pgrst, 'reload schema';
commit;
