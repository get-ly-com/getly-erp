-- 492: every get-ly.com waitlist signup also becomes a CRM lead in the GETLY AI tenant.
-- Source of signups: public.getly_join_waitlist() -> public.getly_waitlist (website/index.html).
-- Lead creation never blocks a signup: any error is swallowed with a warning.

create or replace function public.getly_waitlist_to_lead()
returns trigger
language plpgsql
security definer
set search_path = public, crm
as $$
declare
  v_tenant constant uuid := '865f0186-bde5-40c4-9ca3-e53aa8f2e9f4';  -- GETLY AI
begin
  if exists (select 1 from crm.leads where tenant_id = v_tenant and lower(email) = lower(new.email)) then
    return new;
  end if;
  insert into crm.leads (tenant_id, name, email, source, campaign, notes, from_form, custom)
  values (
    v_tenant,
    split_part(new.email, '@', 1),
    new.email,
    'Website waitlist',
    nullif(new.source, ''),
    'Joined the get-ly.com early-access waitlist'
      || case when new.referred_by is not null then ' (referred by code ' || new.referred_by || ')' else '' end,
    true,
    jsonb_build_object('waitlist_id', new.id, 'waitlist_code', new.code)
  );
  return new;
exception when others then
  raise warning 'getly_waitlist_to_lead failed for %: %', new.email, sqlerrm;
  return new;
end $$;

revoke all on function public.getly_waitlist_to_lead() from public, anon, authenticated;

drop trigger if exists z_waitlist_to_lead on public.getly_waitlist;
create trigger z_waitlist_to_lead
  after insert on public.getly_waitlist
  for each row execute function public.getly_waitlist_to_lead();
