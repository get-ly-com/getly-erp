-- Only members of a company (or server-side calls with no signed-in user) can read its base currency.
create or replace function accounting.base_currency(p_tenant uuid)
returns text language sql stable security definer set search_path = ''
as $$
  select coalesce((select s.base_currency from accounting.settings s where s.tenant_id = p_tenant
    and (auth.uid() is null or exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid()))), 'USD');
$$;
notify pgrst, 'reload schema';
