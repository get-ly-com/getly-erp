-- 882: Applied to production as 882a (personal details), 882b (reports), 882c (kudos), 882d-f (audit trail triggers,
-- contacts table renamed from emergency_contacts to personal_contacts). This file is the final state.
-- Three HR pieces from the round 8-9 gap audit (items 882, 886 and 891, built together as 882).
--
-- 1. Personal profile and self-service (/saas/hr/my-details, and a Personal tab on the employee page)
--    hr.personal_details   date of birth, gender (optional, with prefer not to say), marital status, nationality,
--                          home address, personal email and phone. One row per employee.
--    hr.personal_contacts  emergency contacts, up to five per employee, in order. Named personal_* (and the name column
--                          contact_name) so the company audit trail (885) treats it as fully private and never uses a
--                          contact's name as the record label.
--    hr.personal_changes   the history: every change request (pending, approved, declined, withdrawn) and every direct
--                          edit by HR (applied), with the values before and after.
--    Privacy: none of this is on hr.employees, which every member can read. These tables have RLS on and no grants at
--    all; only the functions below read them. Only HR (owners, admins, anyone Access lets manage HR) and the person
--    themselves see a record. A person changes their own details by sending a request; HR approves or declines it.
--    Bank details are NOT stored here: hr.payroll_profiles already holds bank name, bank code and IBAN, readable only by
--    people who run payroll.
--    Birthdays: hr.calendar_profiles (842) keeps day and month for the team calendar. The date of birth here is the one
--    source of truth: saving a date of birth copies its day and month into hr.calendar_profiles (the hide flags are
--    kept), and while a date of birth is on file the calendar's birthday cannot be set to a different day.
--
-- 2. People reports (/saas/hr/reports), HR only: headcount trend, joiners and leavers, turnover, absence rate, Bradford
--    factor, tenure bands, department mix, gender mix and the gender pay gap (mean and median hourly pay, and pay
--    quartiles) from hr.compensation. Any cut (department, tenure band, gender group) with fewer than 5 people is hidden,
--    and when only one group in a cut is hidden the next smallest is hidden too so it cannot be worked out from the total.
--
-- 3. Kudos and recognition (/saas/hr/kudos), every member: a praise wall, company value tags, a monthly leaderboard and
--    applause. Owners and admins can also share a kudos in the announcements feed.
--    hr.kudos_values, hr.kudos, hr.kudos_recipients, hr.kudos_tags, hr.kudos_reactions.

-- ============================================================ 1. personal details: tables
CREATE TABLE IF NOT EXISTS hr.personal_details (
  employee_id uuid PRIMARY KEY REFERENCES hr.employees(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  date_of_birth date CHECK (date_of_birth IS NULL OR date_of_birth >= DATE '1900-01-01'),
  gender text CHECK (gender IS NULL OR gender IN ('female', 'male', 'non_binary', 'another', 'prefer_not_to_say')),
  marital_status text CHECK (marital_status IS NULL OR marital_status IN ('single', 'married', 'civil_partnership', 'separated',
    'divorced', 'widowed', 'prefer_not_to_say')),
  nationality text CHECK (length(nationality) <= 100),
  address_line1 text CHECK (length(address_line1) <= 200),
  address_line2 text CHECK (length(address_line2) <= 200),
  city text CHECK (length(city) <= 100),
  region text CHECK (length(region) <= 100),
  postcode text CHECK (length(postcode) <= 20),
  country text CHECK (length(country) <= 100),
  personal_email text CHECK (length(personal_email) <= 254),
  personal_phone text CHECK (length(personal_phone) <= 40),
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS personal_details_tenant_idx ON hr.personal_details (tenant_id);

CREATE TABLE IF NOT EXISTS hr.personal_contacts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  contact_name text NOT NULL CHECK (btrim(contact_name) <> '' AND length(contact_name) <= 200),
  relationship text CHECK (length(relationship) <= 100),
  phone text NOT NULL CHECK (btrim(phone) <> '' AND length(phone) <= 40),
  alt_phone text CHECK (length(alt_phone) <= 40),
  email text CHECK (length(email) <= 254),
  position smallint NOT NULL DEFAULT 1 CHECK (position BETWEEN 1 AND 5),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS personal_contacts_employee_idx ON hr.personal_contacts (employee_id, position);
CREATE INDEX IF NOT EXISTS personal_contacts_tenant_idx ON hr.personal_contacts (tenant_id);

CREATE TABLE IF NOT EXISTS hr.personal_changes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('request', 'hr_edit')),
  status text NOT NULL CHECK (status IN ('pending', 'approved', 'declined', 'withdrawn', 'applied')),
  changes jsonb NOT NULL DEFAULT '{}'::jsonb,
  before jsonb NOT NULL DEFAULT '{}'::jsonb,
  contacts jsonb,
  contacts_before jsonb,
  note text CHECK (length(note) <= 1000),
  requested_by uuid DEFAULT auth.uid(),
  requested_at timestamptz NOT NULL DEFAULT now(),
  decided_by uuid,
  decided_at timestamptz,
  decision_note text CHECK (length(decision_note) <= 1000),
  CHECK ((kind = 'hr_edit') = (status = 'applied'))
);
CREATE INDEX IF NOT EXISTS personal_changes_employee_idx ON hr.personal_changes (employee_id, requested_at DESC);
CREATE INDEX IF NOT EXISTS personal_changes_tenant_idx ON hr.personal_changes (tenant_id, status);
CREATE UNIQUE INDEX IF NOT EXISTS personal_changes_one_pending ON hr.personal_changes (employee_id) WHERE status = 'pending';

ALTER TABLE hr.personal_details ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.personal_contacts ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.personal_changes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.personal_details, hr.personal_contacts, hr.personal_changes FROM anon, authenticated;

-- ============================================================ 1. personal details: helpers
CREATE OR REPLACE FUNCTION hr.personal_fields()
RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT ARRAY['date_of_birth', 'gender', 'marital_status', 'nationality', 'address_line1', 'address_line2', 'city', 'region',
    'postcode', 'country', 'personal_email', 'personal_phone'];
$$;

-- Every field for one employee (all null when nothing is on file)
CREATE OR REPLACE FUNCTION hr.personal_json(p_employee uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('date_of_birth', pd.date_of_birth, 'gender', pd.gender, 'marital_status', pd.marital_status,
    'nationality', pd.nationality, 'address_line1', pd.address_line1, 'address_line2', pd.address_line2, 'city', pd.city,
    'region', pd.region, 'postcode', pd.postcode, 'country', pd.country, 'personal_email', pd.personal_email,
    'personal_phone', pd.personal_phone)
  FROM (SELECT 1) one LEFT JOIN hr.personal_details pd ON pd.employee_id = p_employee;
$$;

CREATE OR REPLACE FUNCTION hr.personal_contacts_json(p_employee uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object('name', c.contact_name, 'relationship', c.relationship, 'phone', c.phone,
    'alt_phone', c.alt_phone, 'email', c.email) ORDER BY c.position), '[]'::jsonb)
  FROM hr.personal_contacts c WHERE c.employee_id = p_employee;
$$;

-- Checks and tidies the fields that were sent. Only known fields come back; blank means "clear it".
CREATE OR REPLACE FUNCTION hr.personal_clean(p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE k text; v text; d date; v_max int; v_out jsonb := '{}'::jsonb;
BEGIN
  IF p_data IS NULL OR jsonb_typeof(p_data) <> 'object' THEN RETURN v_out; END IF;
  FOREACH k IN ARRAY hr.personal_fields() LOOP
    IF NOT (p_data ? k) THEN CONTINUE; END IF;
    v := nullif(btrim(coalesce(p_data->>k, '')), '');
    IF k = 'date_of_birth' AND v IS NOT NULL THEN
      BEGIN d := v::date; EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter the date of birth as a real date'; END;
      IF d < DATE '1900-01-01' THEN RAISE EXCEPTION 'Check the year of the date of birth'; END IF;
      v := d::text;
    ELSIF k = 'gender' AND v IS NOT NULL AND v NOT IN ('female', 'male', 'non_binary', 'another', 'prefer_not_to_say') THEN
      RAISE EXCEPTION 'Choose a gender from the list, or leave it blank';
    ELSIF k = 'marital_status' AND v IS NOT NULL AND v NOT IN ('single', 'married', 'civil_partnership', 'separated', 'divorced',
        'widowed', 'prefer_not_to_say') THEN
      RAISE EXCEPTION 'Choose a marital status from the list, or leave it blank';
    ELSIF k = 'personal_email' AND v IS NOT NULL AND v !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' THEN
      RAISE EXCEPTION 'Enter a valid personal email';
    ELSIF k = 'personal_phone' AND v IS NOT NULL AND v !~ '^[+0-9 ()./-]{5,40}$' THEN
      RAISE EXCEPTION 'Enter a valid personal phone number';
    END IF;
    v_max := CASE k WHEN 'postcode' THEN 20 WHEN 'personal_email' THEN 254 WHEN 'personal_phone' THEN 40
      WHEN 'address_line1' THEN 200 WHEN 'address_line2' THEN 200 ELSE 100 END;
    IF length(v) > v_max THEN
      RAISE EXCEPTION 'The % is too long', replace(replace(k, 'address_line', 'address line '), '_', ' ');
    END IF;
    v_out := v_out || jsonb_build_object(k, v);
  END LOOP;
  RETURN v_out;
END $$;

-- The emergency contacts as sent: up to five, each with a name and a phone number
CREATE OR REPLACE FUNCTION hr.personal_clean_contacts(p_list jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE c jsonb; v_out jsonb := '[]'::jsonb; v_name text; v_phone text; v_alt text; v_email text; v_rel text;
BEGIN
  IF p_list IS NULL OR jsonb_typeof(p_list) = 'null' THEN RETURN NULL; END IF;
  IF jsonb_typeof(p_list) <> 'array' THEN RAISE EXCEPTION 'Emergency contacts must be a list'; END IF;
  IF jsonb_array_length(p_list) > 5 THEN RAISE EXCEPTION 'Add at most five emergency contacts'; END IF;
  FOR c IN SELECT x FROM jsonb_array_elements(p_list) x LOOP
    v_name := nullif(btrim(coalesce(c->>'name', '')), '');
    v_phone := nullif(btrim(coalesce(c->>'phone', '')), '');
    v_alt := nullif(btrim(coalesce(c->>'alt_phone', '')), '');
    v_email := nullif(btrim(coalesce(c->>'email', '')), '');
    v_rel := nullif(btrim(coalesce(c->>'relationship', '')), '');
    IF v_name IS NULL AND v_phone IS NULL AND v_alt IS NULL AND v_email IS NULL AND v_rel IS NULL THEN CONTINUE; END IF;
    IF v_name IS NULL THEN RAISE EXCEPTION 'Give each emergency contact a name'; END IF;
    IF length(v_name) > 200 THEN RAISE EXCEPTION 'Keep emergency contact names under 200 characters'; END IF;
    IF v_phone IS NULL THEN RAISE EXCEPTION 'Give a phone number for %', v_name; END IF;
    IF v_phone !~ '^[+0-9 ()./-]{5,40}$' THEN RAISE EXCEPTION 'Check the phone number for %', v_name; END IF;
    IF v_alt IS NOT NULL AND v_alt !~ '^[+0-9 ()./-]{5,40}$' THEN RAISE EXCEPTION 'Check the other phone number for %', v_name; END IF;
    IF v_email IS NOT NULL AND (v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' OR length(v_email) > 254) THEN
      RAISE EXCEPTION 'Check the email for %', v_name;
    END IF;
    IF length(v_rel) > 100 THEN RAISE EXCEPTION 'Keep the relationship short'; END IF;
    v_out := v_out || jsonb_build_array(jsonb_build_object('name', v_name, 'relationship', v_rel, 'phone', v_phone,
      'alt_phone', v_alt, 'email', v_email));
  END LOOP;
  RETURN v_out;
END $$;

-- Writes the changed fields and, when given, replaces the emergency contacts
CREATE OR REPLACE FUNCTION hr.personal_apply(p_tenant uuid, p_employee uuid, p_changes jsonb, p_contacts jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c jsonb := coalesce(p_changes, '{}'::jsonb);
BEGIN
  IF c <> '{}'::jsonb THEN
    INSERT INTO hr.personal_details (employee_id, tenant_id, updated_by) VALUES (p_employee, p_tenant, auth.uid())
      ON CONFLICT (employee_id) DO NOTHING;
    UPDATE hr.personal_details SET
      date_of_birth = CASE WHEN c ? 'date_of_birth' THEN (c->>'date_of_birth')::date ELSE date_of_birth END,
      gender = CASE WHEN c ? 'gender' THEN c->>'gender' ELSE gender END,
      marital_status = CASE WHEN c ? 'marital_status' THEN c->>'marital_status' ELSE marital_status END,
      nationality = CASE WHEN c ? 'nationality' THEN c->>'nationality' ELSE nationality END,
      address_line1 = CASE WHEN c ? 'address_line1' THEN c->>'address_line1' ELSE address_line1 END,
      address_line2 = CASE WHEN c ? 'address_line2' THEN c->>'address_line2' ELSE address_line2 END,
      city = CASE WHEN c ? 'city' THEN c->>'city' ELSE city END,
      region = CASE WHEN c ? 'region' THEN c->>'region' ELSE region END,
      postcode = CASE WHEN c ? 'postcode' THEN c->>'postcode' ELSE postcode END,
      country = CASE WHEN c ? 'country' THEN c->>'country' ELSE country END,
      personal_email = CASE WHEN c ? 'personal_email' THEN c->>'personal_email' ELSE personal_email END,
      personal_phone = CASE WHEN c ? 'personal_phone' THEN c->>'personal_phone' ELSE personal_phone END,
      updated_by = auth.uid(), updated_at = now()
    WHERE employee_id = p_employee AND tenant_id = p_tenant;
  END IF;
  IF p_contacts IS NOT NULL THEN
    DELETE FROM hr.personal_contacts WHERE employee_id = p_employee AND tenant_id = p_tenant;
    INSERT INTO hr.personal_contacts (tenant_id, employee_id, contact_name, relationship, phone, alt_phone, email, position)
      SELECT p_tenant, p_employee, x.c->>'name', x.c->>'relationship', x.c->>'phone', x.c->>'alt_phone', x.c->>'email', x.o
      FROM jsonb_array_elements(p_contacts) WITH ORDINALITY AS x(c, o);
  END IF;
END $$;

-- How the caller may see one employee's personal details: 'hr', 'self' or null
CREATE OR REPLACE FUNCTION hr.personal_access(p_tenant uuid, p_employee uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.overtime_role(p_tenant);
BEGIN
  IF NOT EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = p_employee AND e.tenant_id = p_tenant) THEN RETURN NULL; END IF;
  IF v_role = 'hr' THEN RETURN 'hr'; END IF;
  IF EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = p_employee AND e.user_id = auth.uid()) THEN RETURN 'self'; END IF;
  RETURN NULL;
END $$;

CREATE OR REPLACE FUNCTION hr.personal_change_json(c hr.personal_changes)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', c.id, 'employee_id', c.employee_id, 'kind', c.kind, 'status', c.status,
    'changes', c.changes, 'before', c.before, 'contacts', c.contacts, 'contacts_before', c.contacts_before, 'note', c.note,
    'requested_by', hr.member_name(c.requested_by), 'requested_at', c.requested_at, 'is_mine', c.requested_by = auth.uid(),
    'decided_by', hr.member_name(c.decided_by), 'decided_at', c.decided_at, 'decision_note', c.decision_note,
    'employee', (SELECT btrim(e.first_name || ' ' || coalesce(e.last_name, '')) FROM hr.employees e WHERE e.id = c.employee_id),
    'job_title', (SELECT e.job_title FROM hr.employees e WHERE e.id = c.employee_id));
$$;

CREATE OR REPLACE FUNCTION hr.personal_history(p_employee uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(hr.personal_change_json(c) ORDER BY c.requested_at DESC), '[]'::jsonb)
  FROM hr.personal_changes c WHERE c.employee_id = p_employee;
$$;

-- One employee's record as the page shows it
CREATE OR REPLACE FUNCTION hr.personal_record(p_employee uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('employee_id', e.id, 'name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')),
    'job_title', e.job_title, 'details', hr.personal_json(e.id), 'contacts', hr.personal_contacts_json(e.id),
    'updated_at', (SELECT pd.updated_at FROM hr.personal_details pd WHERE pd.employee_id = e.id),
    'updated_by', (SELECT hr.member_name(pd.updated_by) FROM hr.personal_details pd WHERE pd.employee_id = e.id),
    'pending', (SELECT hr.personal_change_json(c) FROM hr.personal_changes c WHERE c.employee_id = e.id AND c.status = 'pending'),
    'history', hr.personal_history(e.id),
    'calendar_birthday', (SELECT CASE WHEN cp.birth_month IS NOT NULL THEN jsonb_build_object('day', cp.birth_day, 'month', cp.birth_month) END
      FROM hr.calendar_profiles cp WHERE cp.employee_id = e.id))
  FROM hr.employees e WHERE e.id = p_employee;
$$;

-- Company audit trail (885): every change is logged, with every personal value redacted in the log itself. The tables
-- match accounting.audit_privacy's 'personal' rule, so the log rows are fully private too.
DROP TRIGGER IF EXISTS audit_row ON hr.personal_details;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON hr.personal_details FOR EACH ROW
  EXECUTE FUNCTION accounting.audit_row('employee_id',
    'date_of_birth,gender,marital_status,nationality,address_line1,address_line2,city,region,postcode,country,personal_email,personal_phone');
DROP TRIGGER IF EXISTS audit_row ON hr.personal_contacts;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON hr.personal_contacts FOR EACH ROW
  EXECUTE FUNCTION accounting.audit_row('', 'contact_name,relationship,phone,alt_phone,email');
DROP TRIGGER IF EXISTS audit_row ON hr.personal_changes;
CREATE TRIGGER audit_row AFTER INSERT OR UPDATE OR DELETE ON hr.personal_changes FOR EACH ROW
  EXECUTE FUNCTION accounting.audit_row('', 'changes,before,contacts,contacts_before,note,decision_note');

-- ============================================================ 1. birthday: one source of truth
-- A date of birth on file sets the calendar birthday (day and month). The hide flags on the calendar stay as they are.
CREATE OR REPLACE FUNCTION hr.personal_birthday_sync()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.date_of_birth IS NOT NULL AND (TG_OP = 'INSERT' OR NEW.date_of_birth IS DISTINCT FROM OLD.date_of_birth) THEN
    INSERT INTO hr.calendar_profiles (employee_id, tenant_id, birth_day, birth_month, updated_by, updated_at)
      VALUES (NEW.employee_id, NEW.tenant_id, extract(day FROM NEW.date_of_birth)::smallint,
        extract(month FROM NEW.date_of_birth)::smallint, auth.uid(), now())
      ON CONFLICT (employee_id) DO UPDATE SET birth_day = EXCLUDED.birth_day, birth_month = EXCLUDED.birth_month, updated_at = now();
  END IF;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS personal_birthday_sync ON hr.personal_details;
CREATE TRIGGER personal_birthday_sync AFTER INSERT OR UPDATE OF date_of_birth ON hr.personal_details
  FOR EACH ROW EXECUTE FUNCTION hr.personal_birthday_sync();

-- While a date of birth is on file, the calendar birthday follows it: a blank one is filled in, a different one is refused
CREATE OR REPLACE FUNCTION hr.calendar_birthday_from_dob()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_dob date;
BEGIN
  SELECT pd.date_of_birth INTO v_dob FROM hr.personal_details pd WHERE pd.employee_id = NEW.employee_id;
  IF v_dob IS NULL THEN RETURN NEW; END IF;
  IF NEW.birth_day IS NULL OR NEW.birth_month IS NULL THEN
    NEW.birth_day := extract(day FROM v_dob)::smallint; NEW.birth_month := extract(month FROM v_dob)::smallint;
  ELSIF NEW.birth_day <> extract(day FROM v_dob)::smallint OR NEW.birth_month <> extract(month FROM v_dob)::smallint THEN
    RAISE EXCEPTION 'This birthday comes from the date of birth in personal details. Change it on My details';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS calendar_birthday_from_dob ON hr.calendar_profiles;
CREATE TRIGGER calendar_birthday_from_dob BEFORE INSERT OR UPDATE OF birth_day, birth_month ON hr.calendar_profiles
  FOR EACH ROW EXECUTE FUNCTION hr.calendar_birthday_from_dob();

-- ============================================================ 1. personal details: RPCs
-- The My details page: your own record, and for HR the queue of requests waiting
CREATE OR REPLACE FUNCTION hr.personal_overview(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.overtime_role(p_tenant); me hr.employees := hr.calendar_me(p_tenant, auth.uid());
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot see personal details');
  RETURN jsonb_build_object('role', v_role, 'is_hr', v_role = 'hr', 'today', current_date, 'me', me.id,
    'record', CASE WHEN me.id IS NOT NULL THEN hr.personal_record(me.id) END,
    'queue', CASE WHEN v_role = 'hr' THEN coalesce((SELECT jsonb_agg(hr.personal_change_json(c) ORDER BY c.requested_at)
        FROM hr.personal_changes c WHERE c.tenant_id = p_tenant AND c.status = 'pending'), '[]'::jsonb) ELSE '[]'::jsonb END,
    'recent', CASE WHEN v_role = 'hr' THEN coalesce((SELECT jsonb_agg(x.j ORDER BY x.at DESC) FROM (
        SELECT hr.personal_change_json(c) AS j, coalesce(c.decided_at, c.requested_at) AS at FROM hr.personal_changes c
        WHERE c.tenant_id = p_tenant AND c.status <> 'pending' ORDER BY coalesce(c.decided_at, c.requested_at) DESC LIMIT 50) x), '[]'::jsonb)
      ELSE '[]'::jsonb END);
END $$;

-- One person's record: HR, or the person themselves
CREATE OR REPLACE FUNCTION hr.personal_get(p_tenant uuid, p_employee uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_access text;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot see personal details');
  v_access := hr.personal_access(p_tenant, p_employee);
  IF v_access IS NULL THEN RAISE EXCEPTION 'Only HR and the person themselves can see personal details' USING ERRCODE = '42501'; END IF;
  RETURN hr.personal_record(p_employee) || jsonb_build_object('access', v_access);
END $$;

-- Ask HR to change your own details. p_data: { details: {...changed fields}, contacts: [...] or null, note }
-- A newer request replaces one still waiting.
CREATE OR REPLACE FUNCTION hr.personal_request(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE me hr.employees := hr.calendar_me(p_tenant, auth.uid()); v_clean jsonb; v_cur jsonb; v_changes jsonb; v_before jsonb;
  v_contacts jsonb; v_cur_contacts jsonb; v_note text := nullif(btrim(coalesce(p_data->>'note', '')), ''); v_id uuid;
BEGIN
  PERFORM hr.overtime_role(p_tenant);
  PERFORM access.check(p_tenant, false, true, 'You cannot change personal details');
  IF me.id IS NULL THEN RAISE EXCEPTION 'You do not have an employee record in this company. Ask HR to add you'; END IF;
  IF length(v_note) > 1000 THEN RAISE EXCEPTION 'Keep the note under 1000 characters'; END IF;
  v_clean := hr.personal_clean(p_data->'details');
  IF v_clean ? 'date_of_birth' AND (v_clean->>'date_of_birth')::date > current_date THEN RAISE EXCEPTION 'The date of birth cannot be in the future'; END IF;
  v_cur := hr.personal_json(me.id);
  SELECT coalesce(jsonb_object_agg(k.key, k.value), '{}'::jsonb) INTO v_changes FROM jsonb_each(v_clean) k WHERE v_cur->k.key IS DISTINCT FROM k.value;
  SELECT coalesce(jsonb_object_agg(k.key, v_cur->k.key), '{}'::jsonb) INTO v_before FROM jsonb_each(v_changes) k;
  v_contacts := hr.personal_clean_contacts(p_data->'contacts');
  v_cur_contacts := hr.personal_contacts_json(me.id);
  IF v_contacts IS NOT NULL AND v_contacts = v_cur_contacts THEN v_contacts := NULL; END IF;
  IF v_changes = '{}'::jsonb AND v_contacts IS NULL THEN RAISE EXCEPTION 'Nothing has changed'; END IF;

  UPDATE hr.personal_changes SET status = 'withdrawn', decided_at = now(), decided_by = auth.uid(),
      decision_note = 'Replaced by a newer request'
    WHERE employee_id = me.id AND tenant_id = p_tenant AND status = 'pending';
  INSERT INTO hr.personal_changes (tenant_id, employee_id, kind, status, changes, before, contacts, contacts_before, note, requested_by)
    VALUES (p_tenant, me.id, 'request', 'pending', v_changes, v_before, v_contacts,
      CASE WHEN v_contacts IS NOT NULL THEN v_cur_contacts END, v_note, auth.uid())
    RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id, 'fields', (SELECT count(*) FROM jsonb_object_keys(v_changes)), 'contacts', v_contacts IS NOT NULL);
END $$;

-- Take back your own request while it is waiting
CREATE OR REPLACE FUNCTION hr.personal_withdraw(p_tenant uuid, p_change uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM hr.overtime_role(p_tenant);
  PERFORM access.check(p_tenant, false, true, 'You cannot change personal details');
  UPDATE hr.personal_changes SET status = 'withdrawn', decided_at = now(), decided_by = auth.uid()
    WHERE id = p_change AND tenant_id = p_tenant AND status = 'pending' AND requested_by = auth.uid();
  IF NOT FOUND THEN RAISE EXCEPTION 'That request was not found or has already been decided'; END IF;
  RETURN true;
END $$;

-- HR approves (the changes are applied) or declines a request
CREATE OR REPLACE FUNCTION hr.personal_decide(p_tenant uuid, p_change uuid, p_approve boolean, p_note text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE c hr.personal_changes; v_note text := nullif(btrim(coalesce(p_note, '')), '');
BEGIN
  PERFORM access.check(p_tenant, true, hr.overtime_role(p_tenant) = 'hr', 'Only owners, admins and HR managers can decide change requests');
  IF length(v_note) > 1000 THEN RAISE EXCEPTION 'Keep the note under 1000 characters'; END IF;
  SELECT * INTO c FROM hr.personal_changes WHERE id = p_change AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That request was not found'; END IF;
  IF c.status <> 'pending' THEN RAISE EXCEPTION 'That request has already been decided'; END IF;
  IF NOT coalesce(p_approve, false) AND v_note IS NULL THEN RAISE EXCEPTION 'Say why the request is declined'; END IF;
  IF p_approve THEN PERFORM hr.personal_apply(p_tenant, c.employee_id, c.changes, c.contacts); END IF;
  UPDATE hr.personal_changes SET status = CASE WHEN p_approve THEN 'approved' ELSE 'declined' END,
      decided_by = auth.uid(), decided_at = now(), decision_note = v_note
    WHERE id = c.id;
  RETURN jsonb_build_object('id', c.id, 'status', CASE WHEN p_approve THEN 'approved' ELSE 'declined' END);
END $$;

-- HR changes someone's details directly. Kept in the history as an HR edit.
CREATE OR REPLACE FUNCTION hr.personal_save(p_tenant uuid, p_employee uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_clean jsonb; v_cur jsonb; v_changes jsonb; v_before jsonb; v_contacts jsonb; v_cur_contacts jsonb;
  v_note text := nullif(btrim(coalesce(p_data->>'note', '')), '');
BEGIN
  PERFORM access.check(p_tenant, true, hr.overtime_role(p_tenant) = 'hr', 'Only owners, admins and HR managers can change someone else’s personal details');
  IF NOT EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = p_employee AND e.tenant_id = p_tenant) THEN RAISE EXCEPTION 'That person was not found'; END IF;
  IF length(v_note) > 1000 THEN RAISE EXCEPTION 'Keep the note under 1000 characters'; END IF;
  v_clean := hr.personal_clean(p_data->'details');
  IF v_clean ? 'date_of_birth' AND (v_clean->>'date_of_birth')::date > current_date THEN RAISE EXCEPTION 'The date of birth cannot be in the future'; END IF;
  v_cur := hr.personal_json(p_employee);
  SELECT coalesce(jsonb_object_agg(k.key, k.value), '{}'::jsonb) INTO v_changes FROM jsonb_each(v_clean) k WHERE v_cur->k.key IS DISTINCT FROM k.value;
  SELECT coalesce(jsonb_object_agg(k.key, v_cur->k.key), '{}'::jsonb) INTO v_before FROM jsonb_each(v_changes) k;
  v_contacts := hr.personal_clean_contacts(p_data->'contacts');
  v_cur_contacts := hr.personal_contacts_json(p_employee);
  IF v_contacts IS NOT NULL AND v_contacts = v_cur_contacts THEN v_contacts := NULL; END IF;
  IF v_changes = '{}'::jsonb AND v_contacts IS NULL THEN RETURN jsonb_build_object('changed', false); END IF;
  PERFORM hr.personal_apply(p_tenant, p_employee, v_changes, v_contacts);
  INSERT INTO hr.personal_changes (tenant_id, employee_id, kind, status, changes, before, contacts, contacts_before, note,
      requested_by, decided_by, decided_at)
    VALUES (p_tenant, p_employee, 'hr_edit', 'applied', v_changes, v_before, v_contacts,
      CASE WHEN v_contacts IS NOT NULL THEN v_cur_contacts END, v_note, auth.uid(), auth.uid(), now());
  RETURN jsonb_build_object('changed', true);
END $$;

-- Erase someone's personal details, emergency contacts and change history (for example after they leave, or on request)
CREATE OR REPLACE FUNCTION hr.personal_erase(p_tenant uuid, p_employee uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, true, hr.overtime_role(p_tenant) = 'hr', 'Only owners, admins and HR managers can erase personal details');
  IF NOT EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = p_employee AND e.tenant_id = p_tenant) THEN RAISE EXCEPTION 'That person was not found'; END IF;
  DELETE FROM hr.personal_changes WHERE employee_id = p_employee AND tenant_id = p_tenant;
  DELETE FROM hr.personal_contacts WHERE employee_id = p_employee AND tenant_id = p_tenant;
  DELETE FROM hr.personal_details WHERE employee_id = p_employee AND tenant_id = p_tenant;
  RETURN true;
END $$;

-- ============================================================ 2. people reports
-- Hides groups smaller than p_k. When only one group is hidden, the next smallest is hidden too.
CREATE OR REPLACE FUNCTION hr.people_suppress(p_rows jsonb, p_k int)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
DECLARE v_small int; v_next text;
BEGIN
  SELECT count(*) INTO v_small FROM jsonb_array_elements(p_rows) r WHERE (r->>'count')::int < p_k;
  IF v_small = 1 THEN
    SELECT r->>'key' INTO v_next FROM jsonb_array_elements(p_rows) r WHERE (r->>'count')::int >= p_k
      ORDER BY (r->>'count')::int, r->>'key' LIMIT 1;
  END IF;
  RETURN coalesce((SELECT jsonb_agg(CASE WHEN (r->>'count')::int < p_k OR r->>'key' = v_next
      THEN (r - 'count' - 'extra') || jsonb_build_object('count', NULL, 'suppressed', true)
      ELSE r || jsonb_build_object('suppressed', false) END ORDER BY o)
    FROM jsonb_array_elements(p_rows) WITH ORDINALITY x(r, o)), '[]'::jsonb);
END $$;

CREATE OR REPLACE FUNCTION hr.people_report(p_tenant uuid, p_months int DEFAULT 12)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE k constant int := 5; v_today date := current_date; v_months int := least(greatest(coalesce(p_months, 12), 3), 36);
  v_from date; v_w_from date := current_date - 364; v_rest int[];
  v_trend jsonb; v_head int; v_leavers int; v_avg numeric; v_turnover numeric;
  v_absence jsonb; v_bradford jsonb; v_tenure jsonb; v_depts jsonb; v_gender jsonb; v_gap jsonb; v_types jsonb;
  v_f int; v_m int; v_quart jsonb; v_paid int;
BEGIN
  PERFORM access.check(p_tenant, true, hr.overtime_role(p_tenant) = 'hr', 'Only owners, admins and HR managers can see people reports');
  v_from := (date_trunc('month', v_today) - make_interval(months => v_months - 1))::date;
  v_rest := (hr.overtime_cfg(p_tenant)).rest_days;

  -- Headcount at each month end, with joiners and leavers in the month
  SELECT jsonb_agg(jsonb_build_object('month', m.ms, 'headcount', m.head, 'joiners', m.joiners, 'leavers', m.leavers) ORDER BY m.ms)
    INTO v_trend
  FROM (
    SELECT g.ms::date AS ms,
      (SELECT count(*) FROM hr.employees e WHERE e.tenant_id = p_tenant AND coalesce(e.start_date, DATE '1900-01-01') <= g.me
        AND (e.end_date IS NULL OR e.end_date >= g.me)) AS head,
      (SELECT count(*) FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.start_date BETWEEN g.ms AND g.me) AS joiners,
      (SELECT count(*) FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.end_date BETWEEN g.ms AND g.me) AS leavers
    FROM (SELECT d AS ms, least((d + interval '1 month - 1 day')::date, v_today) AS me
          FROM generate_series(v_from, date_trunc('month', v_today)::date, interval '1 month') d) g
  ) m;

  SELECT count(*) INTO v_head FROM hr.employees e WHERE e.tenant_id = p_tenant
    AND coalesce(e.start_date, DATE '1900-01-01') <= v_today AND (e.end_date IS NULL OR e.end_date >= v_today);
  -- Turnover over the last 12 months: leavers divided by the average of the month-end headcounts
  SELECT count(*) INTO v_leavers FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.end_date > v_today - 365 AND e.end_date <= v_today;
  SELECT avg(x.head) INTO v_avg FROM (
    SELECT (SELECT count(*) FROM hr.employees e WHERE e.tenant_id = p_tenant AND coalesce(e.start_date, DATE '1900-01-01') <= g.me
      AND (e.end_date IS NULL OR e.end_date >= g.me)) AS head
    FROM (SELECT least((d + interval '1 month - 1 day')::date, v_today) AS me
          FROM generate_series(date_trunc('month', v_today) - interval '11 months', date_trunc('month', v_today), interval '1 month') d) g) x;
  v_turnover := CASE WHEN v_avg > 0 THEN round(v_leavers * 100.0 / v_avg, 1) END;

  -- Sickness absence over the last 52 weeks. Leave types whose name mentions sickness count as absence.
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) ORDER BY t.name), '[]'::jsonb) INTO v_types
    FROM hr.leave_types t WHERE t.tenant_id = p_tenant AND t.name ~* '(sick|ill|medical|absen|unwell)';

  WITH days AS (
    SELECT d::date AS d, (NOT (extract(isodow FROM d)::int = ANY (v_rest))
      AND NOT EXISTS (SELECT 1 FROM hr.holidays h WHERE h.tenant_id = p_tenant AND h.holiday_date = d::date)) AS working
    FROM generate_series(v_w_from, v_today, interval '1 day') d
  ), cum AS (
    SELECT d, sum(CASE WHEN working THEN 1 ELSE 0 END) OVER (ORDER BY d) AS n FROM days
  ), emp AS (
    SELECT e.id, btrim(e.first_name || ' ' || coalesce(e.last_name, '')) AS name, e.job_title, e.department_id,
      greatest(coalesce(e.start_date, v_w_from), v_w_from) AS f, least(coalesce(e.end_date, v_today), v_today) AS t
    FROM hr.employees e WHERE e.tenant_id = p_tenant
  ), avail AS (
    SELECT emp.id, coalesce((SELECT n FROM cum WHERE cum.d = emp.t), 0) - coalesce((SELECT n FROM cum WHERE cum.d = emp.f - 1), 0) AS days
    FROM emp WHERE emp.f <= emp.t
  ), sick AS (
    SELECT l.employee_id,
      count(*) AS spells,
      sum(round(l.days * ((least(l.end_date, v_today) - greatest(l.start_date, v_w_from) + 1)::numeric
        / nullif(l.end_date - l.start_date + 1, 0)), 1)) AS days
    FROM hr.leave_requests l JOIN hr.leave_types t ON t.id = l.leave_type_id AND t.name ~* '(sick|ill|medical|absen|unwell)'
    WHERE l.tenant_id = p_tenant AND l.status = 'approved' AND l.start_date <= v_today AND l.end_date >= v_w_from
    GROUP BY l.employee_id
  )
  SELECT jsonb_build_object(
      'from', v_w_from, 'to', v_today,
      'days_lost', coalesce((SELECT sum(days) FROM sick), 0),
      'spells', coalesce((SELECT sum(spells) FROM sick), 0),
      'available_days', coalesce((SELECT sum(days) FROM avail), 0),
      'rate', CASE WHEN coalesce((SELECT sum(days) FROM avail), 0) > 0
        THEN round(coalesce((SELECT sum(days) FROM sick), 0) * 100.0 / (SELECT sum(days) FROM avail), 2) END,
      'people_absent', (SELECT count(*) FROM sick)),
    coalesce((SELECT jsonb_agg(jsonb_build_object('employee_id', s.employee_id, 'name', emp.name, 'job_title', emp.job_title,
        'spells', s.spells, 'days', s.days, 'score', (s.spells * s.spells * s.days)::numeric(12, 1),
        'band', CASE WHEN s.spells * s.spells * s.days > 400 THEN 'formal' WHEN s.spells * s.spells * s.days > 200 THEN 'review'
          WHEN s.spells * s.spells * s.days > 50 THEN 'chat' ELSE 'none' END) ORDER BY s.spells * s.spells * s.days DESC, emp.name)
      FROM (SELECT * FROM sick ORDER BY spells * spells * days DESC LIMIT 50) s JOIN emp ON emp.id = s.employee_id), '[]'::jsonb)
    INTO v_absence, v_bradford;

  -- Tenure of people here today
  SELECT hr.people_suppress(jsonb_agg(jsonb_build_object('key', b.key, 'label', b.label, 'count', coalesce(c.n, 0)) ORDER BY b.o), k)
    INTO v_tenure
  FROM (VALUES (1, 'lt1', 'Under 1 year'), (2, '1to2', '1 to 2 years'), (3, '2to5', '2 to 5 years'), (4, '5to10', '5 to 10 years'),
      (5, '10plus', '10 years or more')) b(o, key, label)
  LEFT JOIN (
    SELECT CASE WHEN age(v_today, e.start_date) < interval '1 year' THEN 'lt1' WHEN age(v_today, e.start_date) < interval '2 years' THEN '1to2'
      WHEN age(v_today, e.start_date) < interval '5 years' THEN '2to5' WHEN age(v_today, e.start_date) < interval '10 years' THEN '5to10'
      ELSE '10plus' END AS key, count(*) AS n
    FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.start_date IS NOT NULL AND e.start_date <= v_today
      AND (e.end_date IS NULL OR e.end_date >= v_today)
    GROUP BY 1) c ON c.key = b.key;

  -- Department mix today, with leavers and turnover over the last 12 months
  SELECT hr.people_suppress(coalesce(jsonb_agg(jsonb_build_object('key', coalesce(x.id::text, 'none'), 'label', x.name, 'count', x.head,
      'leavers', x.leavers, 'turnover', CASE WHEN x.head + x.leavers > 0 THEN round(x.leavers * 100.0 / ((x.head + x.head + x.leavers) / 2.0), 1) END)
      ORDER BY x.head DESC, x.name), '[]'::jsonb), k)
    INTO v_depts
  FROM (
    SELECT d.id, coalesce(d.name, 'No department') AS name,
      count(*) FILTER (WHERE coalesce(e.start_date, DATE '1900-01-01') <= v_today AND (e.end_date IS NULL OR e.end_date >= v_today)) AS head,
      count(*) FILTER (WHERE e.end_date > v_today - 365 AND e.end_date <= v_today) AS leavers
    FROM hr.employees e LEFT JOIN hr.departments d ON d.id = e.department_id
    WHERE e.tenant_id = p_tenant
    GROUP BY d.id, d.name
    HAVING count(*) FILTER (WHERE coalesce(e.start_date, DATE '1900-01-01') <= v_today AND (e.end_date IS NULL OR e.end_date >= v_today)) > 0
  ) x;
  -- A hidden department hides its leavers and turnover too
  SELECT jsonb_agg(CASE WHEN (x.r->>'suppressed')::boolean THEN x.r - 'leavers' - 'turnover' ELSE x.r END ORDER BY x.o) INTO v_depts
    FROM jsonb_array_elements(v_depts) WITH ORDINALITY AS x(r, o);

  -- Gender mix today, from personal details
  SELECT hr.people_suppress(jsonb_agg(jsonb_build_object('key', b.key, 'label', b.label, 'count', coalesce(c.n, 0)) ORDER BY b.o), k)
    INTO v_gender
  FROM (VALUES (1, 'female', 'Women'), (2, 'male', 'Men'), (3, 'another', 'Non-binary or another gender'),
      (4, 'prefer_not_to_say', 'Prefer not to say'), (5, 'unknown', 'Not given')) b(o, key, label)
  LEFT JOIN (
    SELECT CASE WHEN pd.gender IN ('non_binary', 'another') THEN 'another' ELSE coalesce(pd.gender, 'unknown') END AS key, count(*) AS n
    FROM hr.employees e LEFT JOIN hr.personal_details pd ON pd.employee_id = e.id
    WHERE e.tenant_id = p_tenant AND coalesce(e.start_date, DATE '1900-01-01') <= v_today AND (e.end_date IS NULL OR e.end_date >= v_today)
    GROUP BY 1) c ON c.key = b.key;

  -- Gender pay gap on hourly pay (salary divided by 52 weeks of the contracted hours, 40 when not set)
  WITH pay AS (
    SELECT pd.gender, CASE WHEN coalesce(c.pay_type, 'salary') = 'salary' THEN c.amount / (52 * coalesce(nullif(c.hours_per_week, 0), 40))
      ELSE c.amount END AS hourly
    FROM hr.employees e JOIN hr.compensation c ON c.employee_id = e.id AND c.amount > 0
    JOIN hr.personal_details pd ON pd.employee_id = e.id AND pd.gender IN ('female', 'male')
    WHERE e.tenant_id = p_tenant AND coalesce(e.start_date, DATE '1900-01-01') <= v_today AND (e.end_date IS NULL OR e.end_date >= v_today)
  ), s AS (
    SELECT gender, count(*) AS n, avg(hourly) AS mean, percentile_cont(0.5) WITHIN GROUP (ORDER BY hourly) AS median FROM pay GROUP BY gender
  ), q AS (
    SELECT ntile(4) OVER (ORDER BY hourly) AS quartile, gender FROM pay
  )
  SELECT (SELECT n FROM s WHERE gender = 'female'), (SELECT n FROM s WHERE gender = 'male'), (SELECT count(*) FROM pay),
    jsonb_build_object(
      'mean_women', (SELECT round(mean, 2) FROM s WHERE gender = 'female'), 'mean_men', (SELECT round(mean, 2) FROM s WHERE gender = 'male'),
      'median_women', (SELECT round(median::numeric, 2) FROM s WHERE gender = 'female'), 'median_men', (SELECT round(median::numeric, 2) FROM s WHERE gender = 'male'),
      'mean_gap', (SELECT round((m.mean - f.mean) * 100 / nullif(m.mean, 0), 1) FROM s m, s f WHERE m.gender = 'male' AND f.gender = 'female'),
      'median_gap', (SELECT round(((m.median - f.median) * 100 / nullif(m.median, 0))::numeric, 1) FROM s m, s f WHERE m.gender = 'male' AND f.gender = 'female')),
    (SELECT jsonb_agg(jsonb_build_object('quartile', quartile, 'count', n, 'women_pct', round(w * 100.0 / n, 1), 'men_pct', round((n - w) * 100.0 / n, 1)) ORDER BY quartile)
      FROM (SELECT quartile, count(*) AS n, count(*) FILTER (WHERE gender = 'female') AS w FROM q GROUP BY quartile) z)
    INTO v_f, v_m, v_paid, v_gap, v_quart;

  RETURN jsonb_build_object(
    'today', v_today, 'months', v_months, 'min_group', k,
    'headcount', v_head, 'trend', coalesce(v_trend, '[]'::jsonb),
    'joiners_12m', (SELECT count(*) FROM hr.employees e WHERE e.tenant_id = p_tenant AND e.start_date > v_today - 365 AND e.start_date <= v_today),
    'leavers_12m', v_leavers, 'average_headcount_12m', round(coalesce(v_avg, 0), 1), 'turnover_12m', v_turnover,
    'absence', v_absence, 'absence_types', v_types, 'bradford', v_bradford,
    'tenure', v_tenure, 'departments', coalesce(v_depts, '[]'::jsonb), 'gender', v_gender,
    'pay_gap', CASE WHEN coalesce(v_f, 0) >= k AND coalesce(v_m, 0) >= k THEN v_gap || jsonb_build_object('women', v_f, 'men', v_m,
        'quartiles', CASE WHEN v_paid >= 4 * k THEN v_quart END) END,
    'pay_gap_reason', CASE WHEN coalesce(v_f, 0) < k OR coalesce(v_m, 0) < k
      THEN 'The pay gap needs at least ' || k || ' women and ' || k || ' men with pay and gender on file' END,
    'gender_on_file', (SELECT count(*) FROM hr.employees e JOIN hr.personal_details pd ON pd.employee_id = e.id AND pd.gender IS NOT NULL
      WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= v_today)));
END $$;

-- ============================================================ 3. kudos: tables
CREATE TABLE IF NOT EXISTS hr.kudos_values (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (btrim(name) <> '' AND length(name) <= 60),
  description text CHECK (length(description) <= 300),
  color text NOT NULL DEFAULT 'blue' CHECK (color IN ('blue', 'green', 'amber', 'purple', 'red', 'teal')),
  position int NOT NULL DEFAULT 1,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS kudos_values_name_uq ON hr.kudos_values (tenant_id, lower(name));

CREATE TABLE IF NOT EXISTS hr.kudos (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  message text NOT NULL CHECK (btrim(message) <> '' AND length(message) <= 1000),
  given_by uuid NOT NULL DEFAULT auth.uid(),
  announcement_id uuid REFERENCES hr.announcements(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS kudos_tenant_idx ON hr.kudos (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS kudos_given_by_idx ON hr.kudos (tenant_id, given_by, created_at);

CREATE TABLE IF NOT EXISTS hr.kudos_recipients (
  kudos_id uuid NOT NULL REFERENCES hr.kudos(id) ON DELETE CASCADE,
  employee_id uuid NOT NULL REFERENCES hr.employees(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  PRIMARY KEY (kudos_id, employee_id)
);
CREATE INDEX IF NOT EXISTS kudos_recipients_employee_idx ON hr.kudos_recipients (employee_id);

CREATE TABLE IF NOT EXISTS hr.kudos_tags (
  kudos_id uuid NOT NULL REFERENCES hr.kudos(id) ON DELETE CASCADE,
  value_id uuid NOT NULL REFERENCES hr.kudos_values(id) ON DELETE CASCADE,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  PRIMARY KEY (kudos_id, value_id)
);
CREATE INDEX IF NOT EXISTS kudos_tags_value_idx ON hr.kudos_tags (value_id);

CREATE TABLE IF NOT EXISTS hr.kudos_reactions (
  kudos_id uuid NOT NULL REFERENCES hr.kudos(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (kudos_id, user_id)
);

ALTER TABLE hr.kudos_values ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.kudos ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.kudos_recipients ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.kudos_tags ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.kudos_reactions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON hr.kudos_values, hr.kudos, hr.kudos_recipients, hr.kudos_tags, hr.kudos_reactions FROM anon, authenticated;

-- ============================================================ 3. kudos: RPCs
-- Starter values the first time a company opens the page. HR can rename, add or retire them.
CREATE OR REPLACE FUNCTION hr.kudos_seed(p_tenant uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM hr.kudos_values v WHERE v.tenant_id = p_tenant) THEN RETURN; END IF;
  INSERT INTO hr.kudos_values (tenant_id, name, description, color, position) VALUES
    (p_tenant, 'Teamwork', 'Helped others and made the team stronger', 'blue', 1),
    (p_tenant, 'Customer first', 'Went out of their way for a customer', 'green', 2),
    (p_tenant, 'Ownership', 'Saw something through without being asked', 'amber', 3),
    (p_tenant, 'Doing the right thing', 'Acted with honesty and care', 'purple', 4),
    (p_tenant, 'Going the extra mile', 'Did more than the job needed', 'teal', 5)
  ON CONFLICT DO NOTHING;
END $$;

CREATE OR REPLACE FUNCTION hr.kudos_json(k hr.kudos, p_hr boolean)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object('id', k.id, 'message', k.message, 'created_at', k.created_at,
    'giver', hr.member_name(k.given_by), 'giver_is_me', k.given_by = auth.uid(),
    'recipients', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')),
        'job_title', e.job_title, 'is_me', e.user_id IS NOT DISTINCT FROM auth.uid()) ORDER BY e.first_name, e.last_name)
      FROM hr.kudos_recipients r JOIN hr.employees e ON e.id = r.employee_id WHERE r.kudos_id = k.id), '[]'::jsonb),
    'values', coalesce((SELECT jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name, 'color', v.color) ORDER BY v.position, v.name)
      FROM hr.kudos_tags t JOIN hr.kudos_values v ON v.id = t.value_id WHERE t.kudos_id = k.id), '[]'::jsonb),
    'applause', (SELECT count(*) FROM hr.kudos_reactions x WHERE x.kudos_id = k.id),
    'applauded', EXISTS (SELECT 1 FROM hr.kudos_reactions x WHERE x.kudos_id = k.id AND x.user_id = auth.uid()),
    'announced', k.announcement_id IS NOT NULL,
    'can_delete', p_hr OR k.given_by = auth.uid());
$$;

-- The wall, the values and the leaderboard for a month. Filters: a value or a person (employee) on the wall.
CREATE OR REPLACE FUNCTION hr.kudos_overview(p_tenant uuid, p_month date DEFAULT NULL, p_value uuid DEFAULT NULL, p_person uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_role text := hr.overtime_role(p_tenant); v_hr boolean; me hr.employees := hr.calendar_me(p_tenant, auth.uid());
  v_ms date := date_trunc('month', coalesce(p_month, current_date))::date; v_me date;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot see kudos');
  v_hr := v_role = 'hr';
  v_me := (v_ms + interval '1 month')::date;
  PERFORM hr.kudos_seed(p_tenant);
  RETURN jsonb_build_object('role', v_role, 'can_manage', v_hr, 'can_announce', hr.is_manager(p_tenant), 'me', me.id,
    'month', v_ms, 'this_month', date_trunc('month', current_date)::date,
    'values', coalesce((SELECT jsonb_agg(jsonb_build_object('id', v.id, 'name', v.name, 'description', v.description, 'color', v.color,
        'position', v.position, 'is_active', v.is_active,
        'month_count', (SELECT count(*) FROM hr.kudos_tags t JOIN hr.kudos k ON k.id = t.kudos_id
          WHERE t.value_id = v.id AND k.created_at >= v_ms AND k.created_at < v_me),
        'total', (SELECT count(*) FROM hr.kudos_tags t WHERE t.value_id = v.id)) ORDER BY v.position, v.name)
      FROM hr.kudos_values v WHERE v.tenant_id = p_tenant AND (v.is_active OR v_hr)), '[]'::jsonb),
    'wall', coalesce((SELECT jsonb_agg(hr.kudos_json(x, v_hr) ORDER BY x.created_at DESC) FROM (
        SELECT k.* FROM hr.kudos k WHERE k.tenant_id = p_tenant
          AND (p_value IS NULL OR EXISTS (SELECT 1 FROM hr.kudos_tags t WHERE t.kudos_id = k.id AND t.value_id = p_value))
          AND (p_person IS NULL OR EXISTS (SELECT 1 FROM hr.kudos_recipients r WHERE r.kudos_id = k.id AND r.employee_id = p_person))
        ORDER BY k.created_at DESC LIMIT 100) x), '[]'::jsonb),
    'stats', (SELECT jsonb_build_object('kudos', count(DISTINCT k.id), 'recognised', count(DISTINCT r.employee_id), 'givers', count(DISTINCT k.given_by))
      FROM hr.kudos k LEFT JOIN hr.kudos_recipients r ON r.kudos_id = k.id
      WHERE k.tenant_id = p_tenant AND k.created_at >= v_ms AND k.created_at < v_me),
    'received', coalesce((SELECT jsonb_agg(z.j ORDER BY z.n DESC, z.name) FROM (
        SELECT jsonb_build_object('employee_id', e.id, 'name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')), 'job_title', e.job_title,
          'count', count(*), 'is_me', e.user_id IS NOT DISTINCT FROM auth.uid()) AS j, count(*) AS n, e.first_name || ' ' || coalesce(e.last_name, '') AS name
        FROM hr.kudos k JOIN hr.kudos_recipients r ON r.kudos_id = k.id JOIN hr.employees e ON e.id = r.employee_id
        WHERE k.tenant_id = p_tenant AND k.created_at >= v_ms AND k.created_at < v_me
        GROUP BY e.id ORDER BY count(*) DESC, 3 LIMIT 10) z), '[]'::jsonb),
    'given', coalesce((SELECT jsonb_agg(z.j ORDER BY z.n DESC, z.name) FROM (
        SELECT jsonb_build_object('user_id', k.given_by, 'name', hr.member_name(k.given_by), 'count', count(*), 'is_me', k.given_by = auth.uid()) AS j,
          count(*) AS n, hr.member_name(k.given_by) AS name
        FROM hr.kudos k WHERE k.tenant_id = p_tenant AND k.created_at >= v_ms AND k.created_at < v_me
        GROUP BY k.given_by ORDER BY count(*) DESC, 3 LIMIT 10) z), '[]'::jsonb),
    'employees', coalesce((SELECT jsonb_agg(jsonb_build_object('id', e.id, 'name', btrim(e.first_name || ' ' || coalesce(e.last_name, '')),
        'job_title', e.job_title, 'is_me', e.user_id IS NOT DISTINCT FROM auth.uid()) ORDER BY e.first_name, e.last_name)
      FROM hr.employees e WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)
        AND (e.start_date IS NULL OR e.start_date <= current_date + 30)), '[]'::jsonb));
END $$;

-- Give kudos. p_data: { recipients: [employee ids], values: [value ids], message, announce }
CREATE OR REPLACE FUNCTION hr.kudos_give(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE me hr.employees := hr.calendar_me(p_tenant, auth.uid()); v_msg text := btrim(coalesce(p_data->>'message', ''));
  v_people uuid[]; v_values uuid[]; v_id uuid; v_ann uuid; v_names text; v_vals text;
  v_announce boolean := coalesce((p_data->>'announce')::boolean, false);
BEGIN
  PERFORM hr.overtime_role(p_tenant);
  PERFORM access.check(p_tenant, false, true, 'You cannot give kudos');
  IF jsonb_typeof(p_data->'recipients') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Choose who the kudos is for'; END IF;
  SELECT coalesce(array_agg(DISTINCT x::uuid), '{}') INTO v_people FROM jsonb_array_elements_text(p_data->'recipients') x WHERE x <> '';
  IF cardinality(v_people) = 0 THEN RAISE EXCEPTION 'Choose who the kudos is for'; END IF;
  IF cardinality(v_people) > 10 THEN RAISE EXCEPTION 'Choose at most 10 people'; END IF;
  IF me.id IS NOT NULL AND me.id = ANY (v_people) THEN RAISE EXCEPTION 'You cannot give kudos to yourself'; END IF;
  IF (SELECT count(*) FROM hr.employees e WHERE e.id = ANY (v_people) AND e.tenant_id = p_tenant
      AND (e.end_date IS NULL OR e.end_date >= current_date)) <> cardinality(v_people) THEN
    RAISE EXCEPTION 'One of those people was not found or has left';
  END IF;
  IF jsonb_typeof(p_data->'values') = 'array' THEN
    SELECT coalesce(array_agg(DISTINCT x::uuid), '{}') INTO v_values FROM jsonb_array_elements_text(p_data->'values') x WHERE x <> '';
  ELSE v_values := '{}'; END IF;
  IF cardinality(v_values) > 3 THEN RAISE EXCEPTION 'Choose at most three values'; END IF;
  IF (SELECT count(*) FROM hr.kudos_values v WHERE v.id = ANY (v_values) AND v.tenant_id = p_tenant AND v.is_active) <> cardinality(v_values) THEN
    RAISE EXCEPTION 'One of those values is no longer in use';
  END IF;
  IF v_msg = '' THEN RAISE EXCEPTION 'Say what they did'; END IF;
  IF length(v_msg) > 1000 THEN RAISE EXCEPTION 'Keep the message under 1000 characters'; END IF;
  IF (SELECT count(*) FROM hr.kudos k WHERE k.tenant_id = p_tenant AND k.given_by = auth.uid() AND k.created_at > now() - interval '1 day') >= 20 THEN
    RAISE EXCEPTION 'You have given 20 kudos today. Try again tomorrow';
  END IF;
  IF v_announce AND NOT hr.is_manager(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can share kudos in announcements'; END IF;

  INSERT INTO hr.kudos (tenant_id, message, given_by) VALUES (p_tenant, v_msg, auth.uid()) RETURNING id INTO v_id;
  INSERT INTO hr.kudos_recipients (kudos_id, employee_id, tenant_id) SELECT v_id, x, p_tenant FROM unnest(v_people) x;
  INSERT INTO hr.kudos_tags (kudos_id, value_id, tenant_id) SELECT v_id, x, p_tenant FROM unnest(v_values) x;

  IF v_announce THEN
    SELECT string_agg(btrim(e.first_name || ' ' || coalesce(e.last_name, '')), ', ' ORDER BY e.first_name) INTO v_names
      FROM hr.employees e WHERE e.id = ANY (v_people);
    SELECT string_agg(v.name, ', ' ORDER BY v.position) INTO v_vals FROM hr.kudos_values v WHERE v.id = ANY (v_values);
    INSERT INTO hr.announcements (tenant_id, title, body, department_id, pinned, publish_at, require_ack, created_by)
      VALUES (p_tenant, left('Kudos for ' || v_names, 200),
        v_msg || coalesce(E'\n\nValues: ' || v_vals, '') || E'\n\nFrom ' || coalesce(hr.member_name(auth.uid()), 'a colleague'),
        NULL, false, now(), false, auth.uid())
      RETURNING id INTO v_ann;
    UPDATE hr.kudos SET announcement_id = v_ann WHERE id = v_id;
  END IF;
  RETURN jsonb_build_object('id', v_id, 'announced', v_ann IS NOT NULL);
END $$;

-- Applaud a kudos, or take the applause back
CREATE OR REPLACE FUNCTION hr.kudos_react(p_tenant uuid, p_kudos uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_on boolean;
BEGIN
  PERFORM hr.overtime_role(p_tenant);
  PERFORM access.check(p_tenant, false, true, 'You cannot react to kudos');
  IF NOT EXISTS (SELECT 1 FROM hr.kudos k WHERE k.id = p_kudos AND k.tenant_id = p_tenant) THEN RAISE EXCEPTION 'That kudos was not found'; END IF;
  DELETE FROM hr.kudos_reactions WHERE kudos_id = p_kudos AND user_id = auth.uid();
  v_on := NOT FOUND;
  IF v_on THEN INSERT INTO hr.kudos_reactions (kudos_id, user_id, tenant_id) VALUES (p_kudos, auth.uid(), p_tenant); END IF;
  RETURN jsonb_build_object('applauded', v_on, 'applause', (SELECT count(*) FROM hr.kudos_reactions x WHERE x.kudos_id = p_kudos));
END $$;

-- The giver or HR can delete a kudos. An announcement made from it goes too.
CREATE OR REPLACE FUNCTION hr.kudos_delete(p_tenant uuid, p_kudos uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE k hr.kudos;
BEGIN
  PERFORM access.check(p_tenant, false, true, 'You cannot delete kudos');
  SELECT * INTO k FROM hr.kudos WHERE id = p_kudos AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'That kudos was not found'; END IF;
  IF k.given_by IS DISTINCT FROM auth.uid() THEN
    PERFORM access.check(p_tenant, true, hr.overtime_role(p_tenant) = 'hr', 'Only the person who gave it, or HR, can delete a kudos');
  END IF;
  DELETE FROM hr.kudos WHERE id = k.id AND tenant_id = p_tenant;
  IF k.announcement_id IS NOT NULL THEN DELETE FROM hr.announcements WHERE id = k.announcement_id AND tenant_id = p_tenant; END IF;
  RETURN true;
END $$;

-- Add or change a company value (HR)
CREATE OR REPLACE FUNCTION hr.kudos_value_save(p_tenant uuid, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid := nullif(p_data->>'id', '')::uuid; v_name text := btrim(coalesce(p_data->>'name', ''));
  v_desc text := nullif(btrim(coalesce(p_data->>'description', '')), ''); v_color text := coalesce(nullif(p_data->>'color', ''), 'blue');
  v_pos int := nullif(p_data->>'position', '')::int; v_active boolean := coalesce((p_data->>'is_active')::boolean, true);
BEGIN
  PERFORM access.check(p_tenant, true, hr.overtime_role(p_tenant) = 'hr', 'Only owners, admins and HR managers can change the company values');
  IF v_name = '' THEN RAISE EXCEPTION 'Give the value a name'; END IF;
  IF length(v_name) > 60 THEN RAISE EXCEPTION 'Keep the name under 60 characters'; END IF;
  IF length(v_desc) > 300 THEN RAISE EXCEPTION 'Keep the description under 300 characters'; END IF;
  IF v_color NOT IN ('blue', 'green', 'amber', 'purple', 'red', 'teal') THEN RAISE EXCEPTION 'Choose a colour'; END IF;
  IF EXISTS (SELECT 1 FROM hr.kudos_values v WHERE v.tenant_id = p_tenant AND lower(v.name) = lower(v_name) AND v.id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'There is already a value called %', v_name;
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO hr.kudos_values (tenant_id, name, description, color, position, is_active)
      VALUES (p_tenant, v_name, v_desc, v_color,
        coalesce(v_pos, (SELECT coalesce(max(v.position), 0) + 1 FROM hr.kudos_values v WHERE v.tenant_id = p_tenant)), v_active)
      RETURNING id INTO v_id;
  ELSE
    UPDATE hr.kudos_values SET name = v_name, description = v_desc, color = v_color, position = coalesce(v_pos, position), is_active = v_active
      WHERE id = v_id AND tenant_id = p_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'That value was not found'; END IF;
  END IF;
  RETURN jsonb_build_object('id', v_id);
END $$;

-- Delete a value. One already used on kudos is retired instead, so past kudos keep their tags.
CREATE OR REPLACE FUNCTION hr.kudos_value_delete(p_tenant uuid, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, true, hr.overtime_role(p_tenant) = 'hr', 'Only owners, admins and HR managers can change the company values');
  IF NOT EXISTS (SELECT 1 FROM hr.kudos_values v WHERE v.id = p_id AND v.tenant_id = p_tenant) THEN RAISE EXCEPTION 'That value was not found'; END IF;
  IF EXISTS (SELECT 1 FROM hr.kudos_tags t WHERE t.value_id = p_id) THEN
    UPDATE hr.kudos_values SET is_active = false WHERE id = p_id AND tenant_id = p_tenant;
    RETURN jsonb_build_object('retired', true);
  END IF;
  DELETE FROM hr.kudos_values WHERE id = p_id AND tenant_id = p_tenant;
  RETURN jsonb_build_object('deleted', true);
END $$;

-- ============================================================ grants
REVOKE ALL ON FUNCTION hr.personal_fields(), hr.personal_json(uuid), hr.personal_contacts_json(uuid), hr.personal_clean(jsonb),
  hr.personal_clean_contacts(jsonb), hr.personal_apply(uuid, uuid, jsonb, jsonb), hr.personal_access(uuid, uuid),
  hr.personal_change_json(hr.personal_changes), hr.personal_history(uuid), hr.personal_record(uuid),
  hr.personal_birthday_sync(), hr.calendar_birthday_from_dob(), hr.people_suppress(jsonb, int),
  hr.kudos_seed(uuid), hr.kudos_json(hr.kudos, boolean)
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION hr.personal_overview(uuid), hr.personal_get(uuid, uuid), hr.personal_request(uuid, jsonb),
  hr.personal_withdraw(uuid, uuid), hr.personal_decide(uuid, uuid, boolean, text), hr.personal_save(uuid, uuid, jsonb),
  hr.personal_erase(uuid, uuid), hr.people_report(uuid, int),
  hr.kudos_overview(uuid, date, uuid, uuid), hr.kudos_give(uuid, jsonb), hr.kudos_react(uuid, uuid), hr.kudos_delete(uuid, uuid),
  hr.kudos_value_save(uuid, jsonb), hr.kudos_value_delete(uuid, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION hr.personal_overview(uuid), hr.personal_get(uuid, uuid), hr.personal_request(uuid, jsonb),
  hr.personal_withdraw(uuid, uuid), hr.personal_decide(uuid, uuid, boolean, text), hr.personal_save(uuid, uuid, jsonb),
  hr.personal_erase(uuid, uuid), hr.people_report(uuid, int),
  hr.kudos_overview(uuid, date, uuid, uuid), hr.kudos_give(uuid, jsonb), hr.kudos_react(uuid, uuid), hr.kudos_delete(uuid, uuid),
  hr.kudos_value_save(uuid, jsonb), hr.kudos_value_delete(uuid, uuid)
  TO authenticated;
