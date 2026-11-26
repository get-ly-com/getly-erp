-- 946 (applied 2026-11-21): from running all 214 country packs through every module (12,198 runs, 0 errors)
--   End-of-service line: no doubled full stop when the pack's text ends with one, and where the country's rule is
--   unconfirmed or has no fixed accrual (e.g. Hong Kong, Bangladesh) it says to check with an accountant instead of
--   "Accrue it monthly".
do $$
declare d text;
begin
  d := pg_get_functiondef('explain.country(uuid,text,jsonb)'::regprocedure);
  d := replace(d, $r$': ' || (cp->'payroll'->>'end_of_service') || '. Accrue it monthly.'$r$,
    $r$': ' || rtrim(cp->'payroll'->>'end_of_service', '. ') || '.' || case when (cp->'payroll'->>'end_of_service') ~* '(no fixed|no statutory|not (required|mandatory|confirmed)|none)' then ' Check with your accountant before setting up an accrual.' else ' Accrue it monthly.' end$r$);
  execute d;
end $$;
