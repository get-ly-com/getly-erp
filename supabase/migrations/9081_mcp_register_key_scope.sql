-- 9081: let the app's server keys open public.mcp_register_client (9070), the step where Claude, ChatGPT or another
-- AI tool introduces itself before the person signs in. Without it every new connection failed with "Couldn't register".
-- Server keys only open functions whose names start with one of their scopes (sysadmin.server_key_check, 3212).
-- The app sends the first key it has (anyServiceKey in frontend/lib/serverKeys.ts), so all of those need it.
-- Undo: supabase/rollback/9081_mcp_register_key_scope_down.sql
update sysadmin.server_keys
   set scopes = scopes || 'public.mcp_register_client'::text
 where name in ('payments', 'messaging', 'automations', 'einvoice', 'logistics', 'discovery', 'docs', 'guard', 'backups')
   and 'public.mcp_register_client' <> all (scopes);
