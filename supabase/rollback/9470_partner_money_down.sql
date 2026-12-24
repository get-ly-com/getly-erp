-- Undo 9470. Refuses once commission from real payments exists: going back would lose what partners are owed.
do $$ begin
  if exists (select 1 from distribution.commissions where invoice is not null) then
    raise exception 'Commission from customer payments exists. Keep 9470 and fix forward.'; end if;
end $$;
drop trigger if exists distribution_charge_paid on sysadmin.plan_charges;
drop trigger if exists distribution_refund on sysadmin.plan_refunds;
drop function if exists distribution._on_charge_paid(), distribution._on_refund(), distribution._apply_refund(text), distribution._drop_empty_payout(uuid), distribution._run_leads();
drop function distribution.admin_cancel_commission(uuid, text), distribution.admin_link_deal(uuid, uuid), distribution.admin_set_tier(uuid, text),
  distribution.admin_mark_payout_paid(uuid), distribution.admin_lock_payout(uuid, numeric), distribution.admin_unlock_payout(uuid);

create or replace function distribution._guard() returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce(public.am_platform_admin(), false) then
    raise exception 'Platform admins only' using errcode = '42501';
  end if;
end $$;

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

create or replace function distribution.claim_referral(p_tenant uuid, p_code text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare d record; v_name text;
begin
  if auth.uid() is null or not exists (
    select 1 from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid()) then
    raise exception 'Not a member of this company' using errcode = '42501';
  end if;
  -- Only a brand-new company can be claimed (stops later self-attribution)
  if (select created_at from public.tenants where id = p_tenant) < now() - interval '1 day' then return false; end if;
  select id, user_id into d from distribution.distributors
    where ref_code = lower(trim(coalesce(p_code, ''))) and status in ('active','paused');
  if d.id is null then return false; end if;
  -- A partner can't refer their own company
  if d.user_id = auth.uid() then return false; end if;
  if exists (select 1 from distribution.deals where tenant_id = p_tenant) then return false; end if;
  select coalesce(nullif(trim(name), ''), 'New company') into v_name from public.tenants where id = p_tenant;
  insert into distribution.deals (distributor_id, customer_name, country, tenant_id, source, protected_until)
  values (d.id, v_name,
    coalesce((select upper(country) from core.tenant_countries where tenant_id = p_tenant and is_home limit 1), 'XX'),
    p_tenant, 'referral', now() + interval '365 days')
  on conflict do nothing;
  -- Stop the sign-up feed offering this company to another partner
  delete from distribution.leads where tenant_id = p_tenant and status in ('new','routed','returned');
  update distribution.distributors set last_activity_at = now() where id = d.id;
  insert into distribution.autopilot_log (action, subject_id, detail)
    values ('referral_signup', p_tenant, jsonb_build_object('distributor', d.id));
  return true;
end $$;

create or replace function distribution.portal_deal_stage(p_deal uuid, p_stage text) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me();
begin
  if p_stage not in ('registered','demo','proposal','won','lost') then raise exception 'Unknown stage'; end if;
  update distribution.deals set stage = p_stage, stage_changed_at = now(),
    closed_at = case when p_stage in ('won','lost') then now() else null end
  where id = p_deal and distributor_id = v and stage <> 'won';
  if not found then raise exception 'Deal not found or already won'; end if;
  update distribution.leads l set status = case when p_stage = 'won' then 'won' when p_stage = 'lost' then 'lost' else l.status end
    from distribution.deals d where d.id = p_deal and l.id = d.lead_id;
  perform distribution._touch(v);
end $$;

create or replace function distribution.portal_overview() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me();
begin
  perform distribution._touch(v);
  return jsonb_build_object(
    'me', (select jsonb_build_object('company_name', d.company_name, 'status', d.status, 'tier', tr.name,
        'commission_pct', tr.commission_pct, 'recurring_pct', tr.recurring_pct,
        'next_tier', (select jsonb_build_object('name', n.name, 'min_annual_revenue', n.min_annual_revenue,
            'min_active_customers', n.min_active_customers)
          from distribution.tiers n where n.rank = tr.rank + 1),
        'won_12m', (select coalesce(sum(annual_value),0) from distribution.deals
          where distributor_id = v and stage = 'won' and closed_at > now() - interval '12 months'),
        'customers_12m', (select count(*) from distribution.deals
          where distributor_id = v and stage = 'won' and closed_at > now() - interval '12 months'),
        'countries', (select coalesce(array_agg(distinct country), '{}') from distribution.territories where distributor_id = v))
      from distribution.distributors d join distribution.tiers tr on tr.code = d.tier where d.id = v),
    'leads', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'company_name', company_name, 'country', country,
        'trade', trade, 'est_value', est_value, 'status', status, 'routed_at', routed_at) order by routed_at desc), '[]')
      from distribution.leads where distributor_id = v and status in ('routed','accepted')),
    'deals', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'customer_name', customer_name, 'country', country,
        'stage', stage, 'annual_value', annual_value, 'protected_until', protected_until) order by stage_changed_at desc), '[]')
      from distribution.deals where distributor_id = v),
    'commissions', (select jsonb_build_object(
        'accrued', coalesce(sum(amount) filter (where status = 'accrued'), 0),
        'approved', coalesce(sum(amount) filter (where status = 'approved'), 0),
        'paid', coalesce(sum(amount) filter (where status = 'paid'), 0))
      from distribution.commissions where distributor_id = v),
    'payouts', (select coalesce(jsonb_agg(jsonb_build_object('amount', amount, 'currency', currency, 'status', status,
        'created_at', created_at, 'paid_at', paid_at) order by created_at desc), '[]')
      from distribution.payouts where distributor_id = v)
  );
end $$;

create or replace function distribution._win_on_paid() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.plan = 'free' or (tg_op = 'UPDATE' and old.plan is not distinct from new.plan) then return new; end if;
  begin
    with won as (
      update distribution.deals set stage = 'won', stage_changed_at = now(), closed_at = now()
      where tenant_id = new.tenant_id and stage not in ('won','lost')
      returning id, distributor_id, lead_id
    ), l as (
      update distribution.leads set status = 'won' where id in (select lead_id from won where lead_id is not null)
    ), d as (
      update distribution.distributors set last_activity_at = now() where id in (select distributor_id from won)
    )
    insert into distribution.autopilot_log (action, subject_id, detail)
    select 'deal_won_on_payment', id, jsonb_build_object('tenant', new.tenant_id, 'plan', new.plan) from won;
  exception when others then
    insert into distribution.autopilot_log (action, subject_id, detail)
      values ('auto_win_error', new.tenant_id, jsonb_build_object('error', sqlerrm));
  end;
  return new;
end $$;

create trigger distribution_win_on_paid after insert or update of plan on sysadmin.tenant_plans
  for each row execute function distribution._win_on_paid();
drop function distribution._credit_charge(text), distribution._money(uuid);
alter table distribution.commissions drop constraint commissions_amount_check, add constraint commissions_amount_check check (amount >= 0), drop column adjusts;
drop index if exists distribution.commissions_invoice_uq, distribution.commissions_distributor_idx, distribution.deals_one_per_company;
alter table distribution.commissions drop column invoice, drop column currency, drop column paid_amount, drop column rate_pct,
  drop column payable_at, drop column cancelled_reason, drop column refund_cancelled, add constraint commissions_deal_id_kind_period_key unique (deal_id, kind, period);
alter table distribution.deals drop column currency;
alter table distribution.distributors drop column tier_locked;
notify pgrst, 'reload schema';
