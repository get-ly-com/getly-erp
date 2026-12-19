-- 6975 Partner referral links. Each distributor gets a short code; a sign-up that arrives
-- through https://app.erpjoy.com/p/<code> is credited to that distributor as a protected
-- deal for the new company. 6945 then marks it won when the company moves to paid.
-- No partner-sharing question: the customer came through the partner.

alter table distribution.distributors add column if not exists ref_code text;
update distribution.distributors set ref_code = lower(substr(md5(id::text || clock_timestamp()::text), 1, 8))
  where ref_code is null;
create unique index if not exists distributors_ref_code_uq on distribution.distributors (ref_code);

create or replace function distribution._ref_code() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.ref_code is null then
    new.ref_code := lower(substr(md5(new.id::text || clock_timestamp()::text), 1, 8));
  end if;
  return new;
end $$;
drop trigger if exists distribution_ref_code on distribution.distributors;
create trigger distribution_ref_code before insert on distribution.distributors
  for each row execute function distribution._ref_code();

alter table distribution.deals add column if not exists source text not null default 'registered';
create unique index if not exists deals_referral_tenant_uq on distribution.deals (tenant_id) where source = 'referral';

-- Called by the new company's owner right after the company is created.
-- Silent no-op for an unknown, inactive or already-used code, so sign-up never fails here.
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
revoke all on function distribution.claim_referral(uuid, text) from public, anon;
grant execute on function distribution.claim_referral(uuid, text) to authenticated;

-- The sign-up feed must not make a lead for a company a partner already referred.
create or replace function distribution._feed_signup() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not new.is_home or length(coalesce(new.country, '')) <> 2 then return new; end if;
  -- Fill in the country on a referral deal made before the country was known
  update distribution.deals set country = upper(new.country)
    where tenant_id = new.tenant_id and source = 'referral' and country = 'XX';
  if not coalesce((select feed_signups from distribution.autopilot_settings), false) then return new; end if;
  if exists (select 1 from distribution.partner_optouts where tenant_id = new.tenant_id) then return new; end if;
  if exists (select 1 from distribution.deals where tenant_id = new.tenant_id) then return new; end if;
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

-- Portal shows the partner's link and how many sign-ups it brought.
create or replace function distribution.portal_referral() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me();
begin
  return jsonb_build_object(
    'code', (select ref_code from distribution.distributors where id = v),
    'signups', (select count(*) from distribution.deals where distributor_id = v and source = 'referral'),
    'paying', (select count(*) from distribution.deals where distributor_id = v and source = 'referral' and stage = 'won'));
end $$;
grant execute on function distribution.portal_referral() to authenticated;
