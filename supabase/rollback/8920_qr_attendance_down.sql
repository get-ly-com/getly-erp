-- Undoes 8920. Time recorded by QR stays in hr.attendance, marked as clocked by the person. The scan log is deleted.
begin;
set local lock_timeout = '5s';
do $$ declare f text; def text; begin
  foreach f in array array['hr.clock(uuid,text)', 'hr.save_attendance(uuid,uuid,jsonb)', 'hr.delete_attendance(uuid,uuid)'] loop
    def := pg_get_functiondef(f::regprocedure);
    execute regexp_replace(def, '  PERFORM hr\.qr_only_check\([^;]*;\n', '');
  end loop;
end $$;
select cron.unschedule(jobname) from cron.job where jobname = 'qr-attendance-purge';
drop function if exists public.qr_display(text, text);
do $$ declare f regprocedure; begin
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'hr'::regnamespace and p.proname ~ '^qr_' and p.proname <> 'qr_rules' loop execute 'drop function ' || f; end loop;
end $$;
drop function if exists hr.qr_rules(uuid);
drop table if exists hr.qr_scans, hr.qr_tokens, hr.qr_devices, hr.attendance_rules;
update hr.attendance set source = 'self' where source = 'qr';
alter table hr.attendance drop constraint attendance_source_check;
alter table hr.attendance add constraint attendance_source_check check (source in ('self', 'kiosk', 'manual'));
notify pgrst, 'reload schema';
commit;
