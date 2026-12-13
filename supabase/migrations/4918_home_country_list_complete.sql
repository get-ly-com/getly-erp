-- 4918: Every country with a country pack can be a company's home country.
-- core.country_packs (the list core.tenant_countries points at) had 105 countries, while accounting.country_packs
-- has packs for 214. A company in one of the other 109 could not set a home country, so features that read it
-- (public holiday import, tax calendar, country checks) never ran for them.
-- This adds the 109 missing rows, built from each country's own pack: name, currency, languages, fiscal year,
-- week start, date format, main sales tax and its rates, return frequency (from the leading word of the pack's text). Region comes from the pack's time zone,
-- with a few named exceptions. Weekend is Saturday-Sunday unless listed below. Phone prefix and return due days
-- are not in the packs and are left empty. Starter (unverified) packs are marked in tax_note.
-- Additive only: existing rows are not touched (on conflict do nothing).
-- Undo: supabase/rollback/4918_home_country_list_complete_down.sql

with src as (
  select a.country as code, a.name, a.status, a.pack->'locale' as loc, a.pack->'taxes' as taxes,
    split_part(a.pack->'locale'->>'timezone', '/', 1) as tz
  from accounting.country_packs a
  where not exists (select 1 from core.country_packs c where c.code = a.country)
), tax as (   -- the main sales tax: VAT, GST or sales tax first
  select s.code, t.value as t
  from src s
  cross join lateral (
    select x.value from jsonb_array_elements(coalesce(s.taxes, '[]'::jsonb)) with ordinality x(value, n)
    order by (x.value->>'kind' in ('vat', 'gst', 'sales_tax')) desc, x.n limit 1) t
), std as (
  select tax.code,
    (select (r->>'rate')::numeric from jsonb_array_elements(tax.t->'rates') r
      where r->>'category' = 'standard' and coalesce((r->>'from')::date, '1900-01-01') <= current_date
      order by coalesce((r->>'from')::date, '1900-01-01') desc limit 1) as standard,
    coalesce((select array_agg(distinct (r->>'rate')::numeric order by (r->>'rate')::numeric)
      from jsonb_array_elements(tax.t->'rates') r where r->>'category' <> 'standard' and r->>'rate' is not null), '{}') as reduced
  from tax
)
insert into core.country_packs (code, name, region, currency, languages, tax_name, tax_standard, tax_reduced, tax_note,
  fiscal_year_start, week_starts, weekend, date_format, phone_prefix, checked_on, tax_return_every, tax_return_due_days)
select s.code, s.name,
  case
    when s.code in ('IR', 'PS', 'SY', 'YE') then 'Middle East'
    when s.code in ('AM', 'BY', 'MD', 'RU', 'FO', 'GG', 'GI', 'IM', 'JE') then 'Europe'
    when s.code in ('MV') then 'Asia'
    when s.code in ('CV') then 'Africa'
    when s.code in ('BM') then 'Americas'
    when s.code in ('GL') then 'Americas'
    when s.tz = 'Africa' or s.tz = 'Indian' then 'Africa'
    when s.tz = 'America' then 'Americas'
    when s.tz = 'Europe' then 'Europe'
    when s.tz in ('Pacific', 'Australia') then 'Oceania'
    else 'Asia' end,
  upper(s.loc->>'currency'),
  coalesce((select array_agg(l) from jsonb_array_elements_text(s.loc->'languages') l), '{}'),
  tax.t->>'code',
  std.standard,
  coalesce(std.reduced, '{}'),
  nullif(concat_ws(' ',
    case when s.status <> 'verified' then 'Starter pack: rates not yet verified.' end,
    case when tax.t is null then 'No VAT or sales tax in the pack.' end), ''),
  coalesce(nullif(s.loc->>'fiscal_year_start', ''), '01-01'),
  case lower(s.loc->>'week_start') when 'sunday' then 7 when 'saturday' then 6 else 1 end,
  case
    when s.code in ('YE', 'SY', 'LY', 'SD', 'PS') then '{5,6}'::smallint[]
    when s.code in ('IR', 'AF', 'DJ') then '{5}'::smallint[]
    when s.code = 'BN' then '{5,7}'::smallint[]
    else '{6,7}'::smallint[] end,
  coalesce(substring(s.loc->>'date_format' from '^[DMY]+[./-][DMY]+[./-][DMY]+'), 'DD/MM/YYYY'),  -- first format only
  null,
  current_date,
  case   -- packs write this as free text ("monthly, by 15th of following month"); the leading word decides
    when lower(tax.t->>'filing_frequency') ~ '^bi-?monthly' then 'two_months'
    when lower(tax.t->>'filing_frequency') ~ '^monthly' then 'month'
    when lower(tax.t->>'filing_frequency') ~ '^quarterly' then 'quarter'
    when lower(tax.t->>'filing_frequency') ~ '^(annual|yearly)' then 'year' end,
  null
from src s
left join tax on tax.code = s.code
left join std on std.code = s.code
where s.loc->>'currency' is not null
on conflict (code) do nothing;
