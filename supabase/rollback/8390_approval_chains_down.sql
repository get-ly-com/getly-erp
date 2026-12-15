do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule('approval-chains-escalate') where exists (select 1 from cron.job where jobname = 'approval-chains-escalate');
  end if;
end $$;
drop function if exists core.ac8390_overview(uuid);
drop function if exists core.ac8390_sweep_all();
drop function if exists core.ac8390_sweep(uuid);
drop function if exists core.ac8390_cancel(uuid, uuid);
drop function if exists core.ac8390_decide(uuid, uuid, boolean, text);
drop function if exists core.ac8390_start(uuid, uuid, text, text, numeric);
drop function if exists core.ac8390_chain_delete(uuid, uuid);
drop function if exists core.ac8390_chain_save(uuid, uuid, jsonb);
drop function if exists core.ac8390_notify(uuid, text, text, text, text);
drop function if exists core.ac8390_sla(jsonb, int);
drop function if exists core.ac8390_role(uuid);
drop table if exists core.ac8390_log;
drop table if exists core.ac8390_requests;
drop table if exists core.ac8390_chains;
