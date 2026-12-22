-- Rollback 8930: take the Pushover lines back out of the shared functions, then drop everything it added.
-- Workflows that use the Pushover action are switched off first, because the older engine doesn't know it.
update core.workflows set is_active = false where actions @> '[{"type":"pushover"}]';
delete from sysadmin.minute_batch where jobname = 'pushover-send';
drop trigger if exists pushover_on_event on core.events;
do $$
declare f text; def text; cut text;
begin
  foreach f in array array['core.emit_inserted_rows()', 'core.emit_updated_rows()', 'core.wf_on_event()',
    'core.workflow_save(uuid,uuid,jsonb)', 'core.workflow_test_run(uuid,uuid,uuid,integer)'] loop
    def := pg_get_functiondef(f::regprocedure);
    if f like 'core.emit%' then
      cut := regexp_replace(def, ' (and not|or) core\.pushover_wants\([^)]*\)', '', 'g');
      cut := regexp_replace(cut, 'any\(listening\) limit [^\n]* loop', 'any(listening) loop');
    else
      cut := regexp_replace(def, 'elsif act->>''type'' = ''pushover'' then -- 8930.*?(?=elsif act->>''type'' = ''webhook'')', '', 'i');
    end if;
    if cut ~* 'pushover' then raise exception '8930 rollback: % still mentions Pushover', f; end if;
    execute cut;
  end loop;
end;
$$;
drop function if exists marketing.pushover_claim(text), marketing.pushover_finish(text, jsonb), core.pushover_get(uuid), core.pushover_connect(uuid, text, text, text),
  core.pushover_disconnect(uuid), core.pushover_save(uuid, jsonb, jsonb), core.pushover_test(uuid), core.pushover_tick(), core.pushover_on_event(), core.pushover_wants(uuid, text),
  core.pushover_queue(uuid, text, text, text, text, text, text, int, text), core.pushover_matches(uuid, text, uuid, jsonb, boolean), core.pushover_to(text),
  core.pushover_blocked(uuid), core.pushover_in_hours(core.pushover, timestamptz), core.pushover_catalog();
delete from core.pushover;  -- its trigger removes the keys from Vault
drop table if exists core.pushover_log, core.pushover_alerts, core.pushover;
drop function if exists core.pushover_forget_keys();
notify pgrst, 'reload schema';
