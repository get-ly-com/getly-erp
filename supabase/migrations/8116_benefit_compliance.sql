-- 8116 Benefits compliance checks (ERISA-style good practice).
--
-- Laws such as the US ERISA expect a benefits plan to be written down, offered fairly, decided on time and paid
-- only for people who qualify. This runs plain checks over the company's own benefit records and says what to fix.
-- It is a checklist, not legal advice. Each check returns ok or needs attention, a count, a reason and examples:
--   summary      every active plan has a written summary staff can read (like a Summary Plan Description)
--   costs        every active plan has coverage options with monthly costs
--   decisions    enrolments waiting for HR more than 30 days
--   offers       closed windows where an eligible person neither enrolled nor opted out (no record they were offered)
--   dependants   covered dependants not verified (8115)
--   age          covered children aged 26 or over
--
-- Reused, not rebuilt: comp.benefit_plans, comp.coverage_tiers, comp.enrollment_windows, comp.enrollments,
-- comp.benefit_waivers, comp.window_eligible, comp.dependants, comp.dependant_checks (8115), comp.require_hr.

create or replace function comp.bn8116_compliance(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  c_decide_days constant int := 30;
  c_child_age_limit constant int := 26;
  c_examples constant int := 5;
  v_checks jsonb := '[]'::jsonb;
  v_n int; v_ex jsonb;
begin
  perform comp.require_hr(p_tenant);

  select count(*), coalesce(jsonb_agg(b.name), '[]'::jsonb) into v_n, v_ex
    from (select b.name from comp.benefit_plans b where b.tenant_id = p_tenant and b.is_active
            and nullif(btrim(coalesce(b.description, '')), '') is null order by b.name) b;
  v_checks := v_checks || jsonb_build_object('key', 'summary', 'title', 'Every plan has a written summary', 'count', v_n,
    'ok', v_n = 0, 'examples', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (select x from jsonb_array_elements(v_ex) x limit c_examples) y),
    'why', 'Staff must be able to read what a plan covers, what it costs and how to claim. Add a description to each plan.');

  select count(*), coalesce(jsonb_agg(b.name), '[]'::jsonb) into v_n, v_ex
    from (select b.name from comp.benefit_plans b where b.tenant_id = p_tenant and b.is_active
            and not exists (select 1 from comp.coverage_tiers t where t.plan_id = b.id) order by b.name limit 50) b;
  v_checks := v_checks || jsonb_build_object('key', 'costs', 'title', 'Every plan shows what it costs', 'count', v_n,
    'ok', v_n = 0, 'examples', v_ex,
    'why', 'A plan with no cover options has no stated cost for staff or the company. Add cover options with monthly costs.');

  select count(*), coalesce(jsonb_agg(hr.person_name(en.employee_id) || ' - ' || b.name), '[]'::jsonb) into v_n, v_ex
    from (select en.employee_id, en.plan_id from comp.enrollments en where en.tenant_id = p_tenant and en.status = 'pending'
            and en.created_at < now() - make_interval(days => c_decide_days) order by en.created_at limit 50) en
    join comp.benefit_plans b on b.id = en.plan_id;
  v_checks := v_checks || jsonb_build_object('key', 'decisions', 'title', 'Choices are decided within 30 days', 'count', v_n,
    'ok', v_n = 0, 'examples', v_ex,
    'why', 'People waiting a long time may go without cover. Approve or turn down each choice within 30 days.');

  select count(*), coalesce(jsonb_agg(q.label), '[]'::jsonb) into v_n, v_ex
    from (select hr.person_name(e.id) || ' - ' || w.name label
            from comp.enrollment_windows w join hr.employees e on e.tenant_id = w.tenant_id
           where w.tenant_id = p_tenant and w.plan_id is not null and w.closes_on < current_date
             and w.closes_on >= current_date - 365 and comp.window_eligible(w.id, e.id)
             and not exists (select 1 from comp.enrollments en where en.window_id = w.id and en.employee_id = e.id)
             and not exists (select 1 from comp.benefit_waivers v where v.window_id = w.id and v.employee_id = e.id)
           order by w.closes_on desc limit 200) q;
  v_checks := v_checks || jsonb_build_object('key', 'offers', 'title', 'Everyone eligible was offered cover', 'count', v_n,
    'ok', v_n = 0, 'examples', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (select x from jsonb_array_elements(v_ex) x limit c_examples) y),
    'why', 'In windows closed in the last year these people could join but neither enrolled nor opted out, so there is no record they were offered. Ask them and record an opt-out if they do not want it.');

  select count(*), coalesce(jsonb_agg(q.label), '[]'::jsonb) into v_n, v_ex
    from (select distinct d.id, d.name || ' (' || hr.person_name(d.employee_id) || ')' label
            from comp.dependants d join comp.enrollment_dependants ed on ed.dependant_id = d.id
            join comp.enrollments en on en.id = ed.enrollment_id
            left join comp.dependant_checks c on c.dependant_id = d.id
           where d.tenant_id = p_tenant and en.status = 'approved'
             and (en.coverage_end is null or en.coverage_end >= current_date)
             and coalesce(c.status, 'waiting') <> 'verified' limit 50) q;
  v_checks := v_checks || jsonb_build_object('key', 'dependants', 'title', 'Covered family members are verified', 'count', v_n,
    'ok', v_n = 0, 'examples', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (select x from jsonb_array_elements(v_ex) x limit c_examples) y),
    'why', 'Check proof (for example a marriage or birth certificate) for everyone covered, so only people who qualify are paid for.');

  select count(*), coalesce(jsonb_agg(q.label), '[]'::jsonb) into v_n, v_ex
    from (select distinct d.id, d.name || ' (' || hr.person_name(d.employee_id) || ')' label
            from comp.dependants d join comp.enrollment_dependants ed on ed.dependant_id = d.id
            join comp.enrollments en on en.id = ed.enrollment_id
           where d.tenant_id = p_tenant and d.relationship = 'child' and en.status = 'approved'
             and (en.coverage_end is null or en.coverage_end >= current_date)
             and d.birth_date is not null and age(current_date, d.birth_date) >= make_interval(years => c_child_age_limit)
           limit 50) q;
  v_checks := v_checks || jsonb_build_object('key', 'age', 'title', 'Children are under the age limit', 'count', v_n,
    'ok', v_n = 0, 'examples', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (select x from jsonb_array_elements(v_ex) x limit c_examples) y),
    'why', 'Child cover usually ends at 26. Check the plan rules and end their cover if they no longer qualify.');

  return jsonb_build_object('as_of', current_date, 'checks', v_checks,
    'passed', (select count(*) from jsonb_array_elements(v_checks) c where (c->>'ok')::boolean),
    'total', jsonb_array_length(v_checks),
    'note', 'A checklist of good practice from your own records, not legal advice.');
end $$;

revoke all on function comp.bn8116_compliance(uuid) from public, anon;
grant execute on function comp.bn8116_compliance(uuid) to authenticated;
