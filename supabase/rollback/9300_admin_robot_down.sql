-- Undo 9300. The robot's company and account go too; undo 9310 and 9320 first, they use platform.tell_admins.
delete from sysadmin.minute_batch where jobname = 'platform-robot';
select cron.unschedule('platform-robot-tidy');
do $$ declare v_tenant uuid; v_user uuid; begin
  select tenant_id, user_id into v_tenant, v_user from platform.robot_settings;
  delete from platform.robot_settings;
  delete from public.tenants where id = v_tenant and name = 'ErpJoy robot';
  delete from auth.users where id = v_user and raw_app_meta_data ? 'robot';
  delete from vault.secrets where name = 'platform_robot_password';
end $$;
drop function public.platform_robot_run(), public.platform_robot_save(boolean, int, boolean), public.platform_robot_setup(text, text), public.platform_robot();
drop function platform.robot_make(uuid, text, text), platform.robot_password(), platform.robot_tidy(), platform.robot_tick(), platform.robot_start(), platform.robot_finish(bigint),
  platform.robot_send(bigint, text), platform.robot_judge(text, int, text, jsonb, text), platform.robot_step_name(text), platform.tell_admins(text, text, text, text, boolean);
drop table platform.robot_alerts, platform.robot_steps, platform.robot_runs, platform.robot_settings;
