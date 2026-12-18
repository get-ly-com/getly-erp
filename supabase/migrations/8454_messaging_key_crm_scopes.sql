-- 8454: let the messaging server key open the new CRM server-only functions from 8450 and 8452.
-- Server keys only open functions whose names start with one of their scopes (sysadmin.server_key_check,
-- migration 3212). The web form routes (/api/forms/[key]) and email logging (/api/crm/email-sync) send the
-- messaging key, which had no scope for public.web_form_* or crm.email_sync_srv_*, so every call was refused
-- with "Not allowed". Tracking (marketing.crm_track_hit) was already covered by the "marketing." scope.
-- Undo: update sysadmin.server_keys set scopes = array_remove(array_remove(scopes, 'public.web_form_'), 'crm.email_sync_srv_') where name = 'messaging';
update sysadmin.server_keys
   set scopes = scopes || array(select s from unnest(array['public.web_form_', 'crm.email_sync_srv_']) s where s <> all (scopes))
 where name = 'messaging';
