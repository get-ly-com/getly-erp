-- 6935 Feed new ErpJoy sign-ups into the distribution network as leads.
-- When a company sets its home country, a lead is created (name, country, trade) and the
-- autopilot routes it to that country's distributor. Off by default (feed_signups):
-- it shares the company name with an outside partner, so turn it on only once the terms
-- cover it. The trigger never blocks a sign-up.

alter table distribution.autopilot_settings add column if not exists feed_signups boolean not null default false;
alter table distribution.leads add column if not exists tenant_id uuid;
create unique index if not exists leads_tenant_uq on distribution.leads (tenant_id) where tenant_id is not null;

create or replace function distribution._feed_signup() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not new.is_home or length(coalesce(new.country, '')) <> 2 then return new; end if;
  if not coalesce((select feed_signups from distribution.autopilot_settings), false) then return new; end if;
  begin
    insert into distribution.leads (company_name, country, trade, source, tenant_id)
    select coalesce(nullif(trim(t.name), ''), 'New company'), upper(new.country),
      (select ti.code from core.tenant_industry ti where ti.tenant_id = new.tenant_id limit 1),
      'signup', new.tenant_id
    from public.tenants t where t.id = new.tenant_id
    on conflict (tenant_id) where tenant_id is not null do nothing;
  exception when others then
    insert into distribution.autopilot_log (action, subject_id, detail)
      values ('signup_feed_error', new.tenant_id, jsonb_build_object('error', sqlerrm));
  end;
  return new;
end $$;

drop trigger if exists distribution_feed_signup on core.tenant_countries;
create trigger distribution_feed_signup after insert or update of is_home on core.tenant_countries
  for each row execute function distribution._feed_signup();

-- Carry the company onto the deal when a distributor accepts the lead.
create or replace function distribution._deal_tenant() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.tenant_id is null and new.lead_id is not null then
    select tenant_id into new.tenant_id from distribution.leads where id = new.lead_id;
  end if;
  return new;
end $$;
drop trigger if exists distribution_deal_tenant on distribution.deals;
create trigger distribution_deal_tenant before insert on distribution.deals
  for each row execute function distribution._deal_tenant();

-- Settings save now also handles feed_signups.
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
    feed_signups = coalesce((p->>'feed_signups')::boolean, feed_signups),
    updated_at = now();
end $$;
