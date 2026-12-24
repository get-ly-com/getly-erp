-- The fault as it is on live today: "Suspend" marks the company but the shared permission check lets it carry on.
begin;
insert into sysadmin.admins values ('00000000-0000-0000-0000-000000000009');
insert into public.tenants (id, name) values ('00000000-0000-0000-0000-000000000101', 'Co');
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000000009","aal":"aal2"}', true) \g /dev/null
select public.platform_set_company_active('00000000-0000-0000-0000-000000000101', false, 'late') \g /dev/null
do $$ begin
  if (select is_active from public.tenants where name = 'Co') or access.lifecycle_block('00000000-0000-0000-0000-000000000101', 'crm.edit') is not null then raise exception 'the fault is not there'; end if;
end $$;
rollback;
\echo ok  before: a suspended company can still change things
