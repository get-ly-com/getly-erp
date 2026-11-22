-- 945 (applied 2026-11-21): fixes from checking Why? on all 57 modules as a real company
--   * Target lines can override the measure's direction (budget used: lower is better; it was marking 3% as "act")
--   * "Past their date" reads "due date" / "expiry date" / "end date" instead of column names; RFQ and PO in capitals
--   * Module matching: Tax and Compensation match the measure name only (descriptions say "before tax", "payments");
--     more exclusion words so Shop/E-commerce drop production batches, Projects drops appointment bookings,
--     Documents/Contracts/Governance/Compliance drop stock near expiry, Spend drops customer-acquisition payback

alter table explain.thresholds add column if not exists hib boolean;
update explain.thresholds set hib = false where pattern in ('budget used|budget_used', 'spend vs budget');

do $$
declare d text;
begin
  d := pg_get_functiondef('explain.measure(uuid,text,jsonb,numeric)'::regprocedure);
  d := replace(d, $r$  if th.id is not null then
    if hib then$r$, $r$  if th.id is not null then
    if th.hib is not null then hib := th.hib; end if;
    if hib then$r$);
  execute d;
  d := pg_get_functiondef('explain.overdue_items(uuid,text)'::regprocedure);
  d := replace(d, $r$replace(s.due_col, '_', ' ')$r$,
    $r$case when s.due_col in ('due_date','due_on','due_at','next_due') then 'due date' when s.due_col in ('expires_at','expiry_date','expires_on') then 'expiry date' when s.due_col = 'valid_until' then 'end date' else replace(s.due_col, '_', ' ') end$r$);
  d := replace(d, $r$'text', n || ' ' ||$r$, $r$'text', regexp_replace(regexp_replace(n || ' ' ||$r$);
  d := replace(d, $r$|| to_char(oldest, 'DD Mon YYYY') || '.');$r$, $r$|| to_char(oldest, 'DD Mon YYYY') || '.', '\mrfqs?\M', 'RFQ', 'g'), '\mpos?\M(?= past)', 'PO', 'g'));$r$);
  execute d;
end $$;

alter table explain.modules add column if not exists match_desc boolean not null default true;
update explain.modules set match_desc = false where key in ('compensation', 'tax');
update explain.modules set words = 'vat|zakat|duty|withholding|tax due|tax owed|tax payable' where key = 'tax';
update explain.modules set words = 'wage|salary|salaries|bonus|commission earned|overtime|payroll|staff cost' where key = 'compensation';
update explain.modules set words = 'campaign|lead|channel|conversion|source|enquir' where key = 'marketing';
update explain.modules set not_words = coalesce(not_words || '|', '') || v from (values
 ('compensation','cac|payback|collection|collected|members'),
 ('spend','cac|payback|margin|stock value|near-expiry'),
 ('field','booking'),
 ('pos','booking|bookable'),
 ('revenue','booking|bookable|stock value|cac'),
 ('projects','booked|capacity used'),
 ('shop','production|batch|capacity|booking'),
 ('ecommerce','production|batch|capacity|booking'),
 ('docs','near-expiry|stock'),
 ('contracts','near-expiry|stock'),
 ('governance','near-expiry|stock'),
 ('compliance','near-expiry|stock'),
 ('forecasting','bookable|cac'),
 ('scenarios','bookable')
) x(k, v) where key = k;

create or replace function explain.map_measures() returns int language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  delete from explain.measure_modules where true;
  insert into explain.measure_modules (measure, module)
  select k.key, m.key from core.kpi_measures k join explain.modules m on m.words is not null
   where (k.key||' '||coalesce(k.label,'')||case when m.match_desc then ' '||coalesce(k.description,'') else '' end) ~* m.words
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
