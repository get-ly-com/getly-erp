-- Undo 9070 to 9072: removes every AI connection, waiting change and the log. Records that tools already made stay.
do $$ begin
  if to_regnamespace('cron') is not null then
    perform cron.unschedule('mcp-purge') where exists (select 1 from cron.job where jobname = 'mcp-purge');
  end if;
end $$;
drop function if exists public.mcp_call(text, text, jsonb), public.mcp_session(text), public.mcp_decide(uuid, uuid, boolean),
  public.mcp_register_client(text, text, text[]), public.mcp_exchange_code(text, text, text, text), public.mcp_refresh(text, text),
  public.mcp_revoke_token(text), public.mcp_consent_info(text, text), public.mcp_consent(uuid, text, text, text, text),
  public.mcp_settings_save(uuid, jsonb), public.mcp_key_create(uuid, text, text, int), public.mcp_disconnect(uuid, uuid), public.mcp_overview(uuid);
drop schema if exists mcp cascade;
