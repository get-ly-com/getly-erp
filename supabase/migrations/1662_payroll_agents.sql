-- 1662: four Brain agents for payroll and withholding tax. Rules only, no AI. All owner-only (sensitivity 'owner').
--
--   payrun_prep       The next pay date is within 5 days and there is no pay run for that month. There is no pay
--                     calendar table in hr, so the pay date comes from the company's last pay run (same day one month
--                     later; with no run yet, the last day of the current month). The scan works out the run with the
--                     real payroll engine (hr.fill_run inside a block that is rolled back), so gross and net per person
--                     are what the Payroll page would show, and says which payroll rules apply to each person:
--                     built-in SA/AE/GB/US rules, generic country-pack rules (957), or the company's flat rates.
--                     Only when the home country pack (core.tenant_countries, 1661) is verified; otherwise one item
--                     "prepare manually". Approve = hr.create_pay_run, which leaves the run as a DRAFT. Never approves
--                     or pays the run.
--   payroll_journal   An approved or paid pay run with no payroll journal (hr.approve_pay_run normally posts one; runs
--                     approved another way, or whose journal was reversed, have none). Proposes the same lines
--                     approve_pay_run posts: wages 6200, employer contributions 6210, payroll liabilities 2400, net pay
--                     2500. Approve = accounting.insert_entry with source 'payroll' and the run id (the posting path
--                     approve_pay_run uses; there is no separate payroll posting function). Must balance; never twice.
--   payroll_variance  In a draft pay run: gross more than 10% away from the person's last run, new joiners, leavers,
--                     missing bank details. Approve = one to-do per item (planning.act_registry).
--   withholding_prep  Bills paid in the last 90 days to suppliers that a withholding rule covers (accounting.wht_rule_for:
--                     the rules installed from the country pack need a supplier withholding profile with a service
--                     category, so only flagged suppliers match) where nothing was withheld; and withholding already
--                     deducted with no certificate. Approve = accounting.wht_issue_certificate per supplier for the
--                     uncertified deductions, and a to-do with the journal draft for each payment where nothing was
--                     withheld (no journal is posted for those: whether the company bears the tax or recovers it from
--                     the supplier is a person's call). Verified home country only. Never files or remits.
--
-- Each agent is a planning.agent_registry row (planning.run_agent calls planning.scan_<key>); planning.decide_agent
-- (1655) calls planning.approve_<key>(p_tenant, p_proposal) on approval. Money sits in "amount"/"total" keys (1648).
-- Additive only. Undo: supabase/rollback/1662_payroll_agents_down.sql

---------------------------------------------------------------- shared helpers
create or replace function planning.payroll_agent_country(p_tenant uuid)
returns table(country text, verified boolean, rules text)
language sql
stable
set search_path to ''
as $function$
  select tc.country,
         exists (select 1 from accounting.country_packs ap where ap.country = tc.country and ap.status = 'verified'),
         case when tc.country in ('SA', 'AE', 'GB', 'US') then 'built-in ' || tc.country || ' payroll rules'
              when hr.pack_payroll_params(tc.country) is not null then 'generic ' || tc.country || ' country-pack payroll rules'
              else 'no payroll rules in the ' || tc.country || ' pack, so the company flat rates apply' end
  from core.tenant_countries tc
  where tc.tenant_id = p_tenant and tc.is_home
  limit 1;
$function$;
revoke all on function planning.payroll_agent_country(uuid) from public, anon, authenticated;

create or replace function planning.payroll_agent_proposal(p_tenant uuid, p_proposal uuid, p_agent text)
returns planning.agent_proposals
language plpgsql
stable
set search_path to ''
as $function$
declare
  p planning.agent_proposals;
begin
  if accounting.require_manager(p_tenant) <> 'owner' then
    raise exception 'Only the company owner can approve what this agent prepared' using errcode = '42501';
  end if;
  select * into p from planning.agent_proposals x where x.id = p_proposal and x.tenant_id = p_tenant and x.agent = p_agent;
  if not found then raise exception 'Proposal not found'; end if;
  if p.status in ('rejected', 'expired') then raise exception 'This proposal was %', p.status; end if;
  return p;
end;
$function$;
revoke all on function planning.payroll_agent_proposal(uuid, uuid, text) from public, anon, authenticated;

-- Next pay date and month from the last pay run
create or replace function planning.payroll_next_pay(p_tenant uuid)
returns table(month_start date, pay_date date, basis text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  r hr.pay_runs;
begin
  select * into r from hr.pay_runs x where x.tenant_id = p_tenant and x.status <> 'void' order by x.period_start desc limit 1;
  if found then
    month_start := (date_trunc('month', r.period_start) + interval '1 month')::date;
    pay_date := (r.pay_date + interval '1 month')::date;
    basis := 'one month after the last pay date (' || to_char(r.pay_date, 'FMDD Mon YYYY') || ')';
  else
    month_start := date_trunc('month', current_date)::date;
    pay_date := (month_start + interval '1 month - 1 day')::date;
    basis := 'no pay run yet, so the last day of the month';
  end if;
  return next;
end;
$function$;
revoke all on function planning.payroll_next_pay(uuid) from public, anon, authenticated;

---------------------------------------------------------------- payrun_prep
create or replace function planning.scan_payrun_prep(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
set search_path to ''
as $function$
declare
  c record;
  nx record;
  v_end date;
  v_run uuid;
  v_lines jsonb := '[]'::jsonb;
  v_gross numeric := 0; v_net numeric := 0; v_er numeric := 0;
  v_err text;
begin
  items := '[]'::jsonb; total := 0;
  select * into nx from planning.payroll_next_pay(p_tenant);
  v_end := (nx.month_start + interval '1 month - 1 day')::date;

  if nx.pay_date > current_date + 5
     or exists (select 1 from hr.pay_runs x where x.tenant_id = p_tenant and x.status <> 'void'
                  and date_trunc('month', x.period_start) = nx.month_start) then
    title := 'No pay run to prepare';
    summary := 'The next pay date is ' || to_char(nx.pay_date, 'FMDD Mon YYYY') || ' (' || nx.basis || '). A draft run is prepared 5 days before, when none exists for that month.';
    return next; return;
  end if;

  select * into c from planning.payroll_agent_country(p_tenant);
  if c.country is null or not c.verified then
    items := jsonb_build_array(jsonb_build_object('key', 'payrun:not_verified:' || to_char(nx.month_start, 'YYYY-MM'),
      'kind', 'not_verified', 'country', c.country,
      'title', case when c.country is null then 'No home country set - prepare payroll manually'
                    else 'Country pack not verified - prepare payroll manually' end,
      'why', 'Pay date ' || to_char(nx.pay_date, 'FMDD Mon YYYY') || ' for ' || to_char(nx.month_start, 'FMMonth YYYY')
        || '. Get-ly only prepares draft pay runs when the home country pack is verified.',
      'link', '/dashboard/hr/payroll'));
    title := 'Pay run due - prepare manually';
    summary := 'A pay date is within 5 days, but the home country pack is not verified, so no draft run is prepared.';
    return next; return;
  end if;

  -- Work the run out with the real payroll engine, then roll it back
  begin
    insert into hr.pay_runs (tenant_id, run_number, period_start, period_end, pay_date, created_by)
      values (p_tenant, (select coalesce(max(x.run_number), 0) + 1 from hr.pay_runs x where x.tenant_id = p_tenant),
              nx.month_start, v_end, nx.pay_date, auth.uid())
      returning id into v_run;
    perform hr.fill_run(v_run);
    select coalesce(jsonb_agg(jsonb_build_object(
        'employee_id', l.employee_id, 'name', coalesce(nullif(btrim(concat_ws(' ', e.first_name, e.last_name)), ''), 'Employee'),
        'gross', l.gross, 'net', l.net, 'income_tax', l.income_tax, 'employee_contributions', l.employee_contributions,
        'employer_contributions', l.employer_contributions,
        'rules', case when rp.country in ('SA', 'AE', 'GB', 'US') then 'built-in ' || rp.country
                      when rp.country is not null then 'generic ' || rp.country || ' pack (957)'
                      else 'company flat rates' end) order by e.last_name, e.first_name), '[]'::jsonb),
      coalesce(sum(l.gross), 0), coalesce(sum(l.net), 0), coalesce(sum(l.employer_contributions), 0)
      into v_lines, v_gross, v_net, v_er
      from hr.pay_lines l join hr.employees e on e.id = l.employee_id
      left join hr.payroll_profiles f on f.employee_id = l.employee_id
      left join hr.rule_packs rp on rp.id = f.rule_pack_id and rp.is_active
     where l.run_id = v_run;
    raise exception 'payrun_preview_rollback';
  exception when others then
    if sqlerrm <> 'payrun_preview_rollback' then v_err := sqlerrm; end if;
  end;

  if v_err is not null or jsonb_array_length(v_lines) = 0 then
    items := jsonb_build_array(jsonb_build_object('key', 'payrun:blocked:' || to_char(nx.month_start, 'YYYY-MM'), 'kind', 'blocked',
      'title', 'Pay run for ' || to_char(nx.month_start, 'FMMonth YYYY') || ' cannot be worked out',
      'why', coalesce(v_err, 'No one is employed in ' || to_char(nx.month_start, 'FMMonth YYYY')), 'link', '/dashboard/hr/payroll'));
    title := 'Pay run due - needs attention';
    summary := 'A pay date is within 5 days but the run could not be worked out.';
    return next; return;
  end if;

  items := jsonb_build_array(jsonb_build_object('key', 'payrun:' || to_char(nx.month_start, 'YYYY-MM'), 'kind', 'draft_run',
    'month', nx.month_start, 'pay_date', nx.pay_date, 'pay_date_basis', nx.basis,
    'country', c.country, 'rules', c.rules,
    'people', v_lines, 'count', jsonb_array_length(v_lines),
    'amount', round(v_gross, 2), 'net', round(v_net, 2), 'employer_contributions', round(v_er, 2),
    'title', 'Draft pay run for ' || to_char(nx.month_start, 'FMMonth YYYY'),
    'why', jsonb_array_length(v_lines) || ' people, pay date ' || to_char(nx.pay_date, 'FMDD Mon YYYY') || ' (' || nx.basis
      || '). Home country ' || c.country || ': ' || c.rules || '.',
    'link', '/dashboard/hr/payroll'));
  total := round(v_gross, 2);
  title := 'Pay run for ' || to_char(nx.month_start, 'FMMonth YYYY') || ' due ' || to_char(nx.pay_date, 'FMDD Mon');
  summary := 'Worked out with the payroll engine from each person''s pay and payroll profile. Approving creates the run as a '
    || 'draft on the Payroll page. It is not approved or paid: check it there, then approve and pay it yourself.';
  return next;
end;
$function$;
revoke all on function planning.scan_payrun_prep(uuid) from public, anon, authenticated;

create or replace function planning.approve_payrun_prep(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.payroll_agent_proposal(p_tenant, p_proposal, 'payrun_prep');
  it jsonb;
  c record;
  v_month date; v_run json; v_existing uuid;
begin
  select x into it from jsonb_array_elements(p.items) x
   where x->>'kind' = 'draft_run' and not ((x->>'key') = any (coalesce(p.skipped, '{}'))) limit 1;
  if it is null then
    return jsonb_build_object('ok', true, 'agent', 'payrun_prep', 'total', 0,
      'message', 'No draft run created. Prepare this pay run manually on the Payroll page.');
  end if;
  select * into c from planning.payroll_agent_country(p_tenant);
  if c.country is null or not c.verified then
    return jsonb_build_object('ok', true, 'agent', 'payrun_prep', 'total', 0,
      'message', 'Country pack not verified - no draft run created. Prepare payroll manually.');
  end if;
  v_month := (it->>'month')::date;
  select x.id into v_existing from hr.pay_runs x where x.tenant_id = p_tenant and x.status <> 'void'
     and date_trunc('month', x.period_start) = v_month limit 1;
  if v_existing is not null then
    return jsonb_build_object('ok', true, 'agent', 'payrun_prep', 'pay_run_id', v_existing, 'total', 0,
      'message', 'A pay run for ' || to_char(v_month, 'FMMonth YYYY') || ' already exists, so none was created.');
  end if;
  v_run := hr.create_pay_run(p_tenant, v_month, (it->>'pay_date')::date);
  return jsonb_build_object('ok', true, 'agent', 'payrun_prep', 'pay_run_id', v_run->>'id', 'status', v_run->>'status',
    'total', (v_run->>'gross')::numeric, 'net', (v_run->>'net')::numeric,
    'message', 'Draft pay run ' || (v_run->>'run_number') || ' for ' || to_char(v_month, 'FMMonth YYYY')
      || ' created. It is not approved or paid: check it on the Payroll page.');
end;
$function$;
revoke all on function planning.approve_payrun_prep(uuid, uuid) from public, anon;
grant execute on function planning.approve_payrun_prep(uuid, uuid) to authenticated;

---------------------------------------------------------------- payroll_journal
-- Same lines as hr.approve_pay_run
create or replace function planning.payroll_journal_lines(p_tenant uuid, p_run uuid)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  select coalesce(jsonb_agg(l), '[]'::jsonb) from (
    select jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '6200'), 'code', '6200', 'label', 'Wages',
        'debit', sum(gross), 'cost_center_id', cost_center_id) as l
      from hr.pay_lines where run_id = p_run group by cost_center_id having sum(gross) > 0
    union all
    select jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '6210'), 'code', '6210', 'label', 'Employer contributions',
        'debit', sum(employer_contributions), 'cost_center_id', cost_center_id)
      from hr.pay_lines where run_id = p_run group by cost_center_id having sum(employer_contributions) > 0
    union all
    select jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2400'), 'code', '2400',
        'label', 'Payroll liabilities (tax, contributions, deductions)',
        'credit', sum(income_tax + employee_contributions + other_deductions + employer_contributions))
      from hr.pay_lines where run_id = p_run having sum(income_tax + employee_contributions + other_deductions + employer_contributions) > 0
    union all
    select jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2400'), 'code', '2400', 'label', 'Refunds out of payroll liabilities',
        'debit', sum(correction_net_addition + correction_tax_refund))
      from hr.pay_lines where run_id = p_run having sum(correction_net_addition + correction_tax_refund) > 0
    union all
    select jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '2500'), 'code', '2500', 'label', 'Net pay owed',
        'credit', sum(net))
      from hr.pay_lines where run_id = p_run having sum(net) > 0
  ) t;
$function$;
revoke all on function planning.payroll_journal_lines(uuid, uuid) from public, anon, authenticated;

create or replace function planning.payroll_run_posted(p_tenant uuid, p_run uuid)
returns boolean
language sql
stable
set search_path to ''
as $function$
  select exists (select 1 from accounting.journal_entries j
                  where j.tenant_id = p_tenant and j.source_type = 'payroll' and j.source_id = p_run and j.reversal_of is null
                    and not exists (select 1 from accounting.journal_entries r where r.reversal_of = j.id));
$function$;
revoke all on function planning.payroll_run_posted(uuid, uuid) from public, anon, authenticated;

create or replace function planning.scan_payroll_journal(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  r record; v_lines jsonb; dr numeric; cr numeric; n int;
begin
  items := '[]'::jsonb; total := 0;
  for r in select x.* from hr.pay_runs x where x.tenant_id = p_tenant and x.status in ('approved', 'paid')
             and not planning.payroll_run_posted(p_tenant, x.id) order by x.period_start loop
    v_lines := planning.payroll_journal_lines(p_tenant, r.id);
    select coalesce(sum(round(coalesce((l->>'debit')::numeric, 0), 2)), 0), coalesce(sum(round(coalesce((l->>'credit')::numeric, 0), 2)), 0)
      into dr, cr from jsonb_array_elements(v_lines) l;
    items := items || jsonb_build_object('key', 'payjournal:' || r.id, 'pay_run_id', r.id, 'run_number', r.run_number,
      'month', r.period_start, 'date', r.pay_date, 'status', r.status, 'lines', v_lines,
      'amount', dr, 'balanced', dr = cr and dr > 0,
      'title', 'Post the journal for pay run ' || r.run_number || ' (' || to_char(r.period_start, 'FMMonth YYYY') || ')',
      'why', 'The run is ' || r.status || ' but no payroll journal is in the books.'
        || case when dr <> cr then ' The lines do not balance, so it cannot be posted.' when dr = 0 then ' The run has nothing to post.' else '' end,
      'link', '/dashboard/hr/payroll');
    total := total + dr;
  end loop;
  n := jsonb_array_length(items);
  title := case when n = 0 then 'Payroll journals are up to date' when n = 1 then 'Payroll journal missing for 1 run'
                else 'Payroll journals missing for ' || n || ' runs' end;
  summary := 'Approved and paid pay runs with no payroll journal. Approving posts the same lines as approving a run on the '
    || 'Payroll page: wages, employer contributions, payroll liabilities and net pay. Runs already posted are skipped.';
  return next;
end;
$function$;
revoke all on function planning.scan_payroll_journal(uuid) from public, anon, authenticated;

create or replace function planning.approve_payroll_journal(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.payroll_agent_proposal(p_tenant, p_proposal, 'payroll_journal');
  it jsonb; r hr.pay_runs; v_lines jsonb; v_id uuid; dr numeric;
  v_posted jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
begin
  perform hr.require_payroll(p_tenant);
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    select * into r from hr.pay_runs x where x.id = (it->>'pay_run_id')::uuid and x.tenant_id = p_tenant for update;
    if not found or r.status not in ('approved', 'paid') then
      v_skipped := v_skipped || jsonb_build_object('pay_run_id', it->>'pay_run_id', 'reason', 'run is no longer approved or paid'); continue;
    end if;
    perform pg_advisory_xact_lock(hashtextextended(r.id::text, 1662));
    if planning.payroll_run_posted(p_tenant, r.id) then
      v_skipped := v_skipped || jsonb_build_object('pay_run_id', r.id, 'reason', 'already posted'); continue;
    end if;
    -- lines from the run as it is now (insert_entry refuses anything that does not balance)
    v_lines := (select jsonb_agg(l - 'code' - 'label') from jsonb_array_elements(planning.payroll_journal_lines(p_tenant, r.id)) l);
    v_id := accounting.insert_entry(p_tenant, r.pay_date, 'Payroll ' || to_char(r.period_start, 'FMMonth YYYY'), 'payroll', r.id, null, v_lines);
    select sum(debit) into dr from accounting.journal_lines where entry_id = v_id;
    v_posted := v_posted || jsonb_build_object('pay_run_id', r.id, 'entry_id', v_id, 'amount', dr);
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'payroll_journal', 'posted', v_posted, 'skipped', v_skipped,
    'total', (select coalesce(sum((x->>'amount')::numeric), 0) from jsonb_array_elements(v_posted) x),
    'message', jsonb_array_length(v_posted) || ' payroll journal' || case when jsonb_array_length(v_posted) = 1 then '' else 's' end || ' posted'
      || case when jsonb_array_length(v_skipped) > 0 then '; ' || jsonb_array_length(v_skipped) || ' skipped' else '' end || '.');
end;
$function$;
revoke all on function planning.approve_payroll_journal(uuid, uuid) from public, anon;
grant execute on function planning.approve_payroll_journal(uuid, uuid) to authenticated;

---------------------------------------------------------------- payroll_variance
create or replace function planning.scan_payroll_variance(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  r hr.pay_runs; n int;
begin
  items := '[]'::jsonb; total := 0;
  for r in select x.* from hr.pay_runs x where x.tenant_id = p_tenant and x.status = 'draft' order by x.period_start loop
    items := items || coalesce((
      select jsonb_agg(z order by z->>'kind', z->>'name') from (
        -- gross more than 10% away from the person's last run
        select jsonb_build_object('key', 'payvar:gross:' || r.id || ':' || l.employee_id, 'kind', 'gross_change',
          'pay_run_id', r.id, 'employee_id', l.employee_id, 'name', nm.name,
          'amount', l.gross, 'previous', pl.gross, 'change_pct', round((l.gross - pl.gross) / pl.gross * 100, 1),
          'task', left('Check ' || nm.name || '''s pay in the ' || to_char(r.period_start, 'FMMonth YYYY') || ' run', 200),
          'why', 'Gross is ' || round(abs(l.gross - pl.gross) / pl.gross * 100, 1) || '% '
            || case when l.gross > pl.gross then 'higher' else 'lower' end || ' than in pay run ' || pl.run_number || '.',
          'link', '/dashboard/hr/payroll', 'due_in_days', 1) as z
        from hr.pay_lines l
        join lateral (select coalesce(nullif(btrim(concat_ws(' ', e.first_name, e.last_name)), ''), 'Employee') as name
                        from hr.employees e where e.id = l.employee_id) nm on true
        join lateral (select pl0.gross, pr.run_number from hr.pay_lines pl0 join hr.pay_runs pr on pr.id = pl0.run_id
                       where pl0.employee_id = l.employee_id and pr.tenant_id = p_tenant and pr.status <> 'void'
                         and pr.id <> r.id and pr.period_start < r.period_start
                       order by pr.period_start desc limit 1) pl on true
        where l.run_id = r.id and pl.gross > 0 and abs(l.gross - pl.gross) > 0.10 * pl.gross
        union all
        -- joiners and leavers in this run's month
        select jsonb_build_object('key', 'payvar:' || case when e.start_date >= r.period_start then 'joiner' else 'leaver' end
            || ':' || r.id || ':' || e.id,
          'kind', case when e.start_date >= r.period_start then 'joiner' else 'leaver' end,
          'pay_run_id', r.id, 'employee_id', e.id, 'name', coalesce(nullif(btrim(concat_ws(' ', e.first_name, e.last_name)), ''), 'Employee'),
          'amount', l.gross,
          'task', left(case when e.start_date >= r.period_start then 'New joiner: check first pay for ' else 'Leaver: check final pay for ' end
            || coalesce(nullif(btrim(concat_ws(' ', e.first_name, e.last_name)), ''), 'Employee'), 200),
          'why', case when e.start_date >= r.period_start then 'Started ' || to_char(e.start_date, 'FMDD Mon YYYY') || ', so this month is part paid.'
                      else 'Leaves ' || to_char(e.end_date, 'FMDD Mon YYYY') || '. Check the final pay, leave balance and any end-of-service amount.' end,
          'link', '/dashboard/hr/payroll', 'due_in_days', 1)
        from hr.pay_lines l join hr.employees e on e.id = l.employee_id
        where l.run_id = r.id and (e.start_date >= r.period_start or (e.end_date is not null and e.end_date <= r.period_end))
        union all
        -- no bank details on the payroll profile
        select jsonb_build_object('key', 'payvar:bank:' || r.id || ':' || e.id, 'kind', 'no_bank',
          'pay_run_id', r.id, 'employee_id', e.id, 'name', coalesce(nullif(btrim(concat_ws(' ', e.first_name, e.last_name)), ''), 'Employee'),
          'task', left('Add bank details for ' || coalesce(nullif(btrim(concat_ws(' ', e.first_name, e.last_name)), ''), 'Employee'), 200),
          'why', 'No bank account (IBAN) on their payroll profile, so they cannot be included in the bank file.',
          'link', '/dashboard/hr/employees/' || e.id, 'due_in_days', 1)
        from hr.pay_lines l join hr.employees e on e.id = l.employee_id
        left join hr.payroll_profiles f on f.employee_id = l.employee_id
        where l.run_id = r.id and nullif(btrim(coalesce(f.iban, '')), '') is null
      ) q), '[]'::jsonb);
  end loop;
  n := jsonb_array_length(items);
  title := case when n = 0 then 'Draft pay runs look normal' when n = 1 then '1 thing to check in the draft pay run'
                else n || ' things to check in draft pay runs' end;
  summary := 'In draft pay runs: gross more than 10% away from the person''s previous run, new joiners, leavers, and people with '
    || 'no bank details. Approving adds a to-do for each. Nothing in the run is changed.';
  return next;
end;
$function$;
revoke all on function planning.scan_payroll_variance(uuid) from public, anon, authenticated;

create or replace function planning.approve_payroll_variance(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.payroll_agent_proposal(p_tenant, p_proposal, 'payroll_variance');
  r jsonb;
begin
  r := planning.act_registry(p_tenant, (select coalesce(jsonb_agg(x - 'amount' - 'previous'), '[]'::jsonb) from jsonb_array_elements(p.items) x),
                             coalesce(p.skipped, '{}'), 'payroll variance');
  return r || jsonb_build_object('ok', true, 'agent', 'payroll_variance');
end;
$function$;
revoke all on function planning.approve_payroll_variance(uuid, uuid) from public, anon;
grant execute on function planning.approve_payroll_variance(uuid, uuid) to authenticated;

---------------------------------------------------------------- withholding_prep
create or replace function planning.scan_withholding_prep(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  c record; n int; v_rules int; v_flagged int;
begin
  items := '[]'::jsonb; total := 0;
  select * into c from planning.payroll_agent_country(p_tenant);
  if c.country is null or not c.verified then
    items := jsonb_build_array(jsonb_build_object('key', 'wht:not_verified:' || coalesce(c.country, 'none'), 'kind', 'not_verified',
      'title', case when c.country is null then 'No home country set - check withholding manually'
                    else 'Country pack not verified - check withholding manually' end,
      'why', 'Get-ly only prepares withholding certificates when the home country pack is verified.', 'link', '/dashboard/accounting/withholding'));
    title := 'Withholding - prepare manually';
    summary := 'The home country pack is not verified, so withholding is not prepared.';
    return next; return;
  end if;
  select count(*) into v_rules from accounting.wht_rules w where w.tenant_id = p_tenant and w.is_active;
  select count(*) into v_flagged from accounting.wht_vendor_profiles w where w.tenant_id = p_tenant and not w.wht_exempt;

  -- 1. paid in the last 90 days, a rule covers the supplier, nothing withheld
  items := items || coalesce((
    select jsonb_agg(jsonb_build_object('key', 'wht:missed:' || pm.id, 'kind', 'missed', 'bill_id', b.id, 'payment_id', pm.id,
      'bill_number', b.bill_number, 'vendor_id', b.vendor_id, 'vendor', coalesce(v.name, 'Supplier'),
      'date', pm.payment_date, 'gross', pm.amount, 'rule', w.name, 'rate', w.rate,
      'amount', round(pm.amount * w.rate / 100, 2),
      'journal_draft', jsonb_build_array(
        jsonb_build_object('code', '2000', 'label', 'Recover from supplier (or a tax expense if the company bears it)', 'debit', round(pm.amount * w.rate / 100, 2)),
        jsonb_build_object('code', '2170', 'label', 'Withholding tax payable', 'credit', round(pm.amount * w.rate / 100, 2))),
      'task', left('Withholding not deducted on ' || b.bill_number || ' (' || coalesce(v.name, 'Supplier') || ')', 200),
      'why', 'Paid ' || pm.amount || ' on ' || to_char(pm.payment_date, 'FMDD Mon YYYY') || ' with nothing withheld. Rule "' || w.name || '" says '
        || w.rate || '% (' || round(pm.amount * w.rate / 100, 2) || '). Decide whether to recover it from the supplier or bear it, then post the journal.',
      'link', '/dashboard/accounting/withholding', 'due_in_days', 3) order by pm.payment_date)
    from accounting.payments pm
    join accounting.bills b on b.id = pm.bill_id and b.tenant_id = p_tenant
    left join accounting.vendors v on v.id = b.vendor_id
    cross join lateral (select * from accounting.wht_rule_for(p_tenant, b.vendor_id, pm.payment_date)) w
    where pm.tenant_id = p_tenant and pm.voided_at is null and not coalesce(pm.is_write_off, false)
      and pm.payment_date >= current_date - 90 and w.id is not null and pm.amount >= w.threshold and w.rate > 0
      and not exists (select 1 from accounting.wht_deductions d where d.tenant_id = p_tenant and (d.payment_id = pm.id or d.bill_id = b.id))
  ), '[]'::jsonb);

  -- 2. withholding deducted, no certificate yet (one per supplier)
  items := items || coalesce((
    select jsonb_agg(jsonb_build_object('key', 'wht:cert:' || g.vendor_id || ':' || g.d_to, 'kind', 'certificate',
      'vendor_id', g.vendor_id, 'vendor', g.vendor, 'from', g.d_from, 'to', g.d_to,
      'gross', g.gross, 'amount', g.wht, 'count', g.n,
      'title', 'Withholding certificate for ' || g.vendor,
      'why', g.n || ' payment' || case when g.n = 1 then '' else 's' end || ' from ' || to_char(g.d_from, 'FMDD Mon')
        || ' to ' || to_char(g.d_to, 'FMDD Mon YYYY') || ': withheld ' || g.wht || ' on ' || g.gross || '.',
      'link', '/dashboard/accounting/withholding') order by g.vendor)
    from (select d.vendor_id, coalesce(min(v.name), 'Supplier') as vendor, min(d.pay_date) as d_from, max(d.pay_date) as d_to,
                 sum(d.gross) as gross, sum(d.wht_amount) as wht, count(*) as n
            from accounting.wht_deductions d left join accounting.vendors v on v.id = d.vendor_id
           where d.tenant_id = p_tenant and d.certificate_id is null and d.wht_amount > 0
           group by d.vendor_id) g
  ), '[]'::jsonb);

  select coalesce(sum((x->>'amount')::numeric), 0) into total from jsonb_array_elements(items) x;
  n := jsonb_array_length(items);
  title := case when n = 0 then 'Withholding is up to date' when n = 1 then '1 withholding item' else n || ' withholding items' end;
  summary := 'Home country ' || c.country || ' (verified). ' || v_rules || ' active withholding rule' || case when v_rules = 1 then '' else 's' end
    || ', ' || v_flagged || ' supplier' || case when v_flagged = 1 then '' else 's' end || ' with a withholding profile. '
    || case when v_rules = 0 then 'There are no withholding rules, so nothing can be checked. '
            when v_flagged = 0 then 'Rules from the country pack only cover suppliers with a withholding profile, and none has one. ' else '' end
    || 'Approving issues a certificate per supplier for withholding already deducted, and adds a to-do (with a journal draft) where nothing '
    || 'was withheld. Nothing is filed or paid to the tax authority.';
  return next;
end;
$function$;
revoke all on function planning.scan_withholding_prep(uuid) from public, anon, authenticated;

create or replace function planning.approve_withholding_prep(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.payroll_agent_proposal(p_tenant, p_proposal, 'withholding_prep');
  c record; it jsonb; v_id uuid; r jsonb;
  v_certs jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
begin
  select * into c from planning.payroll_agent_country(p_tenant);
  if c.country is null or not c.verified then
    return jsonb_build_object('ok', true, 'agent', 'withholding_prep', 'total', 0,
      'message', 'Country pack not verified - nothing prepared. Check withholding manually.');
  end if;
  for it in select x from jsonb_array_elements(p.items) x
             where x->>'kind' = 'certificate' and not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    if not exists (select 1 from accounting.wht_deductions d where d.tenant_id = p_tenant and d.vendor_id = (it->>'vendor_id')::uuid
                     and d.certificate_id is null and d.wht_amount > 0 and d.pay_date between (it->>'from')::date and (it->>'to')::date) then
      v_skipped := v_skipped || jsonb_build_object('vendor', it->>'vendor', 'reason', 'already certified'); continue;
    end if;
    v_id := accounting.wht_issue_certificate(p_tenant, (it->>'vendor_id')::uuid, (it->>'from')::date, (it->>'to')::date);
    v_certs := v_certs || (select jsonb_build_object('certificate_id', w.id, 'number', w.certificate_number, 'vendor', it->>'vendor',
                 'amount', w.total_wht, 'gross', w.total_gross) from accounting.wht_certificates w where w.id = v_id);
  end loop;
  r := planning.act_registry(p_tenant,
         (select coalesce(jsonb_agg(x - 'amount' - 'gross' - 'journal_draft'), '[]'::jsonb) from jsonb_array_elements(p.items) x where x->>'kind' = 'missed'),
         coalesce(p.skipped, '{}'), 'withholding');
  return jsonb_build_object('ok', true, 'agent', 'withholding_prep', 'certificates', v_certs, 'skipped', v_skipped,
    'tasks', r->'tasks', 'already_open', r->'already_open',
    'total', (select coalesce(sum((x->>'amount')::numeric), 0) from jsonb_array_elements(v_certs) x),
    'message', jsonb_array_length(v_certs) || ' certificate' || case when jsonb_array_length(v_certs) = 1 then '' else 's' end
      || ' issued. ' || (r->>'message') || ' Nothing was filed or remitted.');
end;
$function$;
revoke all on function planning.approve_withholding_prep(uuid, uuid) from public, anon;
grant execute on function planning.approve_withholding_prep(uuid, uuid) to authenticated;

---------------------------------------------------------------- registry
insert into planning.agent_registry (key, module, name, sensitivity) values
  ('payrun_prep', 'HR', 'Pay run preparation', 'owner'),
  ('payroll_journal', 'Accounting', 'Payroll journal', 'owner'),
  ('payroll_variance', 'HR', 'Payroll checks', 'owner'),
  ('withholding_prep', 'Accounting', 'Withholding tax', 'owner')
on conflict (key) do update set sensitivity = 'owner';

notify pgrst, 'reload schema';
