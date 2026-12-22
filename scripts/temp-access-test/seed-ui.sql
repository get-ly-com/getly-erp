-- Local copy only: one company, its owner and a few projects, for clicking through the screens. Delete the company and its owner afterwards.
do $$ declare o uuid := gen_random_uuid(); t uuid; begin
  if to_regclass('supabase_migrations.schema_migrations') is not null then raise exception 'This is not the local test database'; end if;
  insert into auth.users (instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at,confirmation_token,recovery_token,email_change_token_new,email_change,email_change_token_current,reauthentication_token)
  values ('00000000-0000-0000-0000-000000000000',o,'authenticated','authenticated','ta-ui@example.invalid',extensions.crypt('Local-only-9x',extensions.gen_salt('bf',4)),now(),'{"provider":"email","providers":["email"]}','{}',now(),now(),'','','','','','');
  insert into public.tenants(name) values ('Harbour Fit-out Ltd') returning id into t;
  insert into public.tenant_members(tenant_id,user_id,role) values (t,o,'owner');
  insert into projects.projects(tenant_id,number,name,status) values (t,'P-1','Office refit','active'),(t,'P-2','Shop front','planned');
  insert into crm.contacts(tenant_id,name) values (t,'Dana Reed');
  update access.policy set mfa_enforced = false where tenant_id = t;
end $$;
