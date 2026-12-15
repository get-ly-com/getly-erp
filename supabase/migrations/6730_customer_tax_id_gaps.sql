-- 6730 Customer tax ID gaps.
--
-- The tax-return checks (1587/1591/1672, "Business customers have a tax number") only count customers billed WITH tax
-- that have no number saved. They do not look at the number itself and they miss customers billed without tax. This
-- lists business customers invoiced in the last 12 months whose tax number is
--   missing      nothing saved (also looks at the VAT number on the e-invoicing buyer record, einvoice.buyers)
--   placeholder  saved, but obviously not a number (N/A, TBD, 0000, XXX, one repeated character, under 3 characters)
--   bad_format   saved, but does not fit the format used in the customer's country
-- with the invoice value and tax affected. Rules only, no AI, read only: no new tables.
--
-- Who is a "business customer": the customer has any tax number saved (somebody treated it as a business), or is linked to a
-- CRM company, or the name carries a company word (Ltd, LLC, Trading, Group, FZE, GmbH ...). Everyone else is counted as a
-- consumer and left out (their invoice value is shown as "consumers skipped" so nothing hides).
--
-- Which country's format: (1) the country on the customer's e-invoicing buyer record; else (2) a country prefix on the number
-- itself (GB123456789, DE..., ATU..., CHE...); else (3) the company's home country (core.tenant_countries). Basis 3 is an
-- assumption (the customer may be abroad), so the card says so. Countries with no rule in analytics.tig_rules() are never
-- called "bad format" (only missing or placeholder); they are counted as "not checked".
--
-- Number is normalised first: upper case, spaces - . / , _ removed. Formats are shape checks only (length, digits, letters,
-- fixed digits like Saudi 3...3); they do not check the tax office's check digit and cannot tell if the number is registered.
-- Value = invoices sent / part paid / paid in the last 365 days, in the base currency (base_amount, else amount x rate).
-- Owners, admins and accountants (analytics.ceo_role). Daily job at 12:09 UTC tells owners once a month.

-- Clean a number for comparison
create or replace function analytics.tig_norm(p_raw text)
returns text language sql immutable set search_path to '' as $$
  select upper(regexp_replace(coalesce(p_raw, ''), '[[:space:]\-./,_]', '', 'g'))
$$;

-- The format table: one row per country we know the shape of (applied to the normalised number)
create or replace function analytics.tig_rules()
returns table (country text, label text, pattern text, example text)
language sql immutable set search_path to '' as $$
  select * from (values
    ('AE', 'Tax Registration Number (TRN): 15 digits', '^\d{15}$', '100123456700003'),
    ('SA', 'VAT number: 15 digits, starting and ending with 3', '^3\d{13}3$', '300000000000003'),
    ('GB', 'VAT number: 9 or 12 digits, GB prefix optional', '^(GB)?(\d{9}|\d{12}|GD\d{3}|HA\d{3})$', 'GB123456789'),
    ('DE', 'VAT ID: DE and 9 digits', '^(DE)?\d{9}$', 'DE123456789'),
    ('FR', 'VAT number: FR, 2 characters and 9 digits', '^(FR)?[0-9A-Z]{2}\d{9}$', 'FR12345678901'),
    ('IT', 'Partita IVA: IT and 11 digits', '^(IT)?\d{11}$', 'IT12345678901'),
    ('ES', 'NIF/VAT: ES, letter or digit, 7 digits, letter or digit', '^(ES)?[0-9A-Z]\d{7}[0-9A-Z]$', 'ESB12345678'),
    ('NL', 'VAT number: NL, 9 digits, B, 2 digits', '^(NL)?\d{9}B\d{2}$', 'NL123456789B01'),
    ('BE', 'VAT number: BE and 10 digits starting 0 or 1', '^(BE)?[01]\d{9}$', 'BE0123456789'),
    ('IE', 'VAT number: IE, 7 digits and 1 or 2 letters', '^(IE)?(\d{7}[A-W][A-IW]?|\d[A-Z+*]\d{5}[A-W])$', 'IE1234567T'),
    ('PT', 'NIF/VAT: PT and 9 digits', '^(PT)?\d{9}$', 'PT123456789'),
    ('PL', 'NIP/VAT: PL and 10 digits', '^(PL)?\d{10}$', 'PL1234567890'),
    ('SE', 'VAT number: SE and 12 digits', '^(SE)?\d{12}$', 'SE123456789001'),
    ('AT', 'VAT number: ATU and 8 digits', '^(AT)?U\d{8}$', 'ATU12345678'),
    ('DK', 'CVR/VAT: DK and 8 digits', '^(DK)?\d{8}$', 'DK12345678'),
    ('FI', 'VAT number: FI and 8 digits', '^(FI)?\d{8}$', 'FI12345678'),
    ('LU', 'VAT number: LU and 8 digits', '^(LU)?\d{8}$', 'LU12345678'),
    ('GR', 'VAT number (AFM): EL or GR and 9 digits', '^(EL|GR)?\d{9}$', 'EL123456789'),
    ('CZ', 'VAT number: CZ and 8 to 10 digits', '^(CZ)?\d{8,10}$', 'CZ12345678'),
    ('HU', 'VAT number: HU and 8 digits', '^(HU)?\d{8}$', 'HU12345678'),
    ('RO', 'VAT number: RO and 2 to 10 digits', '^(RO)?\d{2,10}$', 'RO12345678'),
    ('BG', 'VAT number: BG and 9 or 10 digits', '^(BG)?\d{9,10}$', 'BG123456789'),
    ('SK', 'VAT number: SK and 10 digits', '^(SK)?\d{10}$', 'SK1234567890'),
    ('HR', 'VAT number: HR and 11 digits', '^(HR)?\d{11}$', 'HR12345678901'),
    ('SI', 'VAT number: SI and 8 digits', '^(SI)?\d{8}$', 'SI12345678'),
    ('LT', 'VAT number: LT and 9 or 12 digits', '^(LT)?(\d{9}|\d{12})$', 'LT123456789'),
    ('LV', 'VAT number: LV and 11 digits', '^(LV)?\d{11}$', 'LV12345678901'),
    ('EE', 'VAT number: EE and 9 digits', '^(EE)?\d{9}$', 'EE123456789'),
    ('CY', 'VAT number: CY, 8 digits and a letter', '^(CY)?\d{8}[A-Z]$', 'CY12345678X'),
    ('MT', 'VAT number: MT and 8 digits', '^(MT)?\d{8}$', 'MT12345678'),
    ('NO', 'Organisation number: 9 digits, MVA optional', '^(NO)?\d{9}(MVA)?$', '123456789MVA'),
    ('CH', 'UID: CHE, 9 digits, MWST/TVA/IVA optional', '^(CHE)?\d{9}(MWST|TVA|IVA)?$', 'CHE123456789MWST'),
    ('IN', 'GSTIN: 15 characters (2 digits, PAN, 1, Z, 1)', '^\d{2}[A-Z]{5}\d{4}[A-Z][1-9A-Z]Z[0-9A-Z]$', '27AAPFU0939F1ZV'),
    ('PK', 'NTN (7 or 8 digits) or CNIC/STRN (13 digits)', '^(\d{7,8}|\d{13})$', '1234567-8'),
    ('US', 'EIN: 9 digits', '^\d{9}$', '12-3456789'),
    ('CA', 'Business Number: 9 digits, RT0001 optional', '^\d{9}(RT\d{4})?$', '123456789RT0001'),
    ('AU', 'ABN: 11 digits', '^\d{11}$', '12 345 678 901'),
    ('NZ', 'IRD number: 8 or 9 digits', '^\d{8,9}$', '123-456-789'),
    ('SG', 'GST number or UEN', '^(\d{8,9}[A-Z]|[TSR]\d{2}[A-Z]{2}\d{4}[A-Z])$', '200012345A'),
    ('EG', 'Tax registration number: 9 digits', '^\d{9}$', '123-456-789'),
    ('KE', 'KRA PIN: letter, 9 digits, letter', '^[AP]\d{9}[A-Z]$', 'P051234567A'),
    ('ZA', 'VAT number: 10 digits starting 4', '^4\d{9}$', '4123456789'),
    ('TR', 'Vergi kimlik no: 10 digits', '^\d{10}$', '1234567890'),
    ('OM', 'VAT number: OM and 10 digits', '^OM\d{10}$', 'OM1100000000'),
    ('BR', 'CNPJ: 14 digits', '^\d{14}$', '12.345.678/0001-95'),
    ('MX', 'RFC: 3 or 4 letters, 6 digits, 3 characters', '^[A-Z&]{3,4}\d{6}[A-Z0-9]{3}$', 'ABC010101AB1'),
    ('AR', 'CUIT: 11 digits', '^\d{11}$', '20-12345678-9'),
    ('CL', 'RUT: 7 or 8 digits and a check digit', '^\d{7,8}[0-9K]$', '12.345.678-5')
  ) v(country, label, pattern, example)
$$;

-- Country named by a prefix on the number itself (GB..., DE..., ATU..., CHE...), else null
create or replace function analytics.tig_prefix_country(p_norm text)
returns text language sql immutable set search_path to '' as $$
  select case m when 'EL' then 'GR' when 'CHE' then 'CH' else m end
    from (select substring(p_norm from '^(GB|DE|FR|IT|ES|NL|BE|IE|PT|PL|SE|AT|DK|FI|LU|EL|GR|CZ|HU|RO|BG|SK|HR|SI|LT|LV|EE|CY|MT|NO|CHE)(?=\d|U\d|[0-9A-Z]\d)') m) z
$$;

-- Something saved that is not a number at all
create or replace function analytics.tig_is_placeholder(p_norm text)
returns boolean language sql immutable set search_path to '' as $$
  select length(p_norm) < 3
      or p_norm ~ '^(NA|NONE|NIL|NULL|TBD|TBC|TBA|PENDING|UNKNOWN|UNREGISTERED|NOTAPPLICABLE|NOTAVAILABLE|APPLIEDFOR|WAITING|XX+|TEST)$'
      or p_norm ~ '^(.)\1+$'
$$;

-- Does the name sound like a business?
create or replace function analytics.tig_business_name(p_name text)
returns boolean language sql immutable set search_path to '' as $$
  select coalesce(p_name, '') ~* '\m(ltd|limited|llc|llp|plc|inc|incorporated|corp|corporation|co|company|gmbh|sarl|bv|nv|pty|pvt|fze|fzco|fzc|est|trading|traders|group|holding|holdings|enterprises|industries|international|solutions|services|systems|technologies|tech|logistics|contracting|supplies|pharma|motors|steel|media|retail|agro|foods|engineering|consulting|partners|hotel|restaurant|clinic|school|university|bank|foundation|association)\M'
$$;

-- One row per business customer invoiced in the last 12 months with a tax number problem. No role check (callers: the RPC and the daily job).
create or replace function analytics.tig_compute(p_tenant uuid, p_today date default current_date)
returns table (customer_id uuid, name text, tax_number text, issue text, country text, basis text, rule_label text, rule_example text,
               invoices int, value numeric, tax numeric, last_on date)
language sql stable security definer set search_path to '' as $$
  with home as (
    select tc.country from core.tenant_countries tc where tc.tenant_id = p_tenant order by tc.is_home desc, tc.added_at limit 1),
  inv as (
    select i.customer_id, count(*)::int n,
           sum(case when i.base_amount > 0 then i.base_amount else i.amount * i.exchange_rate end) val,
           sum(i.tax_amount * i.exchange_rate) tx, max(i.invoice_date) last_on
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0
       and i.invoice_date >= p_today - 365 and i.invoice_date <= p_today
     group by i.customer_id),
  base as (
    select c.id, c.name, nullif(btrim(coalesce(nullif(btrim(c.tax_number), ''), b.vat_number)), '') raw, b.country bcountry,
           (exists (select 1 from crm.companies k where k.tenant_id = p_tenant and k.customer_id = c.id)
            or analytics.tig_business_name(c.name)) biz,
           inv.n, inv.val, inv.tx, inv.last_on
      from inv join accounting.customers c on c.id = inv.customer_id and c.tenant_id = p_tenant
      left join einvoice.buyers b on b.customer_id = c.id and b.tenant_id = p_tenant),
  scoped as (
    select base.*, analytics.tig_norm(raw) norm from base where raw is not null or biz),
  placed as (
    select s.*,
           coalesce(s.bcountry, analytics.tig_prefix_country(s.norm), (select h.country from home h)) cty,
           case when s.bcountry is not null then 'buyer_record'
                when analytics.tig_prefix_country(s.norm) is not null then 'number_prefix'
                when exists (select 1 from home) then 'company_home' end basis
      from scoped s),
  judged as (
    select p.*, r.label, r.example,
           case when p.raw is null then 'missing'
                when analytics.tig_is_placeholder(p.norm) then 'placeholder'
                when r.pattern is not null and p.norm !~ r.pattern then 'bad_format' end issue
      from placed p left join analytics.tig_rules() r on r.country = p.cty)
  select j.id, j.name, j.raw, j.issue, j.cty, j.basis, j.label, j.example, j.n, round(j.val, 2), round(j.tx, 2), j.last_on
    from judged j where j.issue is not null
$$;

-- What the card calls: summary plus the customers, biggest invoice value first
create or replace function analytics.customer_tax_id_gaps(p_tenant uuid, p_limit int default 200)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb; v_today date := current_date; v_limit int := least(greatest(coalesce(p_limit, 200), 1), 1000);
begin
  perform analytics.ceo_role(p_tenant);
  with g as (select * from analytics.tig_compute(p_tenant, v_today)),
  ranked as (select g.*, row_number() over (order by value desc, name, customer_id) rn from g),
  biz_all as (  -- how many business customers were looked at, and what was left out
    select count(*) filter (where scoped) checked, count(*) filter (where not scoped) consumers,
           coalesce(sum(val) filter (where not scoped), 0) consumer_value,
           count(*) filter (where scoped and no_rule) not_checked
      from (select (c.tax_number is not null and btrim(c.tax_number) <> '' or b.vat_number is not null
                    or exists (select 1 from crm.companies k where k.tenant_id = p_tenant and k.customer_id = c.id)
                    or analytics.tig_business_name(c.name)) scoped,
                   not exists (select 1 from analytics.tig_rules() r
                                where r.country = coalesce(b.country, analytics.tig_prefix_country(analytics.tig_norm(coalesce(nullif(btrim(c.tax_number), ''), b.vat_number))),
                                                           (select tc.country from core.tenant_countries tc where tc.tenant_id = p_tenant order by tc.is_home desc, tc.added_at limit 1))) no_rule,
                   sum(case when i.base_amount > 0 then i.base_amount else i.amount * i.exchange_rate end) val
              from accounting.invoices i join accounting.customers c on c.id = i.customer_id and c.tenant_id = p_tenant
              left join einvoice.buyers b on b.customer_id = c.id and b.tenant_id = p_tenant
             where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and i.amount > 0
               and i.invoice_date >= v_today - 365 and i.invoice_date <= v_today
             group by c.id, c.tax_number, b.vat_number, b.country, c.name) q)
  select jsonb_build_object(
    'base', accounting.base_currency(p_tenant), 'as_of', v_today, 'from', v_today - 365,
    'totals', jsonb_build_object(
        'business_customers', (select checked from biz_all), 'not_checked', (select not_checked from biz_all),
        'consumers_skipped', (select consumers from biz_all), 'consumers_value', round((select consumer_value from biz_all), 2),
        'flagged', (select count(*) from g), 'invoices', coalesce((select sum(invoices) from g), 0),
        'value', coalesce((select round(sum(value), 2) from g), 0), 'tax', coalesce((select round(sum(tax), 2) from g), 0),
        'missing', (select count(*) from g where issue = 'missing'),
        'placeholder', (select count(*) from g where issue = 'placeholder'),
        'bad_format', (select count(*) from g where issue = 'bad_format'),
        'assumed_country', (select count(*) from g where basis = 'company_home' and issue = 'bad_format')),
    'customers', coalesce((select jsonb_agg(jsonb_build_object(
        'id', customer_id, 'name', name, 'tax_number', tax_number, 'issue', issue, 'country', country, 'basis', basis,
        'rule', rule_label, 'example', rule_example, 'invoices', invoices, 'value', value, 'tax', tax, 'last_on', last_on) order by rn)
        from ranked where rn <= v_limit), '[]'::jsonb))
  into v_out;
  return v_out;
end $$;

-- Daily: tell the owners once a month how many business customers have a tax number gap and what is invoiced to them
create or replace function analytics.tig_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; n int := 0; k int; v_cnt int; v_val numeric; v_cur text; v_key text := to_char(current_date, 'YYYY-MM'); failed int := 0;
begin
  for t in select distinct i.tenant_id from accounting.invoices i
            where i.status in ('sent', 'partial', 'paid') and i.invoice_date >= current_date - 365 loop
    begin
      select count(*), coalesce(sum(g.value), 0) into v_cnt, v_val from analytics.tig_compute(t.tenant_id, current_date) g;
      if v_cnt > 0 then
        v_cur := coalesce(accounting.base_currency(t.tenant_id), '');
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               v_cnt || case when v_cnt = 1 then ' business customer has' else ' business customers have' end || ' a tax number gap',
               left(v_cnt || case when v_cnt = 1 then ' business customer invoiced' else ' business customers invoiced' end || ' in the last 12 months has no tax number, a placeholder, or a number that does not fit the country''s format. '
                    || 'Invoiced to them: ' || trim(v_cur || ' ' || to_char(round(v_val), 'FM999,999,999,999,990')) || '. Fix them before the next tax return or e-invoice.', 2000),
               '/dashboard/accounting/customers#tax-id-gaps', 'taxidgaps:' || v_key, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
    exception when others then
      failed := failed + 1;
      raise warning 'tig_notify_all: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'tig_notify_all: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.tig_norm(text), analytics.tig_rules(), analytics.tig_prefix_country(text),
  analytics.tig_is_placeholder(text), analytics.tig_business_name(text), analytics.tig_compute(uuid, date),
  analytics.tig_notify_all() from public, anon, authenticated;
revoke all on function analytics.customer_tax_id_gaps(uuid, int) from public, anon;
grant execute on function analytics.customer_tax_id_gaps(uuid, int) to authenticated;

select cron.schedule('tax-id-gaps-daily', '9 12 * * *', 'select analytics.tig_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'tax-id-gaps-daily');
