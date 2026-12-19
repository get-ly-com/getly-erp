-- 6900 Distribution network (platform admin only).
-- Worldwide distributor/reseller engine for ErpJoy: territories by country, tiers,
-- applications, lead routing, deals, commissions, payouts and an autopilot that runs the
-- whole game daily (route leads, rescue stale deals, promote/demote tiers, flag dormant
-- distributors, accrue commissions, find uncovered countries to recruit in).
-- Distributors will sign in on their own portal later; user_id links them to auth.users.
-- Every function checks public.am_platform_admin(); tables have RLS on with no policies,
-- so nothing is readable except through these functions.

create schema if not exists distribution;
grant usage on schema distribution to authenticated;

create table if not exists distribution.tiers (
  code text primary key,
  name text not null,
  rank int not null unique,
  commission_pct numeric(5,2) not null check (commission_pct between 0 and 60),
  recurring_pct numeric(5,2) not null default 0 check (recurring_pct between 0 and 60),
  min_annual_revenue numeric(14,2) not null default 0,
  min_active_customers int not null default 0,
  exclusive_territory boolean not null default false
);

insert into distribution.tiers values
  ('referral', 'Referral partner', 1, 10, 0, 0, 0, false),
  ('silver',   'Silver reseller',  2, 20, 10, 10000, 3, false),
  ('gold',     'Gold distributor', 3, 30, 15, 50000, 10, false),
  ('master',   'Master distributor', 4, 40, 20, 250000, 40, true)
on conflict (code) do nothing;

create table if not exists distribution.distributors (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users(id) on delete set null,
  company_name text not null check (length(company_name) between 2 and 200),
  contact_name text,
  email text not null check (email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  phone text,
  website text,
  home_country char(2) not null,
  languages text[] not null default '{en}',
  trades text[] not null default '{}',
  tier text not null default 'referral' references distribution.tiers(code),
  status text not null default 'applied'
    check (status in ('applied','vetting','active','paused','dormant','terminated','rejected')),
  fit_score int not null default 0 check (fit_score between 0 and 100),
  capacity int not null default 25 check (capacity > 0),
  last_activity_at timestamptz,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists distributors_email_uq on distribution.distributors (lower(email));

create table if not exists distribution.territories (
  id uuid primary key default gen_random_uuid(),
  distributor_id uuid not null references distribution.distributors(id) on delete cascade,
  country char(2) not null,
  region text,
  trade text,
  exclusive boolean not null default false,
  created_at timestamptz not null default now()
);
create unique index if not exists territories_exclusive_uq
  on distribution.territories (country, coalesce(region,''), coalesce(trade,'')) where exclusive;
create index if not exists territories_country_idx on distribution.territories (country);

create table if not exists distribution.leads (
  id uuid primary key default gen_random_uuid(),
  company_name text not null,
  country char(2) not null,
  trade text,
  source text not null default 'website',
  est_value numeric(14,2) not null default 0,
  distributor_id uuid references distribution.distributors(id) on delete set null,
  status text not null default 'new'
    check (status in ('new','routed','accepted','won','lost','returned')),
  routed_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists leads_status_idx on distribution.leads (status, country);

create table if not exists distribution.deals (
  id uuid primary key default gen_random_uuid(),
  distributor_id uuid not null references distribution.distributors(id) on delete cascade,
  lead_id uuid references distribution.leads(id) on delete set null,
  customer_name text not null,
  country char(2) not null,
  stage text not null default 'registered'
    check (stage in ('registered','demo','proposal','won','lost')),
  annual_value numeric(14,2) not null default 0 check (annual_value >= 0),
  tenant_id uuid,
  registered_at timestamptz not null default now(),
  protected_until timestamptz not null default now() + interval '90 days',
  stage_changed_at timestamptz not null default now(),
  closed_at timestamptz
);
create index if not exists deals_distributor_idx on distribution.deals (distributor_id, stage);

create table if not exists distribution.commissions (
  id uuid primary key default gen_random_uuid(),
  distributor_id uuid not null references distribution.distributors(id) on delete cascade,
  deal_id uuid not null references distribution.deals(id) on delete cascade,
  kind text not null check (kind in ('first_year','recurring')),
  period date not null,
  amount numeric(14,2) not null check (amount >= 0),
  status text not null default 'accrued' check (status in ('accrued','approved','paid','clawed_back')),
  payout_id uuid,
  created_at timestamptz not null default now(),
  unique (deal_id, kind, period)
);

create table if not exists distribution.payouts (
  id uuid primary key default gen_random_uuid(),
  distributor_id uuid not null references distribution.distributors(id) on delete cascade,
  amount numeric(14,2) not null,
  currency char(3) not null default 'USD',
  status text not null default 'draft' check (status in ('draft','approved','paid','cancelled')),
  created_at timestamptz not null default now(),
  paid_at timestamptz
);

create table if not exists distribution.autopilot_settings (
  id boolean primary key default true check (id),
  enabled boolean not null default false,
  route_leads boolean not null default true,
  rescue_stale_days int not null default 21,
  dormant_days int not null default 60,
  auto_tier boolean not null default true,
  accrue_commissions boolean not null default true,
  updated_at timestamptz not null default now()
);
insert into distribution.autopilot_settings (id) values (true) on conflict do nothing;

create table if not exists distribution.autopilot_log (
  id bigserial primary key,
  ran_at timestamptz not null default now(),
  action text not null,
  subject_id uuid,
  detail jsonb not null default '{}'
);

alter table distribution.tiers enable row level security;
alter table distribution.distributors enable row level security;
alter table distribution.territories enable row level security;
alter table distribution.leads enable row level security;
alter table distribution.deals enable row level security;
alter table distribution.commissions enable row level security;
alter table distribution.payouts enable row level security;
alter table distribution.autopilot_settings enable row level security;
alter table distribution.autopilot_log enable row level security;

-- Guard
create or replace function distribution._guard() returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce(public.am_platform_admin(), false) then
    raise exception 'Platform admins only' using errcode = '42501';
  end if;
end $$;

-- Best distributor for a lead: exclusive territory owner first, then active distributor
-- covering the country with spare capacity, highest tier, best win rate, fewest open leads.
create or replace function distribution._best_distributor(p_country char(2), p_trade text)
returns uuid language sql stable security definer set search_path = '' as $$
  with load as (
    select distributor_id, count(*) open_leads
    from distribution.leads where status in ('routed','accepted') group by distributor_id
  ), wins as (
    select distributor_id,
      count(*) filter (where stage = 'won')::numeric / greatest(count(*) filter (where stage in ('won','lost')), 1) win_rate
    from distribution.deals group by distributor_id
  )
  select d.id
  from distribution.distributors d
  join distribution.territories t on t.distributor_id = d.id and t.country = p_country
    and (t.trade is null or t.trade = p_trade)
  join distribution.tiers tr on tr.code = d.tier
  left join load l on l.distributor_id = d.id
  left join wins w on w.distributor_id = d.id
  where d.status = 'active' and coalesce(l.open_leads, 0) < d.capacity
  order by t.exclusive desc, tr.rank desc, coalesce(w.win_rate, 0) desc, coalesce(l.open_leads, 0)
  limit 1
$$;

-- Autopilot: one pass of the whole game. Safe to run repeatedly.
create or replace function distribution.run_autopilot(p_force boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  s distribution.autopilot_settings;
  v_routed int := 0; v_rescued int := 0; v_dormant int := 0; v_tiered int := 0; v_accrued int := 0;
  r record; v_target uuid;
begin
  if auth.uid() is not null then perform distribution._guard(); end if;
  select * into s from distribution.autopilot_settings;
  if not s.enabled and not p_force then return jsonb_build_object('skipped', 'autopilot off'); end if;

  -- 1. Route new and returned leads
  if s.route_leads then
    for r in select id, country, trade from distribution.leads where status in ('new','returned') loop
      v_target := distribution._best_distributor(r.country, r.trade);
      if v_target is not null then
        update distribution.leads set distributor_id = v_target, status = 'routed', routed_at = now() where id = r.id;
        insert into distribution.autopilot_log (action, subject_id, detail)
          values ('lead_routed', r.id, jsonb_build_object('distributor', v_target));
        v_routed := v_routed + 1;
      end if;
    end loop;
  end if;

  -- 2. Rescue stale leads: routed but untouched -> back to the pool for another distributor
  for r in select id, distributor_id from distribution.leads
    where status = 'routed' and routed_at < now() - make_interval(days => s.rescue_stale_days) loop
    update distribution.leads set status = 'returned', distributor_id = null where id = r.id;
    insert into distribution.autopilot_log (action, subject_id, detail)
      values ('lead_rescued', r.id, jsonb_build_object('from', r.distributor_id));
    v_rescued := v_rescued + 1;
  end loop;

  -- 3. Dormant distributors
  with u as (
    update distribution.distributors set status = 'dormant', updated_at = now()
    where status = 'active' and coalesce(last_activity_at, created_at) < now() - make_interval(days => s.dormant_days)
    returning id
  ) select count(*) into v_dormant from u;

  -- 4. Tier up/down from trailing 12-month won revenue and live customers
  if s.auto_tier then
    for r in
      select d.id, d.tier,
        (select tr.code from distribution.tiers tr
          where tr.min_annual_revenue <= coalesce(x.rev, 0) and tr.min_active_customers <= coalesce(x.cust, 0)
          order by tr.rank desc limit 1) new_tier
      from distribution.distributors d
      left join lateral (
        select sum(annual_value) rev, count(*) cust from distribution.deals
        where distributor_id = d.id and stage = 'won' and closed_at > now() - interval '12 months'
      ) x on true
      where d.status = 'active'
    loop
      if r.new_tier is distinct from r.tier then
        update distribution.distributors set tier = r.new_tier, updated_at = now() where id = r.id;
        insert into distribution.autopilot_log (action, subject_id, detail)
          values ('tier_changed', r.id, jsonb_build_object('from', r.tier, 'to', r.new_tier));
        v_tiered := v_tiered + 1;
      end if;
    end loop;
  end if;

  -- 5. Accrue commissions on won deals (first year once, recurring each anniversary)
  if s.accrue_commissions then
    with ins as (
      insert into distribution.commissions (distributor_id, deal_id, kind, period, amount)
      select dl.distributor_id, dl.id,
        case when y.n = 0 then 'first_year' else 'recurring' end,
        (dl.closed_at + make_interval(years => y.n))::date,
        round(dl.annual_value * case when y.n = 0 then tr.commission_pct else tr.recurring_pct end / 100, 2)
      from distribution.deals dl
      join distribution.distributors d on d.id = dl.distributor_id
      join distribution.tiers tr on tr.code = d.tier
      cross join lateral (select extract(year from age(now(), dl.closed_at))::int n) y
      where dl.stage = 'won' and dl.closed_at is not null
      on conflict (deal_id, kind, period) do nothing
      returning 1
    ) select count(*) into v_accrued from ins;
  end if;

  insert into distribution.autopilot_log (action, detail) values ('run', jsonb_build_object(
    'routed', v_routed, 'rescued', v_rescued, 'dormant', v_dormant, 'tier_changes', v_tiered, 'commissions', v_accrued));
  return jsonb_build_object('routed', v_routed, 'rescued', v_rescued, 'dormant', v_dormant,
    'tier_changes', v_tiered, 'commissions', v_accrued);
end $$;

-- Admin overview: KPIs, world coverage, leaderboard, queue, recruit targets, recent autopilot.
create or replace function distribution.admin_overview() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform distribution._guard();
  return jsonb_build_object(
    'kpis', (select jsonb_build_object(
      'active', count(*) filter (where status = 'active'),
      'applied', count(*) filter (where status in ('applied','vetting')),
      'dormant', count(*) filter (where status = 'dormant'),
      'countries', (select count(distinct t.country) from distribution.territories t
                    join distribution.distributors x on x.id = t.distributor_id and x.status = 'active'),
      'pipeline', (select coalesce(sum(annual_value),0) from distribution.deals where stage not in ('won','lost')),
      'won_12m', (select coalesce(sum(annual_value),0) from distribution.deals where stage = 'won' and closed_at > now() - interval '12 months'),
      'owed', (select coalesce(sum(amount),0) from distribution.commissions where status in ('accrued','approved')),
      'unrouted', (select count(*) from distribution.leads where status in ('new','returned'))
    ) from distribution.distributors),
    'tiers', (select coalesce(jsonb_agg(to_jsonb(t) order by t.rank), '[]') from distribution.tiers t),
    'settings', (select to_jsonb(s) from distribution.autopilot_settings s),
    'distributors', (select coalesce(jsonb_agg(x order by x->>'status', (x->>'won')::numeric desc), '[]') from (
      select jsonb_build_object('id', d.id, 'company_name', d.company_name, 'email', d.email,
        'home_country', d.home_country, 'tier', d.tier, 'status', d.status, 'fit_score', d.fit_score,
        'countries', (select coalesce(array_agg(distinct country), '{}') from distribution.territories where distributor_id = d.id),
        'open_leads', (select count(*) from distribution.leads where distributor_id = d.id and status in ('routed','accepted')),
        'won', (select coalesce(sum(annual_value),0) from distribution.deals where distributor_id = d.id and stage = 'won'),
        'last_activity_at', d.last_activity_at) x
      from distribution.distributors d where d.status <> 'rejected' limit 500) q),
    'recruit_targets', (select coalesce(jsonb_agg(jsonb_build_object('country', country, 'leads', n) order by n desc), '[]') from (
      select l.country, count(*) n from distribution.leads l
      where l.status in ('new','returned')
        and not exists (select 1 from distribution.territories t join distribution.distributors d
                        on d.id = t.distributor_id and d.status = 'active' where t.country = l.country)
      group by l.country order by n desc limit 15) r),
    'log', (select coalesce(jsonb_agg(to_jsonb(g) order by g.ran_at desc), '[]') from (
      select ran_at, action, subject_id, detail from distribution.autopilot_log order by id desc limit 30) g)
  );
end $$;

create or replace function distribution.admin_save_distributor(p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform distribution._guard();
  if coalesce(trim(p->>'company_name'), '') = '' or coalesce(trim(p->>'email'), '') = '' then
    raise exception 'Company name and email are required';
  end if;
  if length(coalesce(p->>'home_country','')) <> 2 then raise exception 'Home country must be a 2-letter code'; end if;
  insert into distribution.distributors (id, company_name, contact_name, email, phone, website, home_country, tier, status, capacity, notes)
  values (coalesce((p->>'id')::uuid, gen_random_uuid()), trim(p->>'company_name'), p->>'contact_name', lower(trim(p->>'email')),
    p->>'phone', p->>'website', upper(p->>'home_country'), coalesce(p->>'tier','referral'),
    coalesce(p->>'status','applied'), coalesce((p->>'capacity')::int, 25), p->>'notes')
  on conflict (id) do update set company_name = excluded.company_name, contact_name = excluded.contact_name,
    email = excluded.email, phone = excluded.phone, website = excluded.website, home_country = excluded.home_country,
    tier = excluded.tier, status = excluded.status, capacity = excluded.capacity, notes = excluded.notes, updated_at = now()
  returning id into v_id;
  return v_id;
end $$;

create or replace function distribution.admin_set_status(p_id uuid, p_status text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform distribution._guard();
  update distribution.distributors set status = p_status, updated_at = now(),
    last_activity_at = case when p_status = 'active' then now() else last_activity_at end
  where id = p_id;
  if not found then raise exception 'Distributor not found'; end if;
end $$;

create or replace function distribution.admin_add_territory(p_distributor uuid, p_country text, p_exclusive boolean default false, p_trade text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform distribution._guard();
  if length(coalesce(p_country,'')) <> 2 then raise exception 'Country must be a 2-letter code'; end if;
  insert into distribution.territories (distributor_id, country, exclusive, trade)
  values (p_distributor, upper(p_country), p_exclusive, nullif(trim(p_trade), ''));
exception when unique_violation then
  raise exception 'Another distributor already holds % exclusively', upper(p_country);
end $$;

create or replace function distribution.admin_save_settings(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform distribution._guard();
  update distribution.autopilot_settings set
    enabled = coalesce((p->>'enabled')::boolean, enabled),
    route_leads = coalesce((p->>'route_leads')::boolean, route_leads),
    rescue_stale_days = greatest(coalesce((p->>'rescue_stale_days')::int, rescue_stale_days), 1),
    dormant_days = greatest(coalesce((p->>'dormant_days')::int, dormant_days), 7),
    auto_tier = coalesce((p->>'auto_tier')::boolean, auto_tier),
    accrue_commissions = coalesce((p->>'accrue_commissions')::boolean, accrue_commissions),
    updated_at = now();
end $$;

-- Bundle approved/accrued commissions into a draft payout per distributor.
create or replace function distribution.admin_build_payouts() returns int
language plpgsql security definer set search_path = '' as $$
declare r record; v_pid uuid; v_n int := 0;
begin
  perform distribution._guard();
  for r in select distributor_id, sum(amount) total from distribution.commissions
    where status in ('accrued','approved') and payout_id is null group by distributor_id having sum(amount) > 0 loop
    insert into distribution.payouts (distributor_id, amount) values (r.distributor_id, r.total) returning id into v_pid;
    update distribution.commissions set payout_id = v_pid, status = 'approved'
      where distributor_id = r.distributor_id and status in ('accrued','approved') and payout_id is null;
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;

revoke all on all functions in schema distribution from public;
grant execute on function distribution.admin_overview(), distribution.admin_save_distributor(jsonb),
  distribution.admin_set_status(uuid, text), distribution.admin_add_territory(uuid, text, boolean, text),
  distribution.admin_save_settings(jsonb), distribution.admin_build_payouts(),
  distribution.run_autopilot(boolean) to authenticated;

-- Daily autopilot at 03:15 UTC (does nothing while settings.enabled is false)
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'distribution-autopilot';
    perform cron.schedule('distribution-autopilot', '15 3 * * *', 'select distribution.run_autopilot(false)');
  end if;
end $$;
