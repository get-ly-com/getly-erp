-- 6965 Partner-sharing opt-out. A company can say "don't pass our details to a local
-- ErpJoy partner" (tickbox at sign-up, or later). The sign-up feed skips opted-out
-- companies, and opting out later removes any lead not yet turned into a deal.

create table if not exists distribution.partner_optouts (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  opted_out_by uuid,
  opted_out_at timestamptz not null default now()
);
alter table distribution.partner_optouts enable row level security;

-- Called by a member of the company. p_share = false opts out, true opts back in.
create or replace function distribution.set_partner_sharing(p_tenant uuid, p_share boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not exists (
    select 1 from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid()) then
    raise exception 'Not a member of this company' using errcode = '42501';
  end if;
  if p_share then
    delete from distribution.partner_optouts where tenant_id = p_tenant;
  else
    insert into distribution.partner_optouts (tenant_id, opted_out_by) values (p_tenant, auth.uid())
      on conflict (tenant_id) do nothing;
    -- Withdraw any lead still waiting or offered; accepted leads already became deals
    delete from distribution.leads where tenant_id = p_tenant and status in ('new','routed','returned');
    insert into distribution.autopilot_log (action, subject_id) values ('partner_optout', p_tenant);
  end if;
end $$;

revoke all on function distribution.set_partner_sharing(uuid, boolean) from public, anon;
grant execute on function distribution.set_partner_sharing(uuid, boolean) to authenticated;

-- Feed now skips opted-out companies.
create or replace function distribution._feed_signup() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not new.is_home or length(coalesce(new.country, '')) <> 2 then return new; end if;
  if not coalesce((select feed_signups from distribution.autopilot_settings), false) then return new; end if;
  if exists (select 1 from distribution.partner_optouts where tenant_id = new.tenant_id) then return new; end if;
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
