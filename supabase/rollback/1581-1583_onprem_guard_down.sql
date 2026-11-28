-- Undo migrations 1581-1583 (on-premises guard). Run only if the guard has to come out again.
-- Saves nothing: export guard.installs / guard.events first if their rows matter.
-- Same steps as the 2026-11-28 rollback, which was verified on production.
do $$ begin perform cron.unschedule('guard-sweep'); exception when others then null; end $$;

drop function if exists public.guard_event(text, text, int, text, text, jsonb, text);
do $$
declare r record;
begin
  -- guard_checkin changed signature between 1581, 1582 and 1583: drop every version
  for r in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and (p.proname like 'guard\_%' or p.proname like 'platform\_guard\_%')
  loop
    execute format('drop function if exists %s', r.sig);
  end loop;
end $$;

drop schema if exists guard cascade;

delete from supabase_migrations.schema_migrations
 where name in ('1581_onprem_guard', '1582_onprem_guard_cvm', '1583_onprem_guard_approved_images',
                '1581_1583_onprem_guard'); -- re-applied as one batch on 2026-11-28

notify pgrst, 'reload schema';
