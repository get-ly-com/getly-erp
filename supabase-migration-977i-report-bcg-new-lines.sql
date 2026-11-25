-- 977i: in the Strategic Review, BCG counts leave out lines too new to judge (they sit on the middle line by design,
-- which made every new line count as a star). If every line is new, the finding says so.
do $$
declare d text := pg_get_functiondef('analytics.toolkit_report(uuid)'::regprocedure);
begin
  d := replace(d, $q$when 'bcg' then (select count(*) filter (where (e->>'score')::numeric >= 0.5 and (e->>'score2')::numeric >= 10) || ' stars, '$q$,
                  $q$when 'bcg' then (select case when count(*) filter (where not coalesce((e->'extra'->>'new')::boolean, false)) = 0
                          then 'All ' || count(*) || ' lines are too new to judge: no sales in the 6 months before to compare' else
                        count(*) filter (where (e->>'score')::numeric >= 0.5 and (e->>'score2')::numeric >= 10 and not coalesce((e->'extra'->>'new')::boolean, false)) || ' stars, '$q$);
  d := replace(d, $q$|| count(*) filter (where (e->>'score')::numeric >= 0.5 and (e->>'score2')::numeric < 10) || ' cash cows, '$q$,
                  $q$|| count(*) filter (where (e->>'score')::numeric >= 0.5 and (e->>'score2')::numeric < 10 and not coalesce((e->'extra'->>'new')::boolean, false)) || ' cash cows, '$q$);
  d := replace(d, $q$|| count(*) filter (where (e->>'score')::numeric < 0.5 and (e->>'score2')::numeric >= 10) || ' question marks, '$q$,
                  $q$|| count(*) filter (where (e->>'score')::numeric < 0.5 and (e->>'score2')::numeric >= 10 and not coalesce((e->'extra'->>'new')::boolean, false)) || ' question marks, '$q$);
  d := replace(d, $q$|| count(*) filter (where (e->>'score')::numeric < 0.5 and (e->>'score2')::numeric < 10) || ' dogs'
                        || case when count(*) filter (where (e->'extra'->>'new')::boolean) > 0 then ' (' || count(*) filter (where (e->'extra'->>'new')::boolean) || ' too new to judge)' else '' end$q$,
                  $q$|| count(*) filter (where (e->>'score')::numeric < 0.5 and (e->>'score2')::numeric < 10 and not coalesce((e->'extra'->>'new')::boolean, false)) || ' dogs'
                        || case when count(*) filter (where (e->'extra'->>'new')::boolean) > 0 then ', plus ' || count(*) filter (where (e->'extra'->>'new')::boolean) || ' too new to judge' else '' end end$q$);
  if position('too new to judge: no sales' in d) = 0 or position(', plus ' in d) = 0 then raise exception 'bcg patch did not apply'; end if;
  execute d;
end $$;
revoke all on function analytics.toolkit_report(uuid) from public, anon;
grant execute on function analytics.toolkit_report(uuid) to authenticated;
