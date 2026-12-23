-- Undo 9410: guests are then stopped by function name only, as in 8810
begin;
set local lock_timeout = '3s';
do $$
declare r record;
begin
  for r in select tgrelid::regclass as t, tgname from pg_trigger where tgfoid = to_regprocedure('temp_access.keep_record()') loop
    execute format('drop trigger %I on %s', r.tgname, r.t);
  end loop;
end $$;
drop function if exists temp_access.keep_record();
do $$
declare v_def text := replace(pg_get_functiondef('temp_access.guard(text, jsonb)'::regprocedure), chr(13), '');
begin
  v_def := replace(v_def, replace($q$    if f.changes and (v_name ~ '(^|_)(approve|decide)(_|$)' or v_name in ('fn_condolence_moderate', 'run_recurring_bills')) then
      raise exception 'Temporary access can''t approve anything' using errcode = 'PT403';
    end if;
$q$, chr(13), ''), '');
  if strpos(v_def, '(approve|decide)') > 0 then raise exception 'The approve rule is still in temp_access.guard: take it out by hand'; end if;
  execute v_def;
end $$;
commit;
