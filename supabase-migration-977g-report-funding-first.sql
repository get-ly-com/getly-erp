-- 977g: board report fixes found testing on the demo company
--  - borrowing to reach 6 months of cash is a funding need, not cash "freed": shown on its own, kept out of the upside
--  - when cash lasts under 3 months that move is marked urgent and leads the plan and the governing thought
--  - names in the governing thought keep their case ("USD", supplier names)
do $$
declare d text := pg_get_functiondef('analytics.toolkit_report(uuid)'::regprocedure); i0 int; i1 int;
begin
  d := replace(d, $q$owner_of jsonb := '{}'::jsonb;$q$, $q$owner_of jsonb := '{}'::jsonb; funding numeric := 0;$q$);
  d := replace(d, $q$'profit', 0, 'cash', round((6 - runway) * burn, 0), 'effort', 2, 'weeks', 8,$q$,
                  $q$'profit', 0, 'cash', 0, 'funding', round((6 - runway) * burn, 0), 'urgent', runway < 3, 'effort', 2, 'weeks', 2,$q$);
  d := replace(d, $q$row_number() over (order by coalesce((i->>'profit')::numeric, 0)$q$,
                  $q$row_number() over (order by coalesce((i->>'urgent')::boolean, false) desc, coalesce((i->>'profit')::numeric, 0)$q$);
  d := replace(d, $q$  top1 := inits->0; top2 := inits->1;$q$,
                  $q$  funding := (select coalesce(sum((i->>'funding')::numeric), 0) from jsonb_array_elements(inits) i);
  top1 := (select i from jsonb_array_elements(inits) i where i->>'funding' is null order by (i->>'rank')::int limit 1);
  top2 := (select i from jsonb_array_elements(inits) i where i->>'funding' is null order by (i->>'rank')::int offset 1 limit 1);$q$);
  i0 := position('  gov := case' in d);
  i1 := position($q$|| '.' end;$q$ in substr(d, i0));
  if i0 = 0 or i1 = 0 then raise exception 'governing thought block not found'; end if;
  d := substr(d, 1, i0 - 1) || $q$  gov := case when top1 is null and funding = 0 then 'The books do not yet show a clear lever; fill in the boards marked "needs your input" and record a full year of sales.'
    else case when runway < 3 and funding > 0 then 'Cash lasts ' || round(runway, 1) || ' months, so first secure ' || intelligence.fmt(funding) || ' ' || base || '. Then ' else '' end
      || case when top1 is null then 'build the base before anything else.'
         else case when runway < 3 and funding > 0 then 'free ' else 'Free ' end || intelligence.fmt(total_cash) || ' ' || base || ' of cash and add about '
           || intelligence.fmt(total_profit) || ' ' || base || ' of profit a year through ' || (jsonb_array_length(inits) - case when funding > 0 then 1 else 0 end)
           || ' moves, led by "' || (top1->>'title') || '"' || coalesce(' and "' || (top2->>'title') || '"', '') || '.' end end;$q$
    || substr(d, i0 + i1 - 1 + length($q$|| '.' end;$q$));
  d := replace(d, $q$'profit_upside', total_profit, 'cash_upside', total_cash),$q$, $q$'profit_upside', total_profit, 'cash_upside', total_cash, 'funding_need', funding),$q$);
  if position('funding_need' in d) = 0 or position($q$'urgent', runway < 3$q$ in d) = 0 then raise exception 'report patch did not apply'; end if;
  execute d;
end $$;
revoke all on function analytics.toolkit_report(uuid) from public, anon;
grant execute on function analytics.toolkit_report(uuid) to authenticated;
