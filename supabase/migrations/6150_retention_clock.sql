-- 6150 Record Retention Clock.
--
-- Per record type (invoices, bills, payroll, HR files, contracts) the company's country has a minimum keep period. This shows
-- that period, how many records the company holds, the oldest one, how many are already past the period (archive candidates)
-- and how many reach it within the next 90 days.
--
-- Reused, not duplicated: the company's country comes from core.tenant_countries (the home country, set when the country pack
-- is installed); the record counts come from the existing ledgers (accounting.invoices, accounting.bills, hr.pay_runs,
-- hr.employees, revenue.contracts). Governance > Retention (grc.retention_schedule, 819) is the company's own PERSONAL DATA
-- policy with free-text record types; it is not touched. The country packs (accounting.country_packs) hold no retention rules,
-- so the legal minimums live in core.retention_rules below.
--
-- Only rules that are written in the country's own tax, commercial or employment law and that I am sure of are loaded
-- (basis column says which law). A country or record type without a row shows "not set": nothing is guessed. Each company can
-- set its own period per record type (core.retention_overrides), for example after asking its accountant; an override
-- replaces the country rule for that company only.
--
-- When the keep period starts: invoices, bills and payroll runs are counted from the END of the calendar year they belong to
-- (the usual wording is "after the end of the tax or financial year", so this never calls a record expired early). HR files
-- count from the employee's last day and contracts from the day they ended or were terminated; people still employed and
-- contracts still in force are shown as "in use" and are never archive candidates. Drafts and voided documents are not legal
-- records and are left out.
--
-- READ ONLY: this never deletes, archives or changes any record. Rules only, no AI.
-- Owners, admins and accountants (analytics.ceo_role) read; the same roles set an override.

create table if not exists core.retention_rules (
  country text not null check (country ~ '^[A-Z]{2}$'),
  record_type text not null check (record_type in ('invoices', 'bills', 'payroll', 'hr_files', 'contracts')),
  years int not null check (years between 1 and 100),
  basis text not null check (length(basis) between 5 and 400),
  primary key (country, record_type)
);
alter table core.retention_rules enable row level security;
revoke all on core.retention_rules from public, anon, authenticated;

create table if not exists core.retention_overrides (
  tenant_id uuid not null,
  record_type text not null check (record_type in ('invoices', 'bills', 'payroll', 'hr_files', 'contracts')),
  years int not null check (years between 1 and 100),
  note text not null default '' check (length(note) <= 300),
  set_by uuid,
  set_at timestamptz not null default now(),
  primary key (tenant_id, record_type)
);
alter table core.retention_overrides enable row level security;
revoke all on core.retention_overrides from public, anon, authenticated;

insert into core.retention_rules (country, record_type, years, basis) values
  ('GB', 'invoices', 6, 'HMRC VAT Notice 700/21: keep VAT records for 6 years'),
  ('GB', 'bills', 6, 'HMRC VAT Notice 700/21: keep VAT records for 6 years'),
  ('GB', 'payroll', 3, 'Income Tax (PAYE) Regulations 2003: 3 years after the end of the tax year'),
  ('IE', 'invoices', 6, 'Taxes Consolidation Act 1997 s886 and VAT Consolidation Act 2010 s84: 6 years'),
  ('IE', 'bills', 6, 'Taxes Consolidation Act 1997 s886 and VAT Consolidation Act 2010 s84: 6 years'),
  ('FR', 'invoices', 10, 'Code de commerce L123-22: accounting documents and vouchers for 10 years'),
  ('FR', 'bills', 10, 'Code de commerce L123-22: accounting documents and vouchers for 10 years'),
  ('FR', 'payroll', 5, 'Code du travail L3243-4: the employer keeps a copy of pay slips for 5 years'),
  ('NL', 'invoices', 7, 'Dutch Civil Code book 2 art. 10 and tax law: 7 years'),
  ('NL', 'bills', 7, 'Dutch Civil Code book 2 art. 10 and tax law: 7 years'),
  ('AU', 'invoices', 5, 'ATO: keep business tax records for 5 years'),
  ('AU', 'bills', 5, 'ATO: keep business tax records for 5 years'),
  ('AU', 'payroll', 7, 'Fair Work Regulations 2009: employee and pay records for 7 years'),
  ('AU', 'hr_files', 7, 'Fair Work Regulations 2009: employee records for 7 years'),
  ('CA', 'invoices', 6, 'Income Tax Act s230: 6 years from the end of the last tax year they relate to'),
  ('CA', 'bills', 6, 'Income Tax Act s230: 6 years from the end of the last tax year they relate to'),
  ('CA', 'payroll', 6, 'CRA payroll records: 6 years from the end of the last tax year'),
  ('SG', 'invoices', 5, 'Income Tax Act and GST Act (IRAS): 5 years'),
  ('SG', 'bills', 5, 'Income Tax Act and GST Act (IRAS): 5 years'),
  ('ZA', 'invoices', 5, 'Tax Administration Act s29: 5 years from the date of the return'),
  ('ZA', 'bills', 5, 'Tax Administration Act s29: 5 years from the date of the return'),
  ('AE', 'invoices', 7, 'Corporate Tax Law (Federal Decree-Law 47 of 2022): 7 years after the tax period; VAT alone needs 5'),
  ('AE', 'bills', 7, 'Corporate Tax Law (Federal Decree-Law 47 of 2022): 7 years after the tax period; VAT alone needs 5'),
  ('SA', 'invoices', 6, 'VAT Implementing Regulations (ZATCA): 6 years'),
  ('SA', 'bills', 6, 'VAT Implementing Regulations (ZATCA): 6 years'),
  ('PK', 'invoices', 6, 'Income Tax Ordinance 2001 s174 and Sales Tax Act 1990 s22: 6 years'),
  ('PK', 'bills', 6, 'Income Tax Ordinance 2001 s174 and Sales Tax Act 1990 s22: 6 years'),
  ('PK', 'payroll', 6, 'Income Tax Ordinance 2001 s174: 6 years'),
  ('US', 'payroll', 4, 'IRS employment tax records: at least 4 years after the tax is due or paid (federal minimum)'),
  ('US', 'hr_files', 1, '29 CFR 1602.14 (EEOC): personnel records for 1 year from the record or the action (federal minimum, states differ)')
on conflict (country, record_type) do nothing;

-- The records of one type: the date of the record and the day its keep period starts (null = still in use)
create or replace function analytics.rt_dates(p_tenant uuid, p_type text)
returns table (rec date, started date)
language plpgsql stable security definer set search_path to '' as $$
begin
  if p_type = 'invoices' then
    return query select i.invoice_date, (date_trunc('year', i.invoice_date) + interval '1 year' - interval '1 day')::date
      from accounting.invoices i where i.tenant_id = p_tenant and i.status not in ('draft', 'void') and i.invoice_date is not null;
  elsif p_type = 'bills' then
    return query select b.bill_date, (date_trunc('year', b.bill_date) + interval '1 year' - interval '1 day')::date
      from accounting.bills b where b.tenant_id = p_tenant and b.status not in ('draft', 'void') and b.bill_date is not null;
  elsif p_type = 'payroll' then
    return query select r.pay_date, (date_trunc('year', r.pay_date) + interval '1 year' - interval '1 day')::date
      from hr.pay_runs r where r.tenant_id = p_tenant and r.status in ('approved', 'paid');
  elsif p_type = 'hr_files' then
    return query select coalesce(e.end_date, e.start_date), e.end_date
      from hr.employees e where e.tenant_id = p_tenant;
  elsif p_type = 'contracts' then
    return query select coalesce(c.terminated_on, c.end_date, c.start_date),
                        case when c.status in ('terminated', 'expired') then coalesce(c.terminated_on, c.end_date) end
      from revenue.contracts c where c.tenant_id = p_tenant and c.status <> 'draft';
  end if;
end $$;

-- The whole answer for one company. No role check: callers are retention_clock (checks) and the monthly job.
create or replace function analytics.rt_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_country text; v_name text; v_known boolean;
  v_rows jsonb := '[]'::jsonb; t record; x record; ru record; ov record;
  v_years int; v_src text; v_basis text; v_note text;
  v_total_past bigint := 0; v_total_soon bigint := 0;
begin
  select tc.country, coalesce(cp.name, tc.country) into v_country, v_name
    from core.tenant_countries tc left join core.country_packs cp on cp.code = tc.country
   where tc.tenant_id = p_tenant order by tc.is_home desc, tc.added_at limit 1;
  v_known := exists (select 1 from core.retention_rules r where r.country = v_country);

  for t in select * from (values (1, 'invoices', 'Sales invoices'), (2, 'bills', 'Supplier bills'), (3, 'payroll', 'Payroll runs'),
                                 (4, 'hr_files', 'HR files'), (5, 'contracts', 'Contracts')) v(ord, key, label) order by 1
  loop
    select * into ov from core.retention_overrides o where o.tenant_id = p_tenant and o.record_type = t.key;
    select * into ru from core.retention_rules r where r.country = v_country and r.record_type = t.key;
    if ov.years is not null then v_years := ov.years; v_src := 'company'; v_basis := null; v_note := ov.note;
    elsif ru.years is not null then v_years := ru.years; v_src := 'country'; v_basis := ru.basis; v_note := null;
    else v_years := null; v_src := 'none'; v_basis := null; v_note := null; end if;

    select count(*) n, min(d.rec) oldest, count(*) filter (where d.started is null) in_use,
           count(*) filter (where v_years is not null and d.started is not null and d.started + make_interval(years => v_years) < p_today) past,
           count(*) filter (where v_years is not null and d.started is not null
                              and d.started + make_interval(years => v_years) >= p_today
                              and d.started + make_interval(years => v_years) < p_today + 90) soon
      into x from analytics.rt_dates(p_tenant, t.key) d;

    v_total_past := v_total_past + case when v_years is not null then x.past else 0 end;
    v_total_soon := v_total_soon + case when v_years is not null then x.soon else 0 end;
    v_rows := v_rows || jsonb_build_object(
      'key', t.key, 'label', t.label, 'years', v_years, 'source', v_src, 'basis', v_basis, 'note', v_note,
      'country_years', ru.years, 'country_basis', ru.basis,
      'records', x.n, 'oldest', x.oldest, 'in_use', x.in_use,
      'past', case when v_years is not null then x.past end, 'soon', case when v_years is not null then x.soon end);
  end loop;

  return jsonb_build_object('country', v_country, 'country_name', v_name, 'country_known', v_known, 'today', p_today,
    'rows', v_rows, 'past_total', v_total_past, 'soon_total', v_total_soon);
end $$;

-- What the card calls
create or replace function analytics.retention_clock(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.rt_build(p_tenant, current_date) || jsonb_build_object('can_edit', true);
end $$;

-- Set (or clear, when p_years is null) this company's own keep period for a record type
create or replace function analytics.retention_set(p_tenant uuid, p_record_type text, p_years int, p_note text default '')
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if p_record_type not in ('invoices', 'bills', 'payroll', 'hr_files', 'contracts') then
    raise exception 'Unknown record type' using errcode = '22023';
  end if;
  if p_years is null then
    delete from core.retention_overrides where tenant_id = p_tenant and record_type = p_record_type;
  else
    if p_years < 1 or p_years > 100 then raise exception 'Keep period must be between 1 and 100 years' using errcode = '22023'; end if;
    insert into core.retention_overrides (tenant_id, record_type, years, note, set_by, set_at)
    values (p_tenant, p_record_type, p_years, left(coalesce(p_note, ''), 300), (select auth.uid()), now())
    on conflict (tenant_id, record_type) do update set years = excluded.years, note = excluded.note, set_by = excluded.set_by, set_at = now();
  end if;
  return analytics.rt_build(p_tenant, current_date) || jsonb_build_object('can_edit', true);
end $$;

-- Monthly: tell the owners once a month when records are past their period or about to be
create or replace function analytics.retention_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM'); v_body text;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner' and exists (select 1 from core.tenant_countries c where c.tenant_id = m.tenant_id)
  loop
    begin
      g := analytics.rt_build(t.tenant_id, current_date);
      if (g->>'past_total')::bigint + (g->>'soon_total')::bigint > 0 then
        v_body := format('%s records are past the minimum keep period for %s and %s more reach it within 90 days. Nothing is deleted: review them and archive what you no longer need.',
                         g->>'past_total', g->>'country_name', g->>'soon_total');
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Records past their keep period', v_body,
               '/dashboard/governance/compliance#retention', 'retention:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.rt_dates(uuid, text), analytics.rt_build(uuid, date), analytics.retention_notify_all()
  from public, anon, authenticated;
revoke all on function analytics.retention_clock(uuid), analytics.retention_set(uuid, text, int, text) from public, anon;
grant execute on function analytics.retention_clock(uuid), analytics.retention_set(uuid, text, int, text) to authenticated;

select cron.schedule('retention-clock-monthly', '10 9 1 * *', 'select analytics.retention_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'retention-clock-monthly');
