select t9290.ok(not exists (select 1 from t9290.before b where b.h is distinct from md5(pg_get_functiondef(b.fn::regprocedure)) or b.acl is distinct from (select proacl::text from pg_proc where oid = b.fn::regprocedure)), 'undo puts every function back exactly');
select case when ok then 'ok ' else 'FAIL ' end || what from t9290.r order by n;
select count(*) filter (where ok) || ' passed, ' || count(*) filter (where not ok) || ' failed' from t9290.r;
rollback;
