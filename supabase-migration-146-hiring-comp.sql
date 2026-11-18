-- 146: Hiring referrals, hiring reports, total rewards statement, salary benchmarks.
-- Additive only.

-- ---------------------------------------------------------------------------
-- 1. Stage history for applicants (feeds time-in-stage and time-to-hire)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS hr.applicant_stage_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  applicant_id UUID NOT NULL REFERENCES hr.applicants(id) ON DELETE CASCADE,
  stage TEXT NOT NULL,
  entered_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS applicant_stage_events_applicant ON hr.applicant_stage_events (applicant_id, entered_at);
CREATE INDEX IF NOT EXISTS applicant_stage_events_tenant ON hr.applicant_stage_events (tenant_id);
ALTER TABLE hr.applicant_stage_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.applicant_stage_events FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION hr.track_applicant_stage()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF TG_OP = 'INSERT' OR NEW.stage IS DISTINCT FROM OLD.stage THEN
    INSERT INTO hr.applicant_stage_events (tenant_id, applicant_id, stage, entered_at)
      VALUES (NEW.tenant_id, NEW.id, NEW.stage, CASE WHEN TG_OP = 'INSERT' THEN NEW.created_at ELSE coalesce(NEW.stage_changed_at, now()) END);
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION hr.track_applicant_stage() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS applicant_stage_history ON hr.applicants;
CREATE TRIGGER applicant_stage_history AFTER INSERT OR UPDATE OF stage ON hr.applicants
  FOR EACH ROW EXECUTE FUNCTION hr.track_applicant_stage();

-- Backfill: applied at creation, plus the moves written to the system notes
INSERT INTO hr.applicant_stage_events (tenant_id, applicant_id, stage, entered_at)
SELECT a.tenant_id, a.id, 'applied', a.created_at FROM hr.applicants a
WHERE NOT EXISTS (SELECT 1 FROM hr.applicant_stage_events x WHERE x.applicant_id = a.id);

INSERT INTO hr.applicant_stage_events (tenant_id, applicant_id, stage, entered_at)
SELECT n.tenant_id, n.applicant_id, st.stage, n.created_at
FROM hr.applicant_notes n
JOIN LATERAL (SELECT s AS stage FROM unnest(ARRAY['applied','screening','interview','offer','rejected']) s
  WHERE n.body = 'Moved to ' || hr.stage_word(s) OR n.body LIKE 'Moved to ' || hr.stage_word(s) || ': %' LIMIT 1) st ON true
WHERE n.is_system AND n.body LIKE 'Moved to %'
  AND NOT EXISTS (SELECT 1 FROM hr.applicant_stage_events x WHERE x.applicant_id = n.applicant_id AND x.stage = st.stage AND x.entered_at = n.created_at);

INSERT INTO hr.applicant_stage_events (tenant_id, applicant_id, stage, entered_at)
SELECT a.tenant_id, a.id, a.stage, a.stage_changed_at FROM hr.applicants a
WHERE a.stage <> 'applied' AND a.stage_changed_at IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM hr.applicant_stage_events x WHERE x.applicant_id = a.id AND x.stage = a.stage);

-- ---------------------------------------------------------------------------
-- 2. Referrals
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS hr.referral_settings (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  default_bonus NUMERIC NOT NULL DEFAULT 0 CHECK (default_bonus >= 0 AND default_bonus < 100000000),
  bonus_after_days INT NOT NULL DEFAULT 90 CHECK (bonus_after_days BETWEEN 0 AND 730),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE hr.referral_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.referral_settings FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS hr.referrals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  applicant_id UUID NOT NULL UNIQUE REFERENCES hr.applicants(id) ON DELETE CASCADE,
  job_id UUID NOT NULL REFERENCES hr.jobs(id) ON DELETE CASCADE,
  referrer_user_id UUID NOT NULL,
  referrer_employee_id UUID REFERENCES hr.employees(id) ON DELETE SET NULL,
  how_they_know TEXT CHECK (length(how_they_know) <= 500),
  bonus_amount NUMERIC NOT NULL DEFAULT 0 CHECK (bonus_amount >= 0 AND bonus_amount < 100000000),
  bonus_paid_at TIMESTAMPTZ,
  bonus_paid_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS referrals_tenant ON hr.referrals (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS referrals_referrer ON hr.referrals (tenant_id, referrer_user_id);
ALTER TABLE hr.referrals ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.referrals FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION hr.referral_row(r hr.referrals, p_after INT)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'id', r.id, 'applicant_id', a.id, 'candidate', a.full_name, 'email', a.email,
    'job_id', j.id, 'job', j.title, 'job_status', j.status,
    'referrer', coalesce((SELECT btrim(e.first_name || ' ' || coalesce(e.last_name, '')) FROM hr.employees e WHERE e.id = r.referrer_employee_id),
      hr.member_name(r.referrer_user_id), 'A team member'),
    'is_mine', r.referrer_user_id = auth.uid(),
    'how_they_know', r.how_they_know, 'stage', a.stage, 'stage_word', hr.stage_word(a.stage),
    'status', CASE WHEN a.stage = 'hired' THEN 'hired' WHEN a.stage = 'rejected' THEN 'not_hired'
      WHEN a.stage = 'applied' THEN 'submitted' ELSE 'in_progress' END,
    'hired_on', CASE WHEN a.stage = 'hired' THEN coalesce(emp.start_date, a.stage_changed_at::date) END,
    'bonus_amount', r.bonus_amount,
    'bonus_due_on', CASE WHEN a.stage = 'hired' AND r.bonus_amount > 0 THEN coalesce(emp.start_date, a.stage_changed_at::date) + p_after END,
    'bonus_status', CASE WHEN r.bonus_paid_at IS NOT NULL THEN 'paid'
      WHEN a.stage = 'hired' AND r.bonus_amount > 0 THEN
        CASE WHEN coalesce(emp.start_date, a.stage_changed_at::date) + p_after <= current_date THEN 'due' ELSE 'waiting' END
      WHEN r.bonus_amount > 0 AND a.stage <> 'rejected' THEN 'on_hire'
      ELSE 'none' END,
    'bonus_paid_at', r.bonus_paid_at, 'created_at', r.created_at)
  FROM hr.applicants a JOIN hr.jobs j ON j.id = r.job_id
  LEFT JOIN hr.employees emp ON emp.id = a.employee_id
  WHERE a.id = r.applicant_id;
$$;
REVOKE ALL ON FUNCTION hr.referral_row(hr.referrals, INT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION hr.referrals(p_tenant UUID)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_manager BOOLEAN;
  v_set hr.referral_settings;
BEGIN
  PERFORM access.check(p_tenant, false, hr.is_member(p_tenant), 'You are not a member of this company');
  v_manager := hr.is_manager(p_tenant);
  SELECT * INTO v_set FROM hr.referral_settings WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'is_manager', v_manager,
    'currency', accounting.base_currency(p_tenant),
    'default_bonus', coalesce(v_set.default_bonus, 0),
    'bonus_after_days', coalesce(v_set.bonus_after_days, 90),
    'jobs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', j.id, 'title', j.title, 'location', j.location,
        'department', (SELECT d.name FROM hr.departments d WHERE d.id = j.department_id)) ORDER BY j.title)
      FROM hr.jobs j WHERE j.tenant_id = p_tenant AND j.status = 'open'), '[]'),
    'referrals', coalesce((SELECT jsonb_agg(hr.referral_row(r, coalesce(v_set.bonus_after_days, 90)) ORDER BY r.created_at DESC)
      FROM hr.referrals r WHERE r.tenant_id = p_tenant AND (v_manager OR r.referrer_user_id = auth.uid())), '[]'));
END;
$$;

CREATE OR REPLACE FUNCTION hr.refer_candidate(p_tenant UUID, p_job UUID, p_data JSONB)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  person hr.applicants;
  ref hr.referrals;
  job hr.jobs;
  v_email TEXT := lower(btrim(coalesce(p_data->>'email', '')));
  v_employee UUID;
  v_bonus NUMERIC;
  v_after INT;
BEGIN
  PERFORM access.check(p_tenant, false, hr.is_member(p_tenant), 'You are not a member of this company');
  SELECT * INTO job FROM hr.jobs WHERE id = p_job AND tenant_id = p_tenant;
  IF job.id IS NULL OR job.status <> 'open' THEN
    RAISE EXCEPTION 'That job is not open for referrals';
  END IF;
  IF length(btrim(coalesce(p_data->>'full_name', ''))) = 0 THEN
    RAISE EXCEPTION 'Enter their name';
  END IF;
  IF v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
    RAISE EXCEPTION 'Enter a valid email address';
  END IF;
  IF nullif(p_data->>'cv_url', '') IS NOT NULL AND (p_data->>'cv_url') !~* '^https?://' THEN
    RAISE EXCEPTION 'The CV link must start with https://';
  END IF;
  IF length(p_data->>'how_they_know') > 500 THEN
    RAISE EXCEPTION 'Keep how you know them under 500 characters';
  END IF;
  IF EXISTS (SELECT 1 FROM hr.applicants WHERE job_id = p_job AND lower(email) = v_email) THEN
    RAISE EXCEPTION 'Someone with that email has already applied for this job';
  END IF;
  SELECT id INTO v_employee FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() LIMIT 1;
  SELECT default_bonus, bonus_after_days INTO v_bonus, v_after FROM hr.referral_settings WHERE tenant_id = p_tenant;

  INSERT INTO hr.applicants (tenant_id, job_id, full_name, email, phone, cv_url, cover_note, source, created_by)
    VALUES (p_tenant, p_job, left(btrim(p_data->>'full_name'), 200), v_email, left(nullif(btrim(p_data->>'phone'), ''), 40),
      nullif(btrim(p_data->>'cv_url'), ''), left(nullif(btrim(p_data->>'cover_note'), ''), 4000), 'referral', auth.uid())
    RETURNING * INTO person;
  INSERT INTO hr.referrals (tenant_id, applicant_id, job_id, referrer_user_id, referrer_employee_id, how_they_know, bonus_amount)
    VALUES (p_tenant, person.id, p_job, auth.uid(), v_employee, nullif(btrim(p_data->>'how_they_know'), ''), coalesce(v_bonus, 0))
    RETURNING * INTO ref;
  PERFORM hr.applicant_log(person, 'Referred by ' || coalesce(
    (SELECT btrim(e.first_name || ' ' || coalesce(e.last_name, '')) FROM hr.employees e WHERE e.id = v_employee),
    hr.member_name(auth.uid()), 'a team member'));
  BEGIN
    PERFORM hr.alert_recruiters(p_tenant, p_job, 'New referral for ' || job.title,
      person.full_name || ' was referred by a teammate', '/saas/hr/recruitment/' || p_job || '?applicant=' || person.id, 'referral:' || person.id);
  EXCEPTION WHEN others THEN NULL;
  END;
  RETURN hr.referral_row(ref, coalesce(v_after, 90));
EXCEPTION
  WHEN check_violation THEN
    RAISE EXCEPTION 'One of the details is too long or not valid';
END;
$$;

CREATE OR REPLACE FUNCTION hr.save_referral_settings(p_tenant UUID, p_default_bonus NUMERIC, p_after_days INT)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM hr.require_recruiter(p_tenant);
  IF coalesce(p_default_bonus, 0) < 0 THEN RAISE EXCEPTION 'The bonus cannot be negative'; END IF;
  IF coalesce(p_after_days, 90) NOT BETWEEN 0 AND 730 THEN RAISE EXCEPTION 'Pick between 0 and 730 days'; END IF;
  INSERT INTO hr.referral_settings (tenant_id, default_bonus, bonus_after_days)
    VALUES (p_tenant, coalesce(p_default_bonus, 0), coalesce(p_after_days, 90))
  ON CONFLICT (tenant_id) DO UPDATE SET default_bonus = EXCLUDED.default_bonus,
    bonus_after_days = EXCLUDED.bonus_after_days, updated_at = now();
  RETURN hr.referrals(p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION hr.update_referral(p_tenant UUID, p_referral UUID, p_bonus NUMERIC, p_paid BOOLEAN)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  ref hr.referrals;
  v_stage TEXT;
BEGIN
  PERFORM hr.require_recruiter(p_tenant);
  SELECT * INTO ref FROM hr.referrals WHERE id = p_referral AND tenant_id = p_tenant;
  IF ref.id IS NULL THEN RAISE EXCEPTION 'Referral not found'; END IF;
  IF p_bonus IS NOT NULL AND p_bonus < 0 THEN RAISE EXCEPTION 'The bonus cannot be negative'; END IF;
  SELECT stage INTO v_stage FROM hr.applicants WHERE id = ref.applicant_id;
  IF p_paid AND v_stage <> 'hired' THEN RAISE EXCEPTION 'A bonus is only paid once the person is hired'; END IF;
  UPDATE hr.referrals SET
    bonus_amount = coalesce(p_bonus, bonus_amount),
    bonus_paid_at = CASE WHEN p_paid IS NULL THEN bonus_paid_at WHEN p_paid THEN coalesce(bonus_paid_at, now()) END,
    bonus_paid_by = CASE WHEN p_paid IS NULL THEN bonus_paid_by WHEN p_paid THEN coalesce(bonus_paid_by, auth.uid()) END
  WHERE id = p_referral;
  RETURN hr.referrals(p_tenant);
END;
$$;

-- ---------------------------------------------------------------------------
-- 3. Hiring reports
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION hr.hiring_report(p_tenant UUID, p_from DATE DEFAULT NULL, p_to DATE DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_from DATE := coalesce(p_from, current_date - 365);
  v_to DATE := coalesce(p_to, current_date);
BEGIN
  PERFORM hr.require_recruiter(p_tenant);
  RETURN (
    WITH apps AS (
      SELECT a.* FROM hr.applicants a
      WHERE a.tenant_id = p_tenant AND a.created_at::date BETWEEN v_from AND v_to
    ),
    ev AS (
      SELECT e.applicant_id, e.stage, e.entered_at,
        lead(e.entered_at) OVER (PARTITION BY e.applicant_id ORDER BY e.entered_at, e.id) AS left_at
      FROM hr.applicant_stage_events e JOIN apps a ON a.id = e.applicant_id
    ),
    hires AS (
      SELECT a.id, a.job_id, a.source, extract(epoch FROM (a.stage_changed_at - a.created_at)) / 86400 AS days
      FROM apps a WHERE a.stage = 'hired'
    ),
    offers AS (
      SELECT o.status FROM hr.offers o JOIN apps a ON a.id = o.applicant_id
      WHERE o.status IN ('sent', 'accepted', 'declined')
    )
    SELECT jsonb_build_object(
      'from', v_from, 'to', v_to,
      'applicants', (SELECT count(*) FROM apps),
      'hires', (SELECT count(*) FROM hires),
      'time_to_hire_days', (SELECT round(avg(days)::numeric, 1) FROM hires),
      'time_to_hire_median', (SELECT round((percentile_cont(0.5) WITHIN GROUP (ORDER BY days))::numeric, 1) FROM hires),
      'offers_decided', (SELECT count(*) FROM offers WHERE status IN ('accepted', 'declined')),
      'offers_open', (SELECT count(*) FROM offers WHERE status = 'sent'),
      'offers_accepted', (SELECT count(*) FROM offers WHERE status = 'accepted'),
      'offer_acceptance', (SELECT CASE WHEN count(*) FILTER (WHERE status IN ('accepted', 'declined')) > 0 THEN
          round(count(*) FILTER (WHERE status = 'accepted')::numeric / count(*) FILTER (WHERE status IN ('accepted', 'declined')), 3) END FROM offers),
      'stages', coalesce((SELECT jsonb_agg(jsonb_build_object('stage', s.stage, 'label', hr.stage_word(s.stage), 'entered', x.entered,
            'still_here', x.still_here, 'avg_days', x.avg_days) ORDER BY s.ord)
        FROM (VALUES ('applied', 1), ('screening', 2), ('interview', 3), ('offer', 4)) s(stage, ord)
        LEFT JOIN LATERAL (SELECT count(DISTINCT ev.applicant_id) AS entered,
            count(*) FILTER (WHERE ev.left_at IS NULL) AS still_here,
            round((avg(extract(epoch FROM (coalesce(ev.left_at, now()) - ev.entered_at)) / 86400))::numeric, 1) AS avg_days
          FROM ev WHERE ev.stage = s.stage) x ON true), '[]'),
      'sources', coalesce((SELECT jsonb_agg(jsonb_build_object('source', src.source, 'applicants', src.applicants, 'hires', src.hires,
            'conversion', CASE WHEN src.applicants > 0 THEN round(src.hires::numeric / src.applicants, 3) END) ORDER BY src.hires DESC, src.applicants DESC)
        FROM (SELECT a.source, count(*) AS applicants, count(*) FILTER (WHERE a.stage = 'hired') AS hires FROM apps a GROUP BY a.source) src), '[]'),
      'jobs', coalesce((SELECT jsonb_agg(jsonb_build_object('id', j.id, 'title', j.title, 'status', j.status, 'openings', j.openings,
            'applied', p.applied, 'screening', p.screening, 'interview', p.interview, 'offer', p.offer, 'hired', p.hired, 'rejected', p.rejected,
            'time_to_hire_days', (SELECT round(avg(h.days)::numeric, 1) FROM hires h WHERE h.job_id = j.id),
            'days_open', CASE WHEN j.opened_at IS NOT NULL THEN (coalesce(j.closed_at, now())::date - j.opened_at::date) END)
          ORDER BY (j.status = 'open') DESC, p.total DESC, j.title)
        FROM hr.jobs j
        JOIN LATERAL (SELECT count(*) AS total,
            count(*) FILTER (WHERE a.stage = 'applied') AS applied, count(*) FILTER (WHERE a.stage = 'screening') AS screening,
            count(*) FILTER (WHERE a.stage = 'interview') AS interview, count(*) FILTER (WHERE a.stage = 'offer') AS offer,
            count(*) FILTER (WHERE a.stage = 'hired') AS hired, count(*) FILTER (WHERE a.stage = 'rejected') AS rejected
          FROM apps a WHERE a.job_id = j.id) p ON true
        WHERE j.tenant_id = p_tenant AND (p.total > 0 OR j.status = 'open')), '[]')
    ));
END;
$$;

-- ---------------------------------------------------------------------------
-- 4. Total rewards statement
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION comp.total_rewards(p_tenant UUID, p_employee UUID DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_emp UUID := p_employee;
  v_person RECORD;
  v_price NUMERIC;
  v_year_start DATE := date_trunc('year', current_date)::date;
  v_year_end DATE := (date_trunc('year', current_date) + interval '1 year - 1 day')::date;
  v_benefits jsonb;
  v_items jsonb;
  v_equity jsonb;
  v_benefit_total NUMERIC;
  v_item_total NUMERIC;
BEGIN
  PERFORM access.check(p_tenant, false, hr.is_member(p_tenant), 'You are not a member of this company');
  IF v_emp IS NULL THEN
    SELECT id INTO v_emp FROM hr.employees WHERE tenant_id = p_tenant AND user_id = auth.uid() LIMIT 1;
  END IF;
  IF v_emp IS NOT NULL AND NOT comp.can_see_pay(p_tenant, v_emp) THEN
    RAISE EXCEPTION 'You can only see your own statement and the people who report to you';
  END IF;
  SELECT share_price INTO v_price FROM comp.settings WHERE tenant_id = p_tenant;

  IF v_emp IS NOT NULL THEN
    SELECT * INTO v_person FROM comp.people(p_tenant) p WHERE p.employee_id = v_emp;
    IF v_person.employee_id IS NULL THEN RAISE EXCEPTION 'Employee not found'; END IF;

    SELECT coalesce(jsonb_agg(jsonb_build_object('plan', b.name, 'kind', b.kind, 'provider', b.provider,
        'employer_annual', x.er * 12, 'employee_annual', x.ee * 12) ORDER BY b.name), '[]'),
      coalesce(sum(x.er * 12), 0)
    INTO v_benefits, v_benefit_total
    FROM comp.enrollments en JOIN comp.benefit_plans b ON b.id = en.plan_id
    CROSS JOIN LATERAL (SELECT
      CASE WHEN en.cost_basis = 'percent' THEN round(coalesce(v_person.annual, 0) / 12 * en.employer_cost / 100, 2) ELSE en.employer_cost END AS er,
      CASE WHEN en.cost_basis = 'percent' THEN round(coalesce(v_person.annual, 0) / 12 * en.employee_cost / 100, 2) ELSE en.employee_cost END AS ee) x
    WHERE en.employee_id = v_emp AND en.tenant_id = p_tenant AND en.status = 'approved'
      AND en.coverage_start <= current_date AND (en.coverage_end IS NULL OR en.coverage_end >= current_date);

    -- Earnings this calendar year: recurring items count every month they run in the year, one-offs in the year count once
    SELECT coalesce(jsonb_agg(jsonb_build_object('name', i.name, 'category', i.category, 'one_off', i.one_off,
        'monthly', CASE WHEN i.one_off THEN NULL ELSE i.amount END, 'annual', y.amt) ORDER BY y.amt DESC), '[]'),
      coalesce(sum(y.amt), 0)
    INTO v_items, v_item_total
    FROM comp.pay_items i
    CROSS JOIN LATERAL (SELECT CASE WHEN i.one_off THEN CASE WHEN i.start_month BETWEEN v_year_start AND v_year_end THEN i.amount ELSE 0 END
      ELSE i.amount * greatest(0,
        (extract(year FROM least(coalesce(i.end_month, v_year_end), v_year_end)) * 12 + extract(month FROM least(coalesce(i.end_month, v_year_end), v_year_end)))
        - (extract(year FROM greatest(i.start_month, v_year_start)) * 12 + extract(month FROM greatest(i.start_month, v_year_start))) + 1)
      END AS amt) y
    WHERE i.employee_id = v_emp AND i.tenant_id = p_tenant AND i.kind = 'earning' AND y.amt > 0;

    SELECT coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'kind', q.kind, 'units', q.units, 'strike_price', q.strike_price,
        'grant_date', q.grant_date, 'vested_units', v.vested, 'unvested_units', q.units - v.vested,
        'status', q.status,
        'vested_value', CASE WHEN v_price IS NULL THEN NULL ELSE round(v.per_unit * v.vested, 2) END,
        'unvested_value', CASE WHEN v_price IS NULL OR q.status = 'cancelled' THEN CASE WHEN v_price IS NULL THEN NULL ELSE 0 END
          ELSE round(v.per_unit * (q.units - v.vested), 2) END,
        'fully_vested_on', (q.vesting_start + make_interval(months => q.vesting_months))::date
      ) ORDER BY q.grant_date), '[]')
    INTO v_equity
    FROM comp.equity_grants q
    CROSS JOIN LATERAL (SELECT comp.vested_units(q.units, q.vesting_start, q.cliff_months, q.vesting_months,
        CASE WHEN q.status = 'cancelled' THEN least(q.cancelled_on, current_date) ELSE current_date END) AS vested,
      CASE WHEN q.kind = 'options' THEN greatest(coalesce(v_price, 0) - coalesce(q.strike_price, 0), 0) ELSE coalesce(v_price, 0) END AS per_unit) v
    WHERE q.employee_id = v_emp AND q.tenant_id = p_tenant;
  END IF;

  RETURN jsonb_build_object(
    'currency', accounting.base_currency(p_tenant),
    'company', (SELECT t.name FROM public.tenants t WHERE t.id = p_tenant),
    'year', extract(year FROM current_date)::int,
    'as_of', current_date,
    'share_price', v_price,
    'share_price_date', (SELECT share_price_date FROM comp.settings WHERE tenant_id = p_tenant),
    'employee_id', v_emp,
    'can_pick', hr.can_run_payroll(p_tenant) OR EXISTS (SELECT 1 FROM hr.employees e WHERE e.tenant_id = p_tenant AND comp.in_chain(p_tenant, e.id)),
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')), 'job_title', e.job_title)
        ORDER BY e.first_name, e.last_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)
        AND comp.can_see_pay(p_tenant, e.id)), '[]'),
    'person', CASE WHEN v_emp IS NULL THEN NULL ELSE jsonb_build_object(
      'name', v_person.name, 'job_title', v_person.job_title, 'department', v_person.department,
      'start_date', v_person.start_date, 'grade', v_person.grade_code, 'pay_type', v_person.pay_type,
      'amount', v_person.amount, 'hours_per_week', v_person.hours_per_week) END,
    'base_annual', CASE WHEN v_emp IS NULL THEN NULL ELSE coalesce(v_person.annual, 0) END,
    'benefits', coalesce(v_benefits, '[]'),
    'benefits_total', coalesce(v_benefit_total, 0),
    'pay_items', coalesce(v_items, '[]'),
    'pay_items_total', coalesce(v_item_total, 0),
    'equity', coalesce(v_equity, '[]'),
    'equity_vested', (SELECT sum((g->>'vested_value')::numeric) FROM jsonb_array_elements(coalesce(v_equity, '[]')) g),
    'equity_unvested', (SELECT sum((g->>'unvested_value')::numeric) FROM jsonb_array_elements(coalesce(v_equity, '[]')) g)
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 5. Salary benchmarks
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS comp.benchmarks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  role TEXT NOT NULL CHECK (length(role) BETWEEN 1 AND 200),
  level TEXT CHECK (length(level) <= 100),
  location TEXT CHECK (length(location) <= 100),
  currency TEXT NOT NULL CHECK (length(currency) = 3),
  p25 NUMERIC CHECK (p25 >= 0),
  p50 NUMERIC NOT NULL CHECK (p50 > 0),
  p75 NUMERIC CHECK (p75 >= 0),
  source TEXT CHECK (length(source) <= 100),
  as_of DATE,
  imported_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS benchmarks_tenant ON comp.benchmarks (tenant_id, lower(role), lower(coalesce(level, '')));
ALTER TABLE comp.benchmarks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON comp.benchmarks FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION comp.import_benchmarks(p_tenant UUID, p_rows JSONB, p_replace BOOLEAN DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  r JSONB;
  n INT := 0;
  i INT := 0;
  v_cur TEXT := accounting.base_currency(p_tenant);
  v_p50 NUMERIC;
BEGIN
  PERFORM comp.require_hr(p_tenant);
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN
    RAISE EXCEPTION 'The file has no rows to import';
  END IF;
  IF jsonb_array_length(p_rows) > 5000 THEN
    RAISE EXCEPTION 'Import up to 5,000 rows at a time';
  END IF;
  IF p_replace THEN
    DELETE FROM comp.benchmarks WHERE tenant_id = p_tenant;
  END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    i := i + 1;
    IF length(btrim(coalesce(r->>'role', ''))) = 0 THEN
      RAISE EXCEPTION 'Row % has no role', i;
    END IF;
    BEGIN
      v_p50 := nullif(btrim(r->>'p50'), '')::numeric;
    EXCEPTION WHEN others THEN
      RAISE EXCEPTION 'Row % has a p50 that is not a number', i;
    END;
    IF v_p50 IS NULL OR v_p50 <= 0 THEN
      RAISE EXCEPTION 'Row % needs a p50 above zero', i;
    END IF;
    BEGIN
      INSERT INTO comp.benchmarks (tenant_id, role, level, location, currency, p25, p50, p75, source, as_of, imported_by)
      VALUES (p_tenant, left(btrim(r->>'role'), 200), left(nullif(btrim(r->>'level'), ''), 100), left(nullif(btrim(r->>'location'), ''), 100),
        upper(coalesce(nullif(btrim(r->>'currency'), ''), v_cur)),
        nullif(btrim(r->>'p25'), '')::numeric, v_p50, nullif(btrim(r->>'p75'), '')::numeric,
        left(nullif(btrim(r->>'source'), ''), 100), nullif(btrim(r->>'date'), '')::date, auth.uid());
    EXCEPTION
      WHEN invalid_text_representation OR invalid_datetime_format OR datetime_field_overflow THEN
        RAISE EXCEPTION 'Row % has a number or date we could not read', i;
      WHEN check_violation THEN
        RAISE EXCEPTION 'Row % has a value that is too long or not valid (currency must be a 3-letter code)', i;
    END;
    n := n + 1;
  END LOOP;
  RETURN jsonb_build_object('imported', n);
END;
$$;

CREATE OR REPLACE FUNCTION comp.clear_benchmarks(p_tenant UUID, p_source TEXT DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE n INT;
BEGIN
  PERFORM comp.require_hr(p_tenant);
  DELETE FROM comp.benchmarks WHERE tenant_id = p_tenant AND (p_source IS NULL OR coalesce(source, '') = p_source);
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN jsonb_build_object('removed', n);
END;
$$;

-- Matching: an employee matches on role = job title, and level = grade code, grade name or job level name when the
-- benchmark has a level. A band matches benchmarks whose level is its grade code or name. Optional location filter.
CREATE OR REPLACE FUNCTION comp.market_view(p_tenant UUID, p_location TEXT DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_cur TEXT := accounting.base_currency(p_tenant);
  v_loc TEXT := nullif(btrim(p_location), '');
BEGIN
  PERFORM comp.require_payroll(p_tenant);
  RETURN jsonb_build_object(
    'currency', v_cur,
    'location', v_loc,
    'count', (SELECT count(*) FROM comp.benchmarks WHERE tenant_id = p_tenant),
    'locations', coalesce((SELECT jsonb_agg(DISTINCT location) FROM comp.benchmarks WHERE tenant_id = p_tenant AND location IS NOT NULL), '[]'),
    'sources', coalesce((SELECT jsonb_agg(jsonb_build_object('source', s.source, 'rows', s.n, 'as_of', s.as_of) ORDER BY s.as_of DESC NULLS LAST)
      FROM (SELECT source, count(*) n, max(as_of) as_of FROM comp.benchmarks WHERE tenant_id = p_tenant GROUP BY source) s), '[]'),
    'other_currency', (SELECT count(*) FROM comp.benchmarks WHERE tenant_id = p_tenant AND currency <> v_cur),
    'benchmarks', coalesce((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'role', b.role, 'level', b.level, 'location', b.location,
        'currency', b.currency, 'p25', b.p25, 'p50', b.p50, 'p75', b.p75, 'source', b.source, 'as_of', b.as_of)
        ORDER BY b.role, b.level NULLS FIRST, b.location NULLS FIRST)
      FROM (SELECT * FROM comp.benchmarks WHERE tenant_id = p_tenant ORDER BY role, level LIMIT 500) b), '[]'),
    'bands', coalesce((SELECT jsonb_agg(jsonb_build_object('grade_id', g.id, 'code', g.code, 'name', g.name, 'mid', bd.mid_amount,
        'min', bd.min_amount, 'max', bd.max_amount,
        'market_p25', m.p25, 'market_p50', m.p50, 'market_p75', m.p75, 'matches', m.n,
        'mid_vs_market', CASE WHEN m.p50 > 0 AND bd.mid_amount > 0 THEN round(bd.mid_amount / m.p50, 3) END) ORDER BY g.rank, g.code)
      FROM comp.grades g
      LEFT JOIN comp.bands bd ON bd.grade_id = g.id AND bd.currency = v_cur
      LEFT JOIN LATERAL (SELECT round(avg(b.p25), 2) p25, round(avg(b.p50), 2) p50, round(avg(b.p75), 2) p75, count(*) n
        FROM comp.benchmarks b WHERE b.tenant_id = p_tenant AND b.currency = v_cur
          AND lower(b.level) IN (lower(g.code), lower(coalesce(g.name, '')))
          AND (v_loc IS NULL OR lower(coalesce(b.location, '')) = lower(v_loc))) m ON true
      WHERE g.tenant_id = p_tenant), '[]'),
    'people', coalesce((SELECT jsonb_agg(jsonb_build_object('employee_id', p.employee_id, 'name', p.name, 'job_title', p.job_title,
        'grade_code', p.grade_code, 'annual', p.annual, 'market_p25', m.p25, 'market_p50', m.p50, 'market_p75', m.p75,
        'matched_on', m.matched_on,
        'market_compa', CASE WHEN m.p50 > 0 AND p.annual > 0 THEN round(p.annual / m.p50, 3) END) ORDER BY p.name)
      FROM comp.people(p_tenant) p
      LEFT JOIN LATERAL (SELECT b.p25, b.p50, b.p75,
          CASE WHEN b.level IS NULL THEN 'role' ELSE 'role and level' END AS matched_on
        FROM comp.benchmarks b
        WHERE b.tenant_id = p_tenant AND b.currency = v_cur AND p.job_title IS NOT NULL
          AND lower(btrim(b.role)) = lower(btrim(p.job_title))
          AND (b.level IS NULL OR lower(b.level) IN (lower(coalesce(p.grade_code, '')), lower(coalesce(p.grade_name, '')), lower(coalesce(p.level_name, ''))))
          AND (v_loc IS NULL OR lower(coalesce(b.location, '')) = lower(v_loc))
        ORDER BY (b.level IS NOT NULL) DESC, b.as_of DESC NULLS LAST, b.created_at DESC LIMIT 1) m ON true
      WHERE p.end_date IS NULL OR p.end_date >= current_date), '[]')
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION hr.referrals(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION hr.refer_candidate(UUID, UUID, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION hr.save_referral_settings(UUID, NUMERIC, INT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION hr.update_referral(UUID, UUID, NUMERIC, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION hr.hiring_report(UUID, DATE, DATE) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION comp.total_rewards(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION comp.import_benchmarks(UUID, JSONB, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION comp.clear_benchmarks(UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION comp.market_view(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.referrals(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION hr.refer_candidate(UUID, UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION hr.save_referral_settings(UUID, NUMERIC, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION hr.update_referral(UUID, UUID, NUMERIC, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION hr.hiring_report(UUID, DATE, DATE) TO authenticated;
GRANT EXECUTE ON FUNCTION comp.total_rewards(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION comp.import_benchmarks(UUID, JSONB, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION comp.clear_benchmarks(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION comp.market_view(UUID, TEXT) TO authenticated;

NOTIFY pgrst, 'reload schema';
