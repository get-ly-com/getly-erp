-- Undo 8710_log_stream.sql. Removes log streams (and their Vault tokens), triggers, functions and the
-- security.* catalog rows. security.* events already written to core.events are kept; delete them by hand if wanted.
do $$
declare
  src text;
begin
  if to_regclass('sysadmin.minute_batch') is not null then
    delete from sysadmin.minute_batch where jobname = 'security-log-stream';
  end if;
  if to_regclass('cron.job') is not null and exists (select 1 from cron.job where jobname = 'security-log-stream') then
    perform cron.unschedule('security-log-stream');
  end if;
  foreach src in array array['security.login_events', 'security.threat_alerts', 'security.ai_guard_events',
                             'security.export_log', 'access.events', 'accounting.audit_log'] loop
    if to_regclass(src) is not null then
      execute format('drop trigger if exists log_stream_capture on %s', src);
    end if;
  end loop;
  if to_regclass('security.log_streams') is not null then
    delete from vault.secrets where id in (select secret_id from security.log_streams
                                           union all select access_token_id from security.log_streams where access_token_id is not null);
  end if;
  if to_regclass('core.event_catalog') is not null then
    delete from core.event_catalog where event_type in ('security.sign_in', 'security.threat_alert', 'security.ai_guard',
      'security.export', 'security.access_change', 'security.role_change', 'security.audit_entry', 'security.test');
  end if;
end $$;

drop trigger if exists log_stream_roles on public.tenant_members;
drop trigger if exists log_stream_fanout on core.events;
drop policy if exists events_security_owner_admin on core.events;

drop function if exists public.log_stream_overview(uuid);
drop function if exists public.log_stream_save(uuid, uuid, text, text, text, jsonb, text, text[]);
drop function if exists public.log_stream_delete(uuid, uuid);
drop function if exists public.log_stream_set_paused(uuid, uuid, boolean);
drop function if exists public.log_stream_send_test(uuid, uuid);
drop function if exists public.log_stream_connect_webhook(uuid, text, text);
drop function if exists public.log_stream_download(uuid, date, date, text[]);
drop function if exists security.log_stream_tick();
drop function if exists security.log_stream_dispatch(uuid);
drop function if exists security.log_stream_failed(uuid, int, text);
drop function if exists security.log_stream_request(security.log_streams, jsonb, text);
drop function if exists security.log_stream_store_access_token(uuid, text, timestamptz);
drop function if exists security.log_stream_target(text, text, jsonb);
drop function if exists security.log_stream_clean_types(text[]);
drop function if exists security.log_stream_fanout();
drop function if exists security.log_capture_roles();
drop function if exists security.log_capture();
drop function if exists security.log_emit(uuid, jsonb, text, text);
drop function if exists security.log_wanted(uuid, text);
drop function if exists security.log_anyone();
drop function if exists security.log_type_listed(text[], text);
drop function if exists security.log_map(text, jsonb);
drop function if exists security.log_clean_changes(jsonb);
drop function if exists security.log_event(text, uuid, timestamptz, uuid, text, text, text, text, jsonb, text, text);

drop table if exists security.log_stream_batches;
drop table if exists security.log_stream_queue;
drop table if exists security.log_streams;
