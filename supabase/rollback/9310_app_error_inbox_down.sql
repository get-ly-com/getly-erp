-- Undo 9310
select cron.unschedule('platform-app-error-tidy');
drop function public.platform_app_error_set(uuid, text, text), public.platform_app_errors(text, int), public.app_error_report(uuid, jsonb);
drop function platform.app_error_tidy(), platform.error_room(text, int), platform.error_clean(text, int);
drop table platform.app_error_hits, platform.app_errors;
delete from public.srv_rate_buckets where bucket like 'app_error:%';
