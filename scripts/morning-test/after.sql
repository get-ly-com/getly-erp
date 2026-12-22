select t9280.ok(not exists (
  (select fn, h, acl from t9280.before except select p.oid::regprocedure::text, md5(pg_get_functiondef(p.oid)), p.proacl::text from pg_proc p where p.pronamespace = 'planning'::regnamespace and p.proname like 'morning%')
  union all
  (select p.oid::regprocedure::text, md5(pg_get_functiondef(p.oid)), p.proacl::text from pg_proc p where p.pronamespace = 'planning'::regnamespace and p.proname like 'morning%' except select fn, h, acl from t9280.before)), 'undo puts every function back exactly');
select case when ok then 'ok ' else 'FAIL ' end || what from t9280.r order by n;
select count(*) filter (where ok) || ' passed, ' || count(*) filter (where not ok) || ' failed' from t9280.r;
rollback;
