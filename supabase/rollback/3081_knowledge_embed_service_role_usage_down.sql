revoke usage on schema core from service_role;
delete from supabase_migrations.schema_migrations where version = '3081';
