-- 942 (applied 2026-11-21): fixes and wider coverage for the explanation engine (940/941)
--   * Target lines for all 27 industry sectors and 81 of the 92 ratio/time KPIs (counts and money are judged on movement)
--   * Country packs store numbers in mixed shapes ("GEL 100,000 in any 12 months", {"amount":..,"currency":..}):
--     explain.to_num / explain.to_date read them all, so every one of the 214 packs runs; 213 give checks (KP's pack is empty)
--   * explain.fmt returns null for null so "above <null> a year" never prints
--   * Withholding lines skip entries without a rate; packs with no rules say so on Countries/Setup

update explain.thresholds set pattern = 'dso|days to (get paid|collect)|debtor days|collection days', priority = 15 where pattern like 'dso%';
update explain.thresholds set pattern = 'repair|turnaround|lead time|order to|days to (deliver|ship|fix|repair|complete|dispatch)' where pattern like 'repair|turnaround%';

create or replace function explain.fmt(v numeric, unit text default 'number', cur text default null)
returns text language sql immutable set search_path = '' as $$
  select case
    when v is null then null
    when unit = 'percent' then trim(to_char(round(v, 1), 'FM999G999G990D0')) || '%'
    when unit = 'money' then coalesce(cur || ' ', '') || case when abs(v) >= 1000000 then trim(to_char(round(v / 1000000, 2), 'FM999G990D00')) || 'm'
                                                         else trim(to_char(round(v), 'FM999G999G999G990')) end
    when unit = 'days' then trim(to_char(round(v, 1), 'FM999G990D0')) || ' day' || case when round(v, 1) = 1 then '' else 's' end
    when unit = 'hours' then trim(to_char(round(v, 1), 'FM999G990D0')) || ' hour' || case when round(v, 1) = 1 then '' else 's' end
    when unit = 'minutes' then trim(to_char(round(v), 'FM999G990')) || ' min'
    when unit = 'count' then trim(to_char(round(v), 'FM999G999G990'))
    else trim(to_char(round(v, 2), 'FM999G999G990D99'))
  end
$$;

create or replace function explain.to_num(j jsonb) returns numeric language plpgsql immutable set search_path = '' as $$
declare s text;
begin
  if j is null or jsonb_typeof(j) = 'null' then return null; end if;
  if jsonb_typeof(j) = 'number' then return (j #>> '{}')::numeric; end if;
  if jsonb_typeof(j) = 'object' then return explain.to_num(coalesce(j->'amount', j->'value', j->'rate')); end if;
  if jsonb_typeof(j) = 'string' then
    s := substring(j #>> '{}' from '[0-9][0-9,]*(?:\.[0-9]+)?');
    if s is null then return null; end if;
    return replace(s, ',', '')::numeric;
  end if;
  return null;
exception when others then return null;
end $$;
create or replace function explain.to_date(s text) returns date language plpgsql immutable set search_path = '' as $$
begin
  if s is null or s !~ '^\d{4}-\d{2}-\d{2}' then return null; end if;
  return left(s, 10)::date;
exception when others then return null;
end $$;
revoke all on function explain.to_num(jsonb) from public, anon, authenticated;
revoke all on function explain.to_date(text) from public, anon, authenticated;

-- Patch explain.country in place (same edits as applied)
do $$
declare d text;
begin
  d := pg_get_functiondef('explain.country(uuid,text,jsonb)'::regprocedure);
  d := replace(d, $r$|| coalesce(' above ' || explain.num((r->>'threshold_annual')::numeric, 'money', c->>'local_currency') || ' a year', '')$r$,
                  $r$|| case when coalesce(explain.to_num(r->'threshold_annual'), 0) > 0 then ' above ' || explain.num(explain.to_num(r->'threshold_annual'), 'money', c->>'local_currency') || ' a year' else '' end$r$);
  d := replace(d, $r$if p_module = any(wht_mods) and jsonb_array_length(coalesce(cp->'withholding', '[]')) > 0 then$r$,
                  $r$if p_module = any(wht_mods) and exists (select 1 from jsonb_array_elements(coalesce(cp->'withholding', '[]')) x where explain.to_num(x->'rate') is not null) then$r$);
  d := replace(d, $r$string_agg(replace(x->>'service', '_', ' ') || ' ' || (x->>'rate') || '%', ', ') from (select x from jsonb_array_elements(cp->'withholding') x limit 4) q)$r$,
                  $r$string_agg(coalesce(replace(coalesce(x->>'service', x->>'name', x->>'type'), '_', ' '), 'some payments') || ' ' || explain.num(explain.to_num(x->'rate'), 'number') || '%', ', ') from (select x from jsonb_array_elements(cp->'withholding') x where explain.to_num(x->'rate') is not null limit 4) q)$r$);
  d := replace(d, $r$(t->>'registration_threshold')::numeric$r$, $r$explain.to_num(t->'registration_threshold')$r$);
  d := replace(d, $r$(t->>'registration_threshold') is not null$r$, $r$explain.to_num(t->'registration_threshold') is not null$r$);
  d := replace(d, $r$(cp->'corporate_tax'->>'rate')::numeric$r$, $r$explain.to_num(cp->'corporate_tax'->'rate')$r$);
  d := replace(d, $r$(cp->'corporate_tax'->>'rate') is not null$r$, $r$explain.to_num(cp->'corporate_tax'->'rate') is not null$r$);
  d := replace(d, $r$(cp->'einvoicing'->>'from')::date$r$, $r$explain.to_date(cp->'einvoicing'->>'from')$r$);
  d := replace(d, $r$(cp->'einvoicing'->>'from') is not null$r$, $r$explain.to_date(cp->'einvoicing'->>'from') is not null$r$);
  d := replace(d, $r$(x->>'date')::date$r$, $r$explain.to_date(x->>'date')$r$);
  d := replace(d, $r$(h->>'date')::date$r$, $r$explain.to_date(h->>'date')$r$);
  d := replace(d, $r$where (x->>'employer_pct') is not null$r$, $r$where explain.to_num(x->'employer_pct') is not null$r$);
  d := replace(d, $r$(r->>'employer_pct') || '%$r$, $r$explain.num(explain.to_num(r->'employer_pct'), 'number') || '%$r$);
  d := replace(d, $r$  if jsonb_array_length(out) > 0 and coalesce(c->>'country_status', '') <> 'verified' then$r$,
    $r$  if jsonb_array_length(out) = 0 and p_module in ('countries', 'setup') then
    out := out || jsonb_build_object('topic', 'country rules', 'severity', 'watch',
      'text', 'The country pack for ' || nm || ' has no tax, payroll or holiday rules yet, so nothing is checked. Ask Get-ly support to complete it.');
  end if;
  if jsonb_array_length(out) > 0 and coalesce(c->>'country_status', '') <> 'verified' then$r$);
  execute d;
end $$;

-- Sector lines (industry layer) and the remaining ratio/time KPIs
insert into explain.thresholds (pattern, unit, sector, good, act, priority, basis) values
 ('gross.?margin','percent','Health',55,35,20,'clinic and practice norms'),
 ('gross.?margin','percent','Healthcare',55,35,20,'clinic and practice norms'),
 ('gross.?margin','percent','Personal services',55,35,20,'salon, gym and personal-service norms'),
 ('gross.?margin','percent','Services',50,30,20,'service-business norms'),
 ('gross.?margin','percent','Education',45,25,20,'private education norms'),
 ('gross.?margin','percent','Agriculture',25,10,20,'farming norms'),
 ('gross.?margin','percent','Fishing and aquaculture',25,10,20,'fishing and aquaculture norms'),
 ('gross.?margin','percent','Transport',20,8,20,'transport operator norms'),
 ('gross.?margin','percent','Transport and logistics',20,8,20,'transport and logistics norms'),
 ('gross.?margin','percent','Transport and aviation',15,5,20,'aviation norms'),
 ('gross.?margin','percent','Automotive',25,12,20,'motor trade norms'),
 ('gross.?margin','percent','Energy',25,10,20,'energy norms'),
 ('gross.?margin','percent','Utilities',25,10,20,'utility norms'),
 ('gross.?margin','percent','Mining',30,12,20,'mining norms'),
 ('gross.?margin','percent','Telecommunications',50,30,20,'telecom and ISP norms'),
 ('gross.?margin','percent','Media and entertainment',45,25,20,'media norms'),
 ('gross.?margin','percent','Property',50,30,20,'property management norms'),
 ('gross.?margin','percent','Non-profit and finance',40,20,20,'finance and non-profit norms'),
 ('gross.?margin','percent','Government and public sector',20,5,20,'public-sector cost recovery'),
 ('attendance','percent','Education',95,90,20,'school attendance norms (90% = persistent absence line)'),
 ('occupan|booked|fill','percent','Property',95,85,20,'rental occupancy norms'),
 ('occupan|booked|fill','percent','Food and hospitality',70,45,20,'restaurant table-turn norms'),
 ('occupan|booked|fill','percent','Personal services',80,60,20,'salon and studio chair norms'),
 ('occupan|booked|fill','percent','Education',90,75,20,'class-place fill norms'),
 ('on.?time','percent','Transport',95,88,20,'transport punctuality norms'),
 ('on.?time','percent','Transport and logistics',95,88,20,'logistics on-time norms'),
 ('on.?time','percent','Distribution and logistics',95,88,20,'logistics on-time norms'),
 ('no.?show','percent','Health',5,10,20,'clinic no-show norms'),
 ('no.?show','percent','Healthcare',5,10,20,'clinic no-show norms'),
 ('collection rate|collected','percent','Education',95,85,20,'school fee collection norms'),
 ('collection rate|collected','percent','Non-profit and finance',97,90,20,'loan repayment norms'),
 ('arrears|past due|overdue','percent','Non-profit and finance',3,8,20,'portfolio-at-risk norms'),
 ('dso|days to (get paid|collect)|debtor days|collection days','days','Construction and property',45,75,25,'construction payment norms'),
 ('dso|days to (get paid|collect)|debtor days|collection days','days','Government and public sector',45,90,25,'public-sector payment norms'),
 ('dso|days to (get paid|collect)|debtor days|collection days','days','Retail and commerce',7,20,25,'retail is mostly paid at the till'),
 ('dso|days to (get paid|collect)|debtor days|collection days','days','Food and hospitality',7,20,25,'hospitality is mostly paid on the day'),
 ('dso|days to (get paid|collect)|debtor days|collection days','days','Distribution and logistics',45,75,25,'wholesale credit-terms norms'),
 ('dso|days to (get paid|collect)|debtor days|collection days','days','Retail and trade',45,75,25,'wholesale credit-terms norms'),
 ('days in stock|stock age','days',null,60,120,12,'stock-turn norms'),
 ('days in stock','days','Automotive',45,90,22,'dealer stock-turn norms'),
 ('length of stay','days',null,4,7,12,'hospital and care stay norms'),
 ('days since lost-time|days since lti','days',null,365,90,12,'workplace-safety norms'),
 ('lab turnaround','hours',null,24,72,12,'lab turnaround norms'),
 ('order turnaround|order_ready','hours',null,24,72,12,'order turnaround norms'),
 ('downtime','hours',null,8,24,12,'maintenance norms (per 30 days)'),
 ('crew.*hours','hours',null,90,100,12,'aviation duty limit is 100 hours in 28 days'),
 ('average wait|avg_wait','minutes',null,10,30,12,'queue-wait norms'),
 ('time variance','percent',null,5,15,12,'labour-standard norms'),
 ('capacity used','percent',null,85,60,12,'capacity-planning norms'),
 ('materials share','percent',null,50,65,12,'manufacturing cost-mix norms'),
 ('ip pool','percent',null,70,90,12,'network address planning'),
 ('commission','percent',null,15,25,12,'channel commission norms'),
 ('venue use','percent',null,70,45,12,'venue utilisation norms'),
 ('same.?store','percent',null,3,0,12,'franchise like-for-like norms'),
 ('wastage','percent',null,2,5,12,'jewellery workshop wastage norms'),
 ('landed cost','percent',null,15,25,12,'import landed-cost norms'),
 ('pick accuracy','percent',null,99.5,98,12,'warehouse accuracy norms'),
 ('staff cost','percent',null,30,45,12,'staff-cost share norms'),
 ('staff cost','percent','Professional services',50,65,22,'professional-services staff-cost norms'),
 ('staff cost','percent','Food and hospitality',30,38,22,'restaurant labour-cost norms'),
 ('spend vs budget','percent',null,100,110,12,'stay within budget'),
 ('inventory sold','percent',null,80,60,12,'ad sell-through norms'),
 ('par30|portfolio at risk','percent',null,3,8,22,'microfinance portfolio-at-risk norms'),
 ('default rate','percent',null,2,5,12,'lending default norms'),
 ('picked up','percent',null,80,60,12,'group-block pickup norms'),
 ('loss ratio','percent',null,60,80,12,'insurance loss-ratio norms'),
 ('parts margin','percent',null,35,20,12,'parts and service margin norms'),
 ('renewal','percent',null,85,70,12,'renewal-rate norms'),
 ('checklist','percent',null,90,60,12,'complete before the event'),
 ('exam','percent',null,70,50,12,'exam pass-mark norms'),
 ('units let','percent',null,95,85,12,'rental occupancy norms'),
 ('completion','percent',null,80,60,12,'course completion norms'),
 ('survival','percent',null,90,80,12,'aquaculture survival norms');

select explain.snapshot_all();
