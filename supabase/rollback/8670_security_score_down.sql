-- Rollback for 8670 security score. Nothing else depends on it.
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron')
     and exists (select 1 from cron.job where jobname = 'security-score-daily') then
    perform cron.unschedule('security-score-daily');
  end if;
end $$;

drop function if exists public.security_score(uuid);
drop function if exists security.score_snapshot_all();
drop function if exists security.score_snapshot(uuid);
drop function if exists security.score_compute(uuid);
drop function if exists security.score_setup_checks(uuid);
drop function if exists security.score_activity_checks(uuid);
drop function if exists security.score_people_checks(uuid);
drop function if exists security.score_item(text, int, text, text, text, text, text, text);
drop table if exists security.score_history;

notify pgrst, 'reload schema';
