-- 8030 Billing what-if.
--
-- "What happens to my recurring revenue if I raise prices 5%, or lose one more customer a month?" This projects monthly
-- recurring revenue (MRR) for the next 1-24 months twice: once as things are going now, once with the owner's changes.
--
--   start         MRR today: the sum of billing.subscriptions.mrr for trial, active and past-due subscriptions (base
--                 currency, the same figure the Subscriptions overview shows).
--   as now        the last 90 days of billing.events: churn rate = MRR lost to churn / average MRR, per month; new
--                 business = MRR from 'new' events per month. Each month: MRR x (1 - churn) + new.
--   what if       price change % applied to today's MRR (and to new business), the owner's churn % a month (or the
--                 real one), and the owner's number of new subscriptions a month x the average new subscription MRR
--                 (or what was really added).
-- Every answer carries plain "Why?" lines that show the numbers used. Rules only, no AI. Nothing on a subscription is
-- changed: the only writes are saved scenarios (billing.whatif_scenarios), so the owner can compare them later.
-- Read: billing.require_reader. Save / delete: owners, admins, managers and accountants.

create table if not exists billing.whatif_scenarios (
  id               uuid primary key default gen_random_uuid(),
  tenant_id        uuid not null references public.tenants(id) on delete cascade,
  name             text not null check (length(btrim(name)) between 1 and 120),
  price_change_pct numeric not null default 0 check (price_change_pct between -90 and 500),
  churn_pct        numeric check (churn_pct is null or churn_pct between 0 and 100),
  new_subs         numeric check (new_subs is null or new_subs between 0 and 100000),
  new_sub_mrr      numeric check (new_sub_mrr is null or new_sub_mrr >= 0),
  months           int not null default 12 check (months between 1 and 24),
  created_by       uuid references auth.users(id) on delete set null,
  created_at       timestamptz not null default now()
);
create index if not exists ix_whatif_scenarios_tenant on billing.whatif_scenarios (tenant_id, created_at desc);
alter table billing.whatif_scenarios enable row level security;
revoke all on billing.whatif_scenarios from public, anon, authenticated;
drop policy if exists whatif_scenarios_read on billing.whatif_scenarios;
create policy whatif_scenarios_read on billing.whatif_scenarios for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = whatif_scenarios.tenant_id and m.user_id = auth.uid()));
grant select on billing.whatif_scenarios to authenticated;

-- Owners, admins, managers and accountants may change billing set-up built in 8030-8039.
create or replace function billing.g8030_require_manager(p_tenant uuid)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  if not exists (select 1 from public.tenant_members m
                  where m.tenant_id = p_tenant and m.user_id = auth.uid()
                    and m.role in ('owner', 'admin', 'manager', 'accountant')) then
    raise exception 'Only an owner, admin, manager or accountant can change this' using errcode = '42501';
  end if;
end $$;

-- The projection. Null churn / new figures mean "use what really happened in the last 90 days".
create or replace function billing.w8030_project(p_tenant uuid, p_price_pct numeric default 0, p_churn_pct numeric default null,
                                                 p_new_subs numeric default null, p_new_sub_mrr numeric default null,
                                                 p_months int default 12)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_months int := least(greatest(coalesce(p_months, 12), 1), 24);
  v_price numeric := least(greatest(coalesce(p_price_pct, 0), -90), 500);
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_mrr numeric; v_subs int; v_churned numeric; v_new_mrr numeric; v_new_ct int;
  v_churn_now numeric; v_new_now numeric; v_avg_new numeric;
  v_churn_if numeric; v_new_if numeric; v_new_subs_if numeric;
  a numeric; b numeric; i int; v_rows jsonb := '[]'::jsonb; v_sum_a numeric := 0; v_sum_b numeric := 0;
  v_why jsonb;
begin
  perform billing.require_reader(p_tenant);
  if p_churn_pct is not null and (p_churn_pct < 0 or p_churn_pct > 100) then raise exception 'Churn must be between 0 and 100%%'; end if;
  if p_new_subs is not null and p_new_subs < 0 then raise exception 'New subscriptions cannot be below zero'; end if;
  if p_new_sub_mrr is not null and p_new_sub_mrr < 0 then raise exception 'The new subscription amount cannot be below zero'; end if;

  select coalesce(sum(s.mrr), 0), count(*) into v_mrr, v_subs
    from billing.subscriptions s where s.tenant_id = p_tenant and s.status in ('trial', 'active', 'past_due');

  select coalesce(sum(e.mrr_before - e.mrr_after) filter (where e.movement = 'churn'), 0),
         coalesce(sum(e.mrr_after - e.mrr_before) filter (where e.movement = 'new'), 0),
         count(*) filter (where e.movement = 'new')
    into v_churned, v_new_mrr, v_new_ct
    from billing.events e where e.tenant_id = p_tenant and e.at >= now() - interval '90 days';

  -- monthly churn rate against the average of today's MRR and today's MRR plus what churned (a fair 90-day base)
  v_churn_now := case when v_mrr + v_churned / 2 > 0 then least(v_churned / 3 / (v_mrr + v_churned / 2), 1) else 0 end;
  v_new_now := v_new_mrr / 3;
  v_avg_new := case when v_new_ct > 0 then v_new_mrr / v_new_ct else case when v_subs > 0 then v_mrr / v_subs else 0 end end;

  v_churn_if := coalesce(p_churn_pct / 100, v_churn_now);
  v_new_subs_if := coalesce(p_new_subs, v_new_ct / 3.0);
  v_new_if := v_new_subs_if * coalesce(p_new_sub_mrr, v_avg_new) * (1 + v_price / 100);

  a := v_mrr; b := v_mrr * (1 + v_price / 100);
  for i in 1..v_months loop
    a := a * (1 - v_churn_now) + v_new_now;
    b := b * (1 - v_churn_if) + v_new_if;
    v_sum_a := v_sum_a + a; v_sum_b := v_sum_b + b;
    v_rows := v_rows || jsonb_build_object('month', to_char(date_trunc('month', current_date) + make_interval(months => i), 'YYYY-MM'),
                                           'as_now', round(a, 2), 'what_if', round(b, 2), 'difference', round(b - a, 2));
  end loop;

  v_why := jsonb_build_array(
    format('Recurring revenue today is %s %s a month from %s subscriptions.', to_char(v_mrr, 'FM999,999,999,990'), v_cur, v_subs),
    format('In the last 90 days %s %s a month was lost to cancellations, about %s%% a month.',
           to_char(v_churned, 'FM999,999,990'), v_cur, round(v_churn_now * 100, 1)),
    format('In the last 90 days %s new subscriptions added %s %s a month in total, about %s a month each.',
           v_new_ct, to_char(v_new_mrr, 'FM999,999,990'), v_cur, round(v_avg_new)),
    case when v_price <> 0 then format('Your price change of %s%% is applied to every bill from next month, and to new subscriptions.', v_price)
         else 'No price change.' end,
    format('What-if uses %s%% cancellations a month and %s new subscriptions a month%s.',
           round(v_churn_if * 100, 1), round(v_new_subs_if, 1),
           case when p_churn_pct is null and p_new_subs is null then ' (the same as now)' else '' end),
    'Metered usage, one-off fees and tax are left out. This is a projection, not a promise.');

  return jsonb_build_object(
    'currency', v_cur, 'months', v_months, 'start_mrr', round(v_mrr, 2), 'subscriptions', v_subs,
    'churn_now_pct', round(v_churn_now * 100, 2), 'new_now_mrr', round(v_new_now, 2), 'avg_new_sub_mrr', round(v_avg_new, 2),
    'churn_if_pct', round(v_churn_if * 100, 2), 'new_if_mrr', round(v_new_if, 2),
    'end_as_now', round(a, 2), 'end_what_if', round(b, 2),
    'total_as_now', round(v_sum_a, 2), 'total_what_if', round(v_sum_b, 2), 'total_difference', round(v_sum_b - v_sum_a, 2),
    'rows', v_rows, 'why', v_why);
end $$;

create or replace function billing.w8030_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform billing.require_reader(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('id', w.id, 'name', w.name, 'price_change_pct', w.price_change_pct,
            'churn_pct', w.churn_pct, 'new_subs', w.new_subs, 'new_sub_mrr', w.new_sub_mrr, 'months', w.months,
            'created_at', w.created_at) order by w.created_at desc)
     from (select * from billing.whatif_scenarios where tenant_id = p_tenant order by created_at desc limit 100) w), '[]'::jsonb);
end $$;

create or replace function billing.w8030_save(p_tenant uuid, p_name text, p_price_pct numeric, p_churn_pct numeric,
                                              p_new_subs numeric, p_new_sub_mrr numeric, p_months int)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform billing.g8030_require_manager(p_tenant);
  if nullif(btrim(p_name), '') is null then raise exception 'Give the scenario a name'; end if;
  if (select count(*) from billing.whatif_scenarios where tenant_id = p_tenant) >= 100 then
    raise exception 'You can keep up to 100 scenarios. Delete an old one first.';
  end if;
  insert into billing.whatif_scenarios (tenant_id, name, price_change_pct, churn_pct, new_subs, new_sub_mrr, months, created_by)
  values (p_tenant, left(btrim(p_name), 120), coalesce(p_price_pct, 0), p_churn_pct, p_new_subs, p_new_sub_mrr,
          least(greatest(coalesce(p_months, 12), 1), 24), auth.uid())
  returning id into v_id;
  return v_id;
end $$;

create or replace function billing.w8030_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform billing.g8030_require_manager(p_tenant);
  delete from billing.whatif_scenarios where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Scenario not found'; end if;
end $$;

revoke all on function billing.g8030_require_manager(uuid) from public, anon, authenticated;
revoke all on function billing.w8030_project(uuid, numeric, numeric, numeric, numeric, int), billing.w8030_list(uuid),
  billing.w8030_save(uuid, text, numeric, numeric, numeric, numeric, int), billing.w8030_delete(uuid, uuid) from public, anon;
grant execute on function billing.w8030_project(uuid, numeric, numeric, numeric, numeric, int), billing.w8030_list(uuid),
  billing.w8030_save(uuid, text, numeric, numeric, numeric, numeric, int), billing.w8030_delete(uuid, uuid) to authenticated;
