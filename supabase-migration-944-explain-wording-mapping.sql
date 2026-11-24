-- 944 (applied 2026-11-21, after checking the Why? panel in the live app)
--   * Module matching gets exclusion words, so HR no longer shows booking or stock numbers, Accounting no
--     longer shows equipment maintenance, etc. (explain.modules.not_words)
--   * "1 bill past its due date since ..." (was "1 bills past their due date, the oldest since ...")
--   * Filing frequency reads "monthly or quarterly", not "monthly_or_quarterly"
--   * Corporate tax line adds the country pack's own note (e.g. Saudi Zakat for Saudi/GCC-owned shares)
--   * Staff-cost actions instead of the generic fallback

alter table explain.modules add column if not exists not_words text;
update explain.modules set not_words = v from (values
 ('hr','book|stock|event|customers per|revenue per|guest|patient|order'),
 ('crm','stock|staff|employee|supplier|payroll'),
 ('accounting','booking|bookable|maintenance|equipment|staff time|hours logged|utili[sz]ation'),
 ('finance','stock|booking'),
 ('inventory','staff|customer|booking|patient'),
 ('projects','stock|booking|patient|guest'),
 ('field','stock turnover|booking value|patient|guest'),
 ('scheduler','stock|payroll|invoice'),
 ('shop','staff|payroll|supplier'),
 ('revenue','staff|payroll|stock age'),
 ('spend','sales|revenue|customer'),
 ('school','staff cost|stock'),
 ('compensation','sales per|customer|stock'),
 ('marketing','stock|staff|payroll')
) as x(k, v) where key = k;

create or replace function explain.map_measures() returns int language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  delete from explain.measure_modules where true;
  insert into explain.measure_modules (measure, module)
  select k.key, m.key from core.kpi_measures k join explain.modules m on m.words is not null
   where (k.key||' '||coalesce(k.label,'')||' '||coalesce(k.description,'')) ~* m.words
     and (m.not_words is null or (k.key||' '||coalesce(k.label,'')) !~* m.not_words)
  on conflict do nothing;
  insert into explain.measure_modules (measure, module)
  select k.key, 'analytics' from core.kpi_measures k
   where not exists (select 1 from explain.measure_modules mm where mm.measure = k.key)
  on conflict do nothing;
  select count(*) into n from explain.measure_modules;
  return n;
end $$;
revoke all on function explain.map_measures() from public, anon, authenticated;
select explain.map_measures();

do $$
declare d text;
begin
  d := pg_get_functiondef('explain.overdue_items(uuid,text)'::regprocedure);
  d := replace(d, $r$'text', n || ' ' || lower(s.label) || ' past their '$r$,
                  $r$'text', n || ' ' || case when n = 1 then regexp_replace(lower(s.label), '(ies)$|s$', case when lower(s.label) ~ 'ies$' then 'y' else '' end) else lower(s.label) end || case when n = 1 then ' past its ' else ' past their ' end$r$);
  d := replace(d, $r$|| ', the oldest since ' ||$r$, $r$|| case when n = 1 then ' since ' else ', the oldest since ' end ||$r$);
  execute d;
  d := pg_get_functiondef('explain.country(uuid,text,jsonb)'::regprocedure);
  d := replace(d, $r$' are ' || (t->>'filing_frequency') || '.'$r$, $r$' are ' || replace(t->>'filing_frequency', '_', ' ') || '.'$r$);
  d := replace(d, $r$'. You show no profit this financial year so far, so nothing to set aside yet.' else '.' end);$r$,
                  $r$'. You show no profit this financial year so far, so nothing to set aside yet.' else '.' end
        || coalesce(' Rules: ' || rtrim(cp->'corporate_tax'->>'note', '. ') || '.', ''));$r$);
  execute d;
end $$;

insert into explain.actions (pattern, status, text) values
 ('staff cost|wage|payroll','act','Put weekly hours worked next to weekly sales; cut overtime and quiet-day shifts first, then check whether prices still cover labour.'),
 ('staff cost|wage|payroll','act','Check for staff on payroll who no longer work regular shifts, and for pay rises not matched by price rises.'),
 ('staff cost|wage|payroll','watch','Review the rota against sales by day of the week before adding any new hire.');

-- Industry-specific measures (a KPI for only 1-3 packs, e.g. hotel occupancy) show only for companies in
-- one of those packs; generic and widely shared measures still show for everyone. Seen live: a meat
-- processor was told to fill hotel rooms because of sample records.
do $$
declare d text;
begin
  d := pg_get_functiondef('explain.build(uuid,text)'::regprocedure);
  d := replace(d, $r$or (m.scope = 'module' and exists (select 1 from explain.measure_modules mm where mm.measure = km.key and mm.module = m.key))$r$,
                  $r$or (m.scope = 'module' and exists (select 1 from explain.measure_modules mm where mm.measure = km.key and mm.module = m.key)
            and (pk.measure is not null or c->>'pack' is null
                 or (select count(*) from intelligence.pack_kpis p2 where p2.measure = km.key) not between 1 and 3))$r$);
  execute d;
end $$;
