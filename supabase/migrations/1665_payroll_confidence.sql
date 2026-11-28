-- 1665: payroll confidence per country. Says plainly whether a company's payroll figures (tax and contributions)
-- have been checked against official sources, so the Payroll pages, payslips and the pay-run agent can warn when
-- they are only an estimate.
--
--   hr.payroll_country_status   one row per country that has been looked at (see D:\getly-restore\PAYROLL_SOURCES.md,
--                               2026-11-28). 'checked' only where every rate the engine uses matched an official
--                               government page. Countries without a row fall back to: 'estimate' when the engine has
--                               rules for them (hr.rule_params_for not null), else 'none'.
--   hr.payroll_confidence(p_tenant)  the home country's status (core.tenant_countries.is_home). Members only.
--   trigger on planning.agent_proposals  appends the same estimate note to the payrun_prep agent's draft-run item
--                               (1662), without changing 1662's scan function.
--
-- Does not touch hr.rule_calc, hr.apply_rule_pack or hr.income_tax_tables (build/payroll-engine, 1666).
-- Additive only. Undo: supabase/rollback/1665_payroll_confidence_down.sql

create table if not exists hr.payroll_country_status (
  country     text primary key check (country ~ '^[A-Z]{2}$'),
  status      text not null check (status in ('checked', 'estimate', 'none')),
  checked_on  date,
  source_note text,
  updated_at  timestamptz not null default now()
);
alter table hr.payroll_country_status enable row level security;
revoke all on table hr.payroll_country_status from public, anon, authenticated;

insert into hr.payroll_country_status (country, status, checked_on, source_note) values
  ('GB', 'checked',  '2026-11-28', 'All 12 rates matched gov.uk: rates and thresholds for employers 2026 to 2027; workplace pensions.'),
  ('US', 'checked',  '2026-11-28', 'Federal only. All 8 rates matched IRS Rev. Proc. 2025-32 and Tax Topics 751/759. State income tax is not built in.'),
  ('SA', 'estimate', '2026-11-28', 'GOSI legacy 9%+9%, hazards 2% and SAR 45,000 cap matched; SANED, new-law schedule and minimum wage could not be confirmed.'),
  ('AE', 'estimate', '2026-11-28', 'Mismatch: GPSSA employer share is 15% under Law 57/2023 (engine 12.5%).'),
  ('QA', 'estimate', '2026-11-28', 'GRSIA domestic rates and cap could not be confirmed on an official page.'),
  ('IN', 'estimate', '2026-11-28', 'Official pages (incometaxindia.gov.in, epfo.gov.in) could not be opened; EPF wage ceiling needs checking.'),
  ('NG', 'estimate', '2026-11-28', 'Official pages (nrs.gov.ng, pencom) could not be opened.'),
  ('KE', 'estimate', '2026-11-28', 'KRA PAYE bands, relief and housing levy matched; NSSF ceiling and SHIF rate not confirmed.'),
  ('PH', 'estimate', '2026-11-28', 'BIR table and PhilHealth 5% matched; SSS and Pag-IBIG tables not confirmed.'),
  ('SG', 'estimate', '2026-11-28', 'IRAS rates and CPF 20/17% with SGD 8,000 ceiling matched; no-withholding rule not confirmed.')
on conflict (country) do nothing;

create or replace function hr.payroll_confidence(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_country text;
  v_name text;
  s hr.payroll_country_status;
  v_status text;
begin
  if p_tenant is null or not hr.is_member(p_tenant) then
    raise exception 'Not a member of this company' using errcode = '42501';
  end if;
  select tc.country into v_country from core.tenant_countries tc
   where tc.tenant_id = p_tenant and tc.is_home order by tc.added_at limit 1;
  if v_country is null then
    return jsonb_build_object('country', null, 'country_name', null, 'status', 'estimate', 'checked_on', null,
      'source_note', 'No home country is set for this company, so the company''s own flat rates are used.');
  end if;
  select cp.name into v_name from core.country_packs cp where cp.code = v_country;
  select * into s from hr.payroll_country_status x where x.country = v_country;
  v_status := coalesce(s.status, case when hr.rule_params_for(v_country) is null then 'none' else 'estimate' end);
  return jsonb_build_object('country', v_country, 'country_name', coalesce(v_name, v_country), 'status', v_status,
    'checked_on', s.checked_on, 'source_note', s.source_note);
end;
$function$;
revoke all on function hr.payroll_confidence(uuid) from public, anon;
grant execute on function hr.payroll_confidence(uuid) to authenticated;

-- Pay-run agent (1662): add the estimate note to the draft-run item text when the home country is not checked.
create or replace function hr.payroll_confidence_note(p_country text)
returns text
language sql
stable
set search_path to ''
as $function$
  select case coalesce((select s.status from hr.payroll_country_status s where s.country = p_country),
                       case when p_country is null or hr.rule_params_for(p_country) is null then 'none' else 'estimate' end)
    when 'checked' then null
    when 'none' then 'No payroll rules for ' || coalesce((select cp.name from core.country_packs cp where cp.code = p_country), p_country, 'your country')
      || ' yet - enter amounts manually.'
    else 'Estimate - tax and contributions for ' || coalesce((select cp.name from core.country_packs cp where cp.code = p_country), p_country, 'your country')
      || ' haven''t been checked against official sources. Check with a local payroll adviser before paying.' end;
$function$;
revoke all on function hr.payroll_confidence_note(text) from public, anon, authenticated;

create or replace function hr.payrun_prep_add_note()
returns trigger
language plpgsql
set search_path to ''
as $function$
declare
  v_items jsonb := '[]'::jsonb;
  it jsonb;
  v_note text;
begin
  if new.agent <> 'payrun_prep' or jsonb_typeof(new.items) <> 'array' then return new; end if;
  for it in select x from jsonb_array_elements(new.items) x loop
    if it->>'kind' = 'draft_run' then
      v_note := hr.payroll_confidence_note(it->>'country');
      if v_note is not null and position(v_note in coalesce(it->>'why', '')) = 0 then
        it := it || jsonb_build_object('why', coalesce(it->>'why', '') || ' ' || v_note, 'confidence_note', v_note);
      end if;
    end if;
    v_items := v_items || jsonb_build_array(it);
  end loop;
  new.items := v_items;
  return new;
end;
$function$;
revoke all on function hr.payrun_prep_add_note() from public, anon, authenticated;

drop trigger if exists payrun_prep_confidence_note on planning.agent_proposals;
create trigger payrun_prep_confidence_note before insert on planning.agent_proposals
  for each row when (new.agent = 'payrun_prep') execute function hr.payrun_prep_add_note();
