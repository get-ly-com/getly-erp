-- Undo 8950. What instructions already changed stays as it is.
begin;
drop trigger feature_signals_reset on platform.feature_flags;
drop function public.platform_flag_stop_save(text, integer, integer), public.platform_flag_health(), public.feature_report(uuid, text, boolean, text);
drop function platform.feature_stop_check(text), platform.feature_signals_reset(), platform.feature_count(text), platform.feature_trusted(uuid);
drop table platform.feature_stops, platform.feature_signals;
alter table platform.feature_flags drop column stop_percent, drop column stop_people;
drop function public.platform_ops(), public.platform_op_drop(uuid), public.platform_op_undo(uuid), public.platform_op_approve(uuid, integer), public.platform_op_preview(text, jsonb, jsonb, text, text);
drop function platform.op_json(uuid), platform.op_companies(jsonb), platform.op_check(text, jsonb), platform.op_write(uuid, text, jsonb, jsonb), platform.op_next(jsonb, text, jsonb), platform.op_state(uuid, text, jsonb), platform.utc(timestamptz);
drop table platform.op_items, platform.ops;
notify pgrst, 'reload schema';
commit;
