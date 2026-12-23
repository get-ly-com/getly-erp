-- Undo 9310
select cron.unschedule('platform-app-error-tidy');
drop function public.platform_app_error_set(uuid, text, text), public.platform_app_errors(text, int), public.app_error_report(uuid, jsonb), public.srv_app_error_report(text, jsonb);
update sysadmin.server_keys set scopes = array_remove(scopes, 'public.srv_app_error_') where 'public.srv_app_error_' = any (scopes);
drop function platform.app_error_tidy(), platform.app_error_take(uuid, uuid, boolean, jsonb), platform.error_may(uuid, boolean, boolean), platform.error_room(text, int), platform.error_clean(text, int);
drop table platform.app_error_hits, platform.app_errors, platform.app_releases;
delete from public.srv_rate_buckets where bucket like 'app_error:%';
