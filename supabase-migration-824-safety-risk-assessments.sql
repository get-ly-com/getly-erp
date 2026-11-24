-- 824: Health and safety risk assessments in Governance (/saas/governance/safety)
-- The HSE five steps and ISO 45001 6.1.2: find the hazards, decide who might be harmed and how, evaluate the risk and
-- decide on controls, record the findings, and review.
-- * Assessment: title, type (general workplace, task or activity, manual handling, hazardous substances (COSHH),
--   display screen equipment (DSE), fire, lone working, new or expectant mother, young person, other), location,
--   department, assessor, date, who might be harmed (employees, contractors, visitors, public, vulnerable people),
--   status (draft, active, under review, archived), review every N months (12 by default) and the next review date,
--   approval by a manager, an optional link to a risk in the risk register and to incidents in the incident log.
-- * COSHH fields for hazardous substances: substance, safety data sheet link, exposure routes, PPE and storage.
-- * Hazards: the hazard, how someone could be harmed, who, existing controls, likelihood x severity (1 to 5 each)
--   before and after controls, scored and banded the same way as the risk register (low 1-4, medium 5-9, high 10-14,
--   critical 15-25).
-- * Further actions per hazard: title, owner, due date, status (open, in progress, done).
-- * Readers: the staff who must read it. Each approval bumps the version, so after a change staff read it again.
--   A reader acknowledges with a timestamp.
-- * Starter templates for the common types (office DSE, office, manual handling, COSHH cleaning, fire, lone working,
--   new or expectant mother, young person). Loading one makes a draft that can be edited like any other.
-- Gates: owners, admins and anyone the Access Brain gives governance.manage manage everything (accounting.require_manager).
-- Members only see the active assessments they are asked to read, plus any where they are the assessor, and can
-- acknowledge them.

-- ============================================================ tables
CREATE TABLE grc.safety_assessments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  ref INT NOT NULL,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  kind TEXT NOT NULL DEFAULT 'general' CHECK (kind IN ('general', 'task', 'manual_handling', 'coshh', 'dse', 'fire',
    'lone_working', 'new_mother', 'young_person', 'other')),
  description TEXT NOT NULL DEFAULT '' CHECK (length(description) <= 4000),
  location TEXT NOT NULL DEFAULT '' CHECK (length(location) <= 200),
  department TEXT NOT NULL DEFAULT '' CHECK (length(department) <= 200),
  assessor_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  assessed_on DATE NOT NULL DEFAULT current_date,
  who_at_risk TEXT[] NOT NULL DEFAULT ARRAY['employees']::TEXT[]
    CHECK (who_at_risk <@ ARRAY['employees', 'contractors', 'visitors', 'public', 'vulnerable']::TEXT[]),
  who_note TEXT NOT NULL DEFAULT '' CHECK (length(who_note) <= 1000),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'active', 'under_review', 'archived')),
  review_months SMALLINT NOT NULL DEFAULT 12 CHECK (review_months IN (1, 3, 6, 12, 24)),
  next_review_on DATE NOT NULL,
  last_reviewed_on DATE,
  last_reviewed_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  last_review_note TEXT NOT NULL DEFAULT '' CHECK (length(last_review_note) <= 2000),
  approved_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  approved_at TIMESTAMPTZ,
  version INT NOT NULL DEFAULT 0,
  risk_id UUID REFERENCES grc.risks(id) ON DELETE SET NULL,
  -- COSHH, used when kind = 'coshh'
  substance TEXT NOT NULL DEFAULT '' CHECK (length(substance) <= 300),
  sds_url TEXT NOT NULL DEFAULT '' CHECK (length(sds_url) <= 1000),
  exposure_routes TEXT[] NOT NULL DEFAULT '{}'::TEXT[]
    CHECK (exposure_routes <@ ARRAY['inhalation', 'skin', 'eyes', 'ingestion', 'injection']::TEXT[]),
  ppe TEXT NOT NULL DEFAULT '' CHECK (length(ppe) <= 1000),
  storage TEXT NOT NULL DEFAULT '' CHECK (length(storage) <= 1000),
  template_key TEXT CHECK (template_key IS NULL OR length(template_key) <= 60),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, ref)
);
CREATE INDEX safety_assessments_tenant ON grc.safety_assessments (tenant_id, status, next_review_on);
CREATE INDEX safety_assessments_people ON grc.safety_assessments (assessor_id);
CREATE INDEX safety_assessments_approved_by ON grc.safety_assessments (approved_by);
CREATE INDEX safety_assessments_reviewed_by ON grc.safety_assessments (last_reviewed_by);
CREATE INDEX safety_assessments_created_by ON grc.safety_assessments (created_by);
CREATE INDEX safety_assessments_risk ON grc.safety_assessments (risk_id);

CREATE TABLE grc.safety_hazards (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  assessment_id UUID NOT NULL REFERENCES grc.safety_assessments(id) ON DELETE CASCADE,
  position INT NOT NULL DEFAULT 0,
  hazard TEXT NOT NULL CHECK (length(btrim(hazard)) BETWEEN 1 AND 300),
  harm TEXT NOT NULL DEFAULT '' CHECK (length(harm) <= 2000),
  who TEXT NOT NULL DEFAULT '' CHECK (length(who) <= 300),
  existing_controls TEXT NOT NULL DEFAULT '' CHECK (length(existing_controls) <= 4000),
  before_likelihood SMALLINT NOT NULL CHECK (before_likelihood BETWEEN 1 AND 5),
  before_severity SMALLINT NOT NULL CHECK (before_severity BETWEEN 1 AND 5),
  after_likelihood SMALLINT NOT NULL CHECK (after_likelihood BETWEEN 1 AND 5),
  after_severity SMALLINT NOT NULL CHECK (after_severity BETWEEN 1 AND 5),
  before_score SMALLINT GENERATED ALWAYS AS (before_likelihood * before_severity) STORED,
  after_score SMALLINT GENERATED ALWAYS AS (after_likelihood * after_severity) STORED,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (after_likelihood * after_severity <= before_likelihood * before_severity)
);
CREATE INDEX safety_hazards_assessment ON grc.safety_hazards (assessment_id, position);
CREATE INDEX safety_hazards_tenant ON grc.safety_hazards (tenant_id, after_score);
CREATE INDEX safety_hazards_created_by ON grc.safety_hazards (created_by);

CREATE TABLE grc.safety_actions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  assessment_id UUID NOT NULL REFERENCES grc.safety_assessments(id) ON DELETE CASCADE,
  hazard_id UUID NOT NULL REFERENCES grc.safety_hazards(id) ON DELETE CASCADE,
  title TEXT NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 300),
  note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 2000),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  due_on DATE,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'in_progress', 'done')),
  done_at TIMESTAMPTZ,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX safety_actions_hazard ON grc.safety_actions (hazard_id);
CREATE INDEX safety_actions_assessment ON grc.safety_actions (assessment_id);
CREATE INDEX safety_actions_tenant ON grc.safety_actions (tenant_id, status, due_on);
CREATE INDEX safety_actions_owner ON grc.safety_actions (owner_id);
CREATE INDEX safety_actions_created_by ON grc.safety_actions (created_by);

CREATE TABLE grc.safety_readers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  assessment_id UUID NOT NULL REFERENCES grc.safety_assessments(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  assigned_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  assigned_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  acknowledged_at TIMESTAMPTZ,
  acknowledged_version INT,
  UNIQUE (assessment_id, user_id)
);
CREATE INDEX safety_readers_user ON grc.safety_readers (tenant_id, user_id);
CREATE INDEX safety_readers_user_fk ON grc.safety_readers (user_id);
CREATE INDEX safety_readers_assigned_by ON grc.safety_readers (assigned_by);

CREATE TABLE grc.safety_incident_links (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  assessment_id UUID NOT NULL REFERENCES grc.safety_assessments(id) ON DELETE CASCADE,
  incident_id UUID NOT NULL REFERENCES grc.incidents(id) ON DELETE CASCADE,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (assessment_id, incident_id)
);
CREATE INDEX safety_incident_links_incident ON grc.safety_incident_links (incident_id);
CREATE INDEX safety_incident_links_tenant ON grc.safety_incident_links (tenant_id);
CREATE INDEX safety_incident_links_created_by ON grc.safety_incident_links (created_by);

-- ============================================================ who manages
-- Owners, admins, or anyone the Access Brain allows governance.manage (and never someone it denies)
CREATE FUNCTION grc.safety_manager(p_tenant UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid())
    AND access.gate(p_tenant, 'governance.manage') <> 'deny'
    AND (grc.is_manager(p_tenant) OR access.gate(p_tenant, 'governance.manage') = 'allow');
$$;

-- An assessment a person may read: managers read all; members read active ones assigned to them, or ones they assess
CREATE FUNCTION grc.safety_can_read(p_tenant UUID, p_assessment UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT grc.safety_manager(p_tenant) OR EXISTS (
    SELECT 1 FROM grc.safety_assessments a WHERE a.id = p_assessment AND a.tenant_id = p_tenant
      AND (a.assessor_id = auth.uid() OR (a.status = 'active' AND EXISTS (
        SELECT 1 FROM grc.safety_readers r WHERE r.assessment_id = a.id AND r.user_id = auth.uid()))));
$$;

-- ============================================================ row level security
-- Reads go through the RPCs below. Direct selects: managers see the tenant's rows, members see what they may read.
ALTER TABLE grc.safety_assessments ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON grc.safety_assessments FOR SELECT TO authenticated USING (grc.safety_can_read(tenant_id, id));
ALTER TABLE grc.safety_hazards ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON grc.safety_hazards FOR SELECT TO authenticated USING (grc.safety_can_read(tenant_id, assessment_id));
ALTER TABLE grc.safety_actions ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON grc.safety_actions FOR SELECT TO authenticated USING (grc.safety_can_read(tenant_id, assessment_id));
ALTER TABLE grc.safety_readers ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON grc.safety_readers FOR SELECT TO authenticated
  USING (user_id = (select auth.uid()) OR grc.safety_manager(tenant_id));
ALTER TABLE grc.safety_incident_links ENABLE ROW LEVEL SECURITY;
CREATE POLICY managers_only ON grc.safety_incident_links FOR SELECT TO authenticated USING (grc.safety_manager(tenant_id));
DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['safety_assessments', 'safety_hazards', 'safety_actions', 'safety_readers', 'safety_incident_links'] LOOP
    EXECUTE format('REVOKE ALL ON grc.%I FROM PUBLIC, anon', t);
    EXECUTE format('GRANT SELECT ON grc.%I TO authenticated', t);
    EXECUTE format('CREATE TRIGGER audit_changes AFTER INSERT OR UPDATE OR DELETE ON grc.%I FOR EACH ROW EXECUTE FUNCTION accounting.audit_row()', t);
  END LOOP;
END;
$$;

-- ============================================================ starter templates
-- Each hazard: hazard, harm, who, controls, before likelihood (bl), before severity (bs), after (al, as)
CREATE FUNCTION grc.safety_templates()
RETURNS JSONB
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT '[
  {"key": "office_dse", "kind": "dse", "label": "Office workstation (DSE)", "title": "Display screen equipment, office workstations",
   "description": "Staff who use a computer for an hour or more at a time, at a desk in the office or at home.",
   "who": ["employees"], "hazards": [
    {"hazard": "Poor posture at the workstation", "harm": "Back, neck and shoulder pain, and aches in the wrists and arms from a chair, desk or screen set at the wrong height.", "who": "Everyone who uses a computer", "controls": "Adjustable chairs. Workstation self-check when someone starts and when they move desk. Footrests on request.", "bl": 4, "bs": 2, "al": 2, "as": 2},
    {"hazard": "Eye strain from screen work", "harm": "Tired or sore eyes and headaches from long spells looking at a screen, glare or poor lighting.", "who": "Everyone who uses a computer", "controls": "Screens set away from windows, with brightness adjusted. Free eye tests for screen users, with glasses paid for if needed for screen work.", "bl": 3, "bs": 2, "al": 2, "as": 2},
    {"hazard": "Long spells without a break", "harm": "Fatigue, stiffness and stress from working at the screen for hours without changing activity.", "who": "Everyone who uses a computer", "controls": "Staff told to take short, frequent breaks or change task, for example 5 to 10 minutes every hour.", "bl": 4, "bs": 2, "al": 2, "as": 2},
    {"hazard": "Laptops used without a stand", "harm": "Neck and back strain from looking down at a laptop screen for long periods.", "who": "Staff who work on laptops", "controls": "Laptop stands, separate keyboards and mice issued on request.", "bl": 3, "bs": 2, "al": 2, "as": 2},
    {"hazard": "Trailing cables at the desk", "harm": "Trips and falls, causing bruises, sprains or fractures.", "who": "Staff and visitors", "controls": "Cable tidies under desks. Cables not run across walkways.", "bl": 2, "bs": 3, "al": 1, "as": 3}
   ]},
  {"key": "office_general", "kind": "general", "label": "Office (general workplace)", "title": "General office workplace",
   "description": "Day to day work in the office: walkways, kitchen, electrical equipment and workload.",
   "who": ["employees", "contractors", "visitors"], "hazards": [
    {"hazard": "Slips and trips", "harm": "Sprains, fractures or head injuries from wet floors, loose carpet, boxes or cables in walkways.", "who": "Staff, cleaners and visitors", "controls": "Good housekeeping. Spills cleaned up straight away. Wet floor signs used by cleaners. Damaged flooring reported and fixed.", "bl": 3, "bs": 3, "al": 2, "as": 3},
    {"hazard": "Electrical equipment", "harm": "Electric shock or burns from faulty plugs, cables or equipment, and fire.", "who": "Staff", "controls": "Staff check equipment before use and report damage. Portable appliances inspected. No overloaded sockets.", "bl": 2, "bs": 4, "al": 1, "as": 4},
    {"hazard": "Hot drinks and the kitchen", "harm": "Scalds from kettles, hot water taps and hot drinks.", "who": "Staff and visitors", "controls": "Kettles and hot water taps kept away from the edge of worktops. Kitchen kept tidy.", "bl": 2, "bs": 2, "al": 1, "as": 2},
    {"hazard": "Work related stress", "harm": "Anxiety, poor sleep and illness from high workload, long hours or poor support.", "who": "Staff", "controls": "Regular one to ones. Workload discussed in team meetings. Employee assistance line available.", "bl": 3, "bs": 3, "al": 2, "as": 3},
    {"hazard": "Storage at height", "harm": "Injuries from items falling from shelves, or from climbing on chairs to reach them.", "who": "Staff", "controls": "Heavy items stored low. Step stool provided. Staff told not to stand on chairs.", "bl": 2, "bs": 3, "al": 1, "as": 3}
   ]},
  {"key": "manual_handling", "kind": "manual_handling", "label": "Manual handling", "title": "Manual handling of deliveries and stock",
   "description": "Lifting, carrying, pushing and pulling boxes, deliveries and stock.",
   "who": ["employees", "contractors"], "hazards": [
    {"hazard": "Lifting heavy or awkward loads", "harm": "Back injuries, muscle strains and hernias.", "who": "Staff who handle deliveries and stock", "controls": "Manual handling training. Heavy items split into smaller loads or lifted by two people. Loads labelled with their weight.", "bl": 4, "bs": 3, "al": 2, "as": 3},
    {"hazard": "Repeated lifting and twisting", "harm": "Back, shoulder and upper limb disorders built up over time.", "who": "Warehouse and stock staff", "controls": "Work laid out to avoid twisting. Task rotation. Regular breaks.", "bl": 3, "bs": 3, "al": 2, "as": 3},
    {"hazard": "Carrying loads on stairs", "harm": "Falls and strains from carrying loads that block the view of the steps.", "who": "Staff", "controls": "Lift used where there is one. Loads kept small enough to see over. One hand free for the handrail.", "bl": 3, "bs": 4, "al": 2, "as": 3},
    {"hazard": "Pushing and pulling trolleys", "harm": "Strains and trapped fingers or feet.", "who": "Staff", "controls": "Trolleys with working wheels and brakes. Faulty trolleys taken out of use. Routes kept clear and level.", "bl": 3, "bs": 2, "al": 2, "as": 2}
   ]},
  {"key": "coshh_cleaning", "kind": "coshh", "label": "Cleaning chemicals (COSHH)", "title": "Hazardous substances, cleaning chemicals",
   "description": "Use and storage of cleaning products such as bleach, descaler and disinfectant.",
   "who": ["employees", "contractors"], "substance": "Cleaning chemicals: bleach (sodium hypochlorite), descaler, disinfectant",
   "routes": ["skin", "eyes", "inhalation"], "ppe": "Chemical resistant gloves. Safety glasses or goggles when decanting or using sprays.",
   "storage": "In the original labelled containers, in a locked cupboard, away from food and from acids. Safety data sheets kept with the products.",
   "hazards": [
    {"hazard": "Skin contact with cleaning products", "harm": "Irritation, dermatitis or chemical burns.", "who": "Cleaners and staff who clean", "controls": "Gloves provided and worn. Products used at the strength on the label. Hands washed after use.", "bl": 3, "bs": 3, "al": 2, "as": 2},
    {"hazard": "Splashes to the eyes", "harm": "Eye irritation or serious eye damage.", "who": "Cleaners", "controls": "Eye protection worn when decanting. Eye wash available. Pump dispensers instead of pouring.", "bl": 2, "bs": 4, "al": 1, "as": 4},
    {"hazard": "Breathing in fumes or spray", "harm": "Coughing, breathing problems and asthma.", "who": "Cleaners and people nearby", "controls": "Rooms ventilated while cleaning. Sprays kept to a minimum.", "bl": 3, "bs": 3, "al": 2, "as": 2},
    {"hazard": "Mixing products", "harm": "Toxic gas, for example chlorine from bleach mixed with acid descaler.", "who": "Cleaners and people nearby", "controls": "Staff trained never to mix products. Bleach and acids stored apart.", "bl": 2, "bs": 5, "al": 1, "as": 5},
    {"hazard": "Products in unlabelled containers", "harm": "Someone uses or swallows the wrong product.", "who": "Staff and visitors", "controls": "Products kept in their original labelled containers only.", "bl": 2, "bs": 4, "al": 1, "as": 4}
   ]},
  {"key": "fire_premises", "kind": "fire", "label": "Fire, premises", "title": "Fire risk assessment, premises",
   "description": "Sources of ignition and fuel, escape routes, alarms and evacuation of the premises.",
   "who": ["employees", "contractors", "visitors", "public", "vulnerable"], "hazards": [
    {"hazard": "Electrical faults and overloaded sockets", "harm": "Fire, smoke inhalation, burns and death.", "who": "Everyone in the building", "controls": "Fixed wiring tested every 5 years. Portable appliances inspected. No daisy chained extension leads.", "bl": 2, "bs": 5, "al": 1, "as": 5},
    {"hazard": "Blocked escape routes and fire doors", "harm": "People can''t get out quickly in a fire.", "who": "Everyone in the building", "controls": "Escape routes kept clear. Fire doors kept shut and checked weekly. Exit signs and emergency lighting tested monthly.", "bl": 3, "bs": 5, "al": 1, "as": 5},
    {"hazard": "Alarm not heard or people unsure what to do", "harm": "Delayed evacuation, injury or death.", "who": "Staff and visitors", "controls": "Fire alarm tested weekly. Fire drill at least once a year. Fire wardens named for each floor. Visitors briefed at sign in.", "bl": 2, "bs": 5, "al": 1, "as": 5},
    {"hazard": "Waste and combustible storage", "harm": "Fuel for a fire to start or spread.", "who": "Everyone in the building", "controls": "Waste removed daily. Bins kept away from the building. Flammable products stored in a metal cabinet.", "bl": 3, "bs": 4, "al": 2, "as": 3},
    {"hazard": "People who need help to evacuate", "harm": "Someone with a disability or injury is left behind.", "who": "Staff and visitors with reduced mobility", "controls": "Personal emergency evacuation plans for those who need them. Refuge points and evacuation chairs, with trained staff.", "bl": 2, "bs": 5, "al": 1, "as": 4}
   ]},
  {"key": "lone_working", "kind": "lone_working", "label": "Lone working", "title": "Lone working",
   "description": "Staff who work alone: out of hours in the building, visiting clients, or travelling on their own.",
   "who": ["employees"], "hazards": [
    {"hazard": "No one knows where the person is", "harm": "Help is delayed after an accident or illness.", "who": "Lone workers", "controls": "Shared diary of visits. Check in and check out with a named colleague.", "bl": 3, "bs": 4, "al": 2, "as": 3},
    {"hazard": "Sudden illness or injury while alone", "harm": "Serious harm made worse because no one can help.", "who": "Lone workers", "controls": "Mobile phone carried and charged. Lone worker app or alarm. First aid kit in the vehicle.", "bl": 2, "bs": 4, "al": 2, "as": 3},
    {"hazard": "Violence or aggression from members of the public", "harm": "Physical injury and distress.", "who": "Lone workers who meet the public", "controls": "Conflict training. Visits to known high risk addresses made in pairs. Permission to leave any situation that feels unsafe.", "bl": 2, "bs": 4, "al": 1, "as": 4},
    {"hazard": "Driving alone for work", "harm": "Road traffic accidents and fatigue.", "who": "Staff who drive for work", "controls": "Licence and insurance checks. Journeys planned with breaks every 2 hours. No phone use while driving.", "bl": 3, "bs": 4, "al": 2, "as": 4}
   ]},
  {"key": "new_mother", "kind": "new_mother", "label": "New or expectant mother", "title": "New or expectant mother",
   "description": "Individual assessment for an employee who is pregnant, has given birth in the last 6 months or is breastfeeding. Review it as the pregnancy goes on.",
   "who": ["employees"], "hazards": [
    {"hazard": "Lifting and carrying", "harm": "Strain injuries, made more likely by hormonal changes and posture.", "who": "The employee", "controls": "No heavy lifting. Duties adjusted as the pregnancy goes on.", "bl": 3, "bs": 3, "al": 1, "as": 3},
    {"hazard": "Standing or sitting for long periods", "harm": "Dizziness, fainting, back pain and poor circulation.", "who": "The employee", "controls": "Seat available. Freedom to change position and take extra breaks.", "bl": 3, "bs": 2, "al": 2, "as": 2},
    {"hazard": "Fatigue and long hours", "harm": "Tiredness and stress that affect health.", "who": "The employee", "controls": "Hours and shift patterns reviewed. Time off for antenatal appointments.", "bl": 3, "bs": 3, "al": 2, "as": 2},
    {"hazard": "Exposure to hazardous substances", "harm": "Harm to the employee or the unborn or breastfed child.", "who": "The employee and her child", "controls": "Check the COSHH assessments. Remove her from any work with substances that carry a pregnancy warning.", "bl": 2, "bs": 5, "al": 1, "as": 5},
    {"hazard": "Nowhere to rest or express milk", "harm": "Discomfort and health problems.", "who": "The employee", "controls": "Private room with somewhere to lie down. Fridge for storing milk.", "bl": 3, "bs": 2, "al": 1, "as": 2}
   ]},
  {"key": "young_person", "kind": "young_person", "label": "Young person", "title": "Young person at work",
   "description": "Assessment for a worker under 18, including work experience students and apprentices.",
   "who": ["employees", "vulnerable"], "hazards": [
    {"hazard": "Lack of experience and awareness of risk", "harm": "Injury from not knowing what is dangerous or how to do the task safely.", "who": "The young person", "controls": "Induction and training before starting. A named supervisor. Tasks introduced one at a time.", "bl": 3, "bs": 3, "al": 2, "as": 3},
    {"hazard": "Machinery and equipment", "harm": "Cuts, crush injuries and amputations.", "who": "The young person", "controls": "Not allowed to use dangerous machinery. Only equipment they have been trained on, under supervision.", "bl": 2, "bs": 5, "al": 1, "as": 4},
    {"hazard": "Hazardous substances", "harm": "Burns, poisoning or breathing problems.", "who": "The young person", "controls": "No work with substances that are toxic, cause cancer or harm reproduction.", "bl": 2, "bs": 4, "al": 1, "as": 4},
    {"hazard": "Long hours and night work", "harm": "Fatigue, mistakes and accidents.", "who": "The young person", "controls": "Working time limits for under 18s followed. Rest breaks of at least 30 minutes after 4.5 hours. No night work.", "bl": 3, "bs": 3, "al": 1, "as": 3}
   ]}
  ]'::jsonb;
$$;

-- ============================================================ helpers
CREATE FUNCTION grc.safety_text_array(p JSONB, p_allowed TEXT[], p_what TEXT)
RETURNS TEXT[]
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $$
DECLARE
  v TEXT[];
BEGIN
  IF p IS NULL OR jsonb_typeof(p) = 'null' THEN RETURN '{}'::TEXT[]; END IF;
  IF jsonb_typeof(p) <> 'array' THEN RAISE EXCEPTION 'Choose %', p_what; END IF;
  SELECT coalesce(array_agg(DISTINCT x), '{}'::TEXT[]) INTO v FROM jsonb_array_elements_text(p) x;
  IF NOT v <@ p_allowed THEN RAISE EXCEPTION 'Choose %', p_what; END IF;
  RETURN v;
END;
$$;

-- ============================================================ list
CREATE FUNCTION grc.safety_register(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_mgr BOOLEAN;
  v_me UUID := auth.uid();
BEGIN
  PERFORM grc.must_read(p_tenant);
  IF access.gate(p_tenant, 'governance.view') = 'deny' THEN
    RAISE EXCEPTION '%', access.deny_message(p_tenant, 'governance.view') USING ERRCODE = '42501';
  END IF;
  v_mgr := grc.safety_manager(p_tenant);
  RETURN json_build_object(
    'assessments', coalesce((
      SELECT json_agg(json_build_object(
        'id', a.id, 'ref', a.ref, 'title', a.title, 'kind', a.kind, 'description', a.description, 'location', a.location,
        'department', a.department, 'assessor_id', a.assessor_id, 'assessor', grc.person_name(a.assessor_id),
        'assessed_on', a.assessed_on, 'who_at_risk', to_json(a.who_at_risk), 'who_note', a.who_note, 'status', a.status,
        'review_months', a.review_months, 'next_review_on', a.next_review_on, 'last_reviewed_on', a.last_reviewed_on,
        'last_reviewed_by', grc.person_name(a.last_reviewed_by), 'last_review_note', a.last_review_note,
        'approved_by', grc.person_name(a.approved_by), 'approved_at', a.approved_at, 'version', a.version,
        'risk_id', a.risk_id,
        'risk', (SELECT json_build_object('id', r.id, 'ref', r.ref, 'title', r.title) FROM grc.risks r WHERE r.id = a.risk_id),
        'substance', a.substance, 'sds_url', a.sds_url, 'exposure_routes', to_json(a.exposure_routes), 'ppe', a.ppe, 'storage', a.storage,
        'template_key', a.template_key, 'updated_at', a.updated_at,
        'hazards', coalesce((
          SELECT json_agg(json_build_object(
            'id', h.id, 'position', h.position, 'hazard', h.hazard, 'harm', h.harm, 'who', h.who, 'existing_controls', h.existing_controls,
            'before_likelihood', h.before_likelihood, 'before_severity', h.before_severity, 'before_score', h.before_score,
            'before_band', grc.risk_band(h.before_score),
            'after_likelihood', h.after_likelihood, 'after_severity', h.after_severity, 'after_score', h.after_score,
            'after_band', grc.risk_band(h.after_score),
            'actions', coalesce((
              SELECT json_agg(json_build_object('id', x.id, 'title', x.title, 'note', x.note, 'owner_id', x.owner_id,
                'owner', grc.person_name(x.owner_id), 'due_on', x.due_on, 'status', x.status, 'done_at', x.done_at)
                ORDER BY x.status = 'done', x.due_on NULLS LAST, x.created_at)
              FROM grc.safety_actions x WHERE x.hazard_id = h.id), '[]'::json))
            ORDER BY h.position, h.created_at)
          FROM grc.safety_hazards h WHERE h.assessment_id = a.id), '[]'::json),
        'readers', CASE WHEN v_mgr THEN coalesce((
          SELECT json_agg(json_build_object('id', rd.id, 'user_id', rd.user_id, 'name', grc.person_name(rd.user_id),
            'assigned_at', rd.assigned_at, 'acknowledged_at', rd.acknowledged_at, 'acknowledged_version', rd.acknowledged_version,
            'current', rd.acknowledged_version IS NOT DISTINCT FROM a.version AND rd.acknowledged_at IS NOT NULL)
            ORDER BY grc.person_name(rd.user_id))
          FROM grc.safety_readers rd WHERE rd.assessment_id = a.id), '[]'::json) ELSE '[]'::json END,
        'incidents', CASE WHEN v_mgr THEN coalesce((
          SELECT json_agg(json_build_object('link_id', l.id, 'id', i.id, 'code', 'INC-' || lpad(i.ref::text, 4, '0'),
            'title', i.title, 'status', i.status) ORDER BY i.ref DESC)
          FROM grc.safety_incident_links l JOIN grc.incidents i ON i.id = l.incident_id WHERE l.assessment_id = a.id), '[]'::json)
          ELSE '[]'::json END,
        'me', (SELECT json_build_object('reader', true, 'acknowledged_at', rd.acknowledged_at,
            'current', rd.acknowledged_at IS NOT NULL AND rd.acknowledged_version IS NOT DISTINCT FROM a.version)
          FROM grc.safety_readers rd WHERE rd.assessment_id = a.id AND rd.user_id = v_me))
        ORDER BY a.status = 'archived', a.status = 'draft', a.next_review_on, a.ref)
      FROM grc.safety_assessments a
      WHERE a.tenant_id = p_tenant AND (v_mgr OR a.assessor_id = v_me OR (a.status = 'active' AND EXISTS (
        SELECT 1 FROM grc.safety_readers rd WHERE rd.assessment_id = a.id AND rd.user_id = v_me)))), '[]'::json),
    'stats', CASE WHEN v_mgr THEN json_build_object(
      'active', (SELECT count(*) FROM grc.safety_assessments a WHERE a.tenant_id = p_tenant AND a.status = 'active'),
      'drafts', (SELECT count(*) FROM grc.safety_assessments a WHERE a.tenant_id = p_tenant AND a.status = 'draft'),
      'overdue', (SELECT count(*) FROM grc.safety_assessments a WHERE a.tenant_id = p_tenant
        AND a.status IN ('active', 'under_review') AND a.next_review_on < current_date),
      'high_residual', (SELECT count(*) FROM grc.safety_hazards h JOIN grc.safety_assessments a ON a.id = h.assessment_id
        WHERE h.tenant_id = p_tenant AND a.status <> 'archived' AND h.after_score >= 10),
      'open_actions', (SELECT count(*) FROM grc.safety_actions x JOIN grc.safety_assessments a ON a.id = x.assessment_id
        WHERE x.tenant_id = p_tenant AND a.status <> 'archived' AND x.status <> 'done'),
      'late_actions', (SELECT count(*) FROM grc.safety_actions x JOIN grc.safety_assessments a ON a.id = x.assessment_id
        WHERE x.tenant_id = p_tenant AND a.status <> 'archived' AND x.status <> 'done' AND x.due_on < current_date),
      'acks_outstanding', (SELECT count(*) FROM grc.safety_readers rd JOIN grc.safety_assessments a ON a.id = rd.assessment_id
        WHERE rd.tenant_id = p_tenant AND a.status = 'active'
          AND (rd.acknowledged_at IS NULL OR rd.acknowledged_version IS DISTINCT FROM a.version)),
      'readers', (SELECT count(*) FROM grc.safety_readers rd JOIN grc.safety_assessments a ON a.id = rd.assessment_id
        WHERE rd.tenant_id = p_tenant AND a.status = 'active')) END,
    'templates', (SELECT json_agg(json_build_object('key', t->>'key', 'kind', t->>'kind', 'label', t->>'label', 'title', t->>'title',
        'hazards', jsonb_array_length(t->'hazards'))) FROM jsonb_array_elements(grc.safety_templates()) t),
    'risks', CASE WHEN v_mgr THEN coalesce((SELECT json_agg(json_build_object('id', r.id, 'ref', r.ref, 'title', r.title, 'status', r.status)
        ORDER BY r.status = 'closed', r.ref) FROM grc.risks r WHERE r.tenant_id = p_tenant), '[]'::json) ELSE '[]'::json END,
    'incidents', CASE WHEN v_mgr THEN coalesce((SELECT json_agg(json_build_object('id', i.id, 'code', 'INC-' || lpad(i.ref::text, 4, '0'),
        'title', i.title, 'status', i.status) ORDER BY i.ref DESC) FROM grc.incidents i WHERE i.tenant_id = p_tenant), '[]'::json)
        ELSE '[]'::json END,
    'company', (SELECT t.name FROM public.tenants t WHERE t.id = p_tenant),
    'people', grc.people(p_tenant),
    'can_manage', v_mgr);
END;
$$;

-- ============================================================ save an assessment
CREATE FUNCTION grc.save_safety_assessment(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_kind TEXT := coalesce(nullif(p_data->>'kind', ''), 'general');
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'draft');
  v_assessor UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'assessor_id'));
  v_on DATE := coalesce(grc.date_or_null(p_data->>'assessed_on'), current_date);
  v_next DATE := grc.date_or_null(p_data->>'next_review_on');
  v_risk UUID := grc.uuid_or_null(p_data->>'risk_id');
  v_who TEXT[] := grc.safety_text_array(p_data->'who_at_risk', ARRAY['employees', 'contractors', 'visitors', 'public', 'vulnerable'], 'who might be harmed');
  v_routes TEXT[] := grc.safety_text_array(p_data->'exposure_routes', ARRAY['inhalation', 'skin', 'eyes', 'ingestion', 'injection'], 'the exposure routes');
  v_sds TEXT := btrim(coalesce(p_data->>'sds_url', ''));
  v_months SMALLINT;
  v_approved TIMESTAMPTZ;
  v_ref INT;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give the assessment a title of up to 200 characters'; END IF;
  IF v_kind NOT IN ('general', 'task', 'manual_handling', 'coshh', 'dse', 'fire', 'lone_working', 'new_mother', 'young_person', 'other') THEN
    RAISE EXCEPTION 'Choose the type of assessment';
  END IF;
  IF v_status NOT IN ('draft', 'active', 'under_review', 'archived') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF cardinality(v_who) = 0 THEN RAISE EXCEPTION 'Say who might be harmed'; END IF;
  IF v_on > current_date THEN RAISE EXCEPTION 'The assessment date can''t be in the future'; END IF;
  IF v_risk IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grc.risks WHERE id = v_risk AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Choose a risk from your risk register';
  END IF;
  IF v_sds <> '' AND v_sds !~* '^https?://' THEN RAISE EXCEPTION 'The safety data sheet link must start with http:// or https://'; END IF;
  BEGIN
    v_months := coalesce(nullif(btrim(coalesce(p_data->>'review_months', '')), ''), '12')::smallint;
  EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'Choose how often it is reviewed';
  END;
  IF v_months NOT IN (1, 3, 6, 12, 24) THEN RAISE EXCEPTION 'Review every 1, 3, 6, 12 or 24 months'; END IF;
  IF length(coalesce(p_data->>'description', '')) > 4000 THEN RAISE EXCEPTION 'The description can be up to 4,000 characters'; END IF;
  IF length(coalesce(p_data->>'location', '')) > 200 OR length(coalesce(p_data->>'department', '')) > 200 THEN
    RAISE EXCEPTION 'Location and department can be up to 200 characters';
  END IF;
  IF length(coalesce(p_data->>'who_note', '')) > 1000 THEN RAISE EXCEPTION 'The note on who might be harmed can be up to 1,000 characters'; END IF;
  IF length(coalesce(p_data->>'substance', '')) > 300 THEN RAISE EXCEPTION 'The substance can be up to 300 characters'; END IF;
  IF length(v_sds) > 1000 THEN RAISE EXCEPTION 'The safety data sheet link can be up to 1,000 characters'; END IF;
  IF length(coalesce(p_data->>'ppe', '')) > 1000 OR length(coalesce(p_data->>'storage', '')) > 1000 THEN
    RAISE EXCEPTION 'PPE and storage can be up to 1,000 characters each';
  END IF;
  IF v_kind = 'coshh' AND btrim(coalesce(p_data->>'substance', '')) = '' THEN RAISE EXCEPTION 'Name the substance for a COSHH assessment'; END IF;

  IF p_id IS NULL THEN
    IF v_status <> 'draft' THEN RAISE EXCEPTION 'A new assessment starts as a draft. Approve it to make it active.'; END IF;
    PERFORM pg_advisory_xact_lock(hashtext('grc.safety_assessments:' || p_tenant::text));
    SELECT coalesce(max(ref), 100) + 1 INTO v_ref FROM grc.safety_assessments WHERE tenant_id = p_tenant;
    INSERT INTO grc.safety_assessments (tenant_id, ref, title, kind, description, location, department, assessor_id, assessed_on,
      who_at_risk, who_note, status, review_months, next_review_on, risk_id, substance, sds_url, exposure_routes, ppe, storage, created_by)
    VALUES (p_tenant, v_ref, v_title, v_kind, coalesce(p_data->>'description', ''), btrim(coalesce(p_data->>'location', '')),
      btrim(coalesce(p_data->>'department', '')), coalesce(v_assessor, auth.uid()), v_on, v_who, coalesce(p_data->>'who_note', ''),
      'draft', v_months, coalesce(v_next, (v_on + make_interval(months => v_months))::date), v_risk,
      CASE WHEN v_kind = 'coshh' THEN btrim(coalesce(p_data->>'substance', '')) ELSE '' END,
      CASE WHEN v_kind = 'coshh' THEN v_sds ELSE '' END,
      CASE WHEN v_kind = 'coshh' THEN v_routes ELSE '{}'::TEXT[] END,
      CASE WHEN v_kind = 'coshh' THEN coalesce(p_data->>'ppe', '') ELSE '' END,
      CASE WHEN v_kind = 'coshh' THEN coalesce(p_data->>'storage', '') ELSE '' END, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    SELECT approved_at INTO v_approved FROM grc.safety_assessments WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
    IF v_status = 'active' AND v_approved IS NULL THEN RAISE EXCEPTION 'A manager needs to approve it before it becomes active'; END IF;
    UPDATE grc.safety_assessments SET title = v_title, kind = v_kind, description = coalesce(p_data->>'description', ''),
      location = btrim(coalesce(p_data->>'location', '')), department = btrim(coalesce(p_data->>'department', '')),
      assessor_id = v_assessor, assessed_on = v_on, who_at_risk = v_who, who_note = coalesce(p_data->>'who_note', ''),
      status = v_status, review_months = v_months, next_review_on = coalesce(v_next, next_review_on), risk_id = v_risk,
      substance = CASE WHEN v_kind = 'coshh' THEN btrim(coalesce(p_data->>'substance', '')) ELSE '' END,
      sds_url = CASE WHEN v_kind = 'coshh' THEN v_sds ELSE '' END,
      exposure_routes = CASE WHEN v_kind = 'coshh' THEN v_routes ELSE '{}'::TEXT[] END,
      ppe = CASE WHEN v_kind = 'coshh' THEN coalesce(p_data->>'ppe', '') ELSE '' END,
      storage = CASE WHEN v_kind = 'coshh' THEN coalesce(p_data->>'storage', '') ELSE '' END,
      updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id INTO v_id;
  END IF;
  RETURN v_id;
END;
$$;

-- ============================================================ start from a template
CREATE FUNCTION grc.load_safety_template(p_tenant UUID, p_key TEXT)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  t JSONB;
  h JSONB;
  v_id UUID;
  n INT := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT x INTO t FROM jsonb_array_elements(grc.safety_templates()) x WHERE x->>'key' = p_key;
  IF t IS NULL THEN RAISE EXCEPTION 'Choose a template'; END IF;
  v_id := grc.save_safety_assessment(p_tenant, NULL, jsonb_build_object('title', t->>'title', 'kind', t->>'kind',
    'description', t->>'description', 'who_at_risk', t->'who', 'substance', t->>'substance', 'exposure_routes', coalesce(t->'routes', '[]'::jsonb),
    'ppe', t->>'ppe', 'storage', t->>'storage', 'review_months', CASE WHEN t->>'kind' = 'new_mother' THEN 3 ELSE 12 END));
  UPDATE grc.safety_assessments SET template_key = p_key WHERE id = v_id;
  FOR h IN SELECT * FROM jsonb_array_elements(t->'hazards') LOOP
    n := n + 1;
    INSERT INTO grc.safety_hazards (tenant_id, assessment_id, position, hazard, harm, who, existing_controls,
      before_likelihood, before_severity, after_likelihood, after_severity, created_by)
    VALUES (p_tenant, v_id, n, h->>'hazard', coalesce(h->>'harm', ''), coalesce(h->>'who', ''), coalesce(h->>'controls', ''),
      (h->>'bl')::smallint, (h->>'bs')::smallint, (h->>'al')::smallint, (h->>'as')::smallint, auth.uid());
  END LOOP;
  RETURN v_id;
END;
$$;

-- ============================================================ hazards
CREATE FUNCTION grc.save_safety_hazard(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_hazard TEXT := btrim(coalesce(p_data->>'hazard', ''));
  v_assessment UUID := grc.uuid_or_null(p_data->>'assessment_id');
  v_bl SMALLINT := grc.risk_level(p_data->>'before_likelihood', 'the likelihood before controls');
  v_bs SMALLINT := grc.risk_level(p_data->>'before_severity', 'the severity before controls');
  v_al SMALLINT := grc.risk_level(p_data->>'after_likelihood', 'the likelihood after controls');
  v_as SMALLINT := grc.risk_level(p_data->>'after_severity', 'the severity after controls');
  v_pos INT;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(v_hazard) NOT BETWEEN 1 AND 300 THEN RAISE EXCEPTION 'Name the hazard, in up to 300 characters'; END IF;
  IF v_al * v_as > v_bl * v_bs THEN
    RAISE EXCEPTION 'The score after controls can''t be above the score before controls';
  END IF;
  IF length(coalesce(p_data->>'harm', '')) > 2000 THEN RAISE EXCEPTION 'How someone could be harmed can be up to 2,000 characters'; END IF;
  IF length(coalesce(p_data->>'who', '')) > 300 THEN RAISE EXCEPTION 'Who might be harmed can be up to 300 characters'; END IF;
  IF length(coalesce(p_data->>'existing_controls', '')) > 4000 THEN RAISE EXCEPTION 'Existing controls can be up to 4,000 characters'; END IF;
  IF p_id IS NULL THEN
    IF v_assessment IS NULL OR NOT EXISTS (SELECT 1 FROM grc.safety_assessments WHERE id = v_assessment AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'Not found';
    END IF;
    SELECT coalesce(max(position), 0) + 1 INTO v_pos FROM grc.safety_hazards WHERE assessment_id = v_assessment;
    INSERT INTO grc.safety_hazards (tenant_id, assessment_id, position, hazard, harm, who, existing_controls,
      before_likelihood, before_severity, after_likelihood, after_severity, created_by)
    VALUES (p_tenant, v_assessment, v_pos, v_hazard, coalesce(p_data->>'harm', ''), btrim(coalesce(p_data->>'who', '')),
      coalesce(p_data->>'existing_controls', ''), v_bl, v_bs, v_al, v_as, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.safety_hazards SET hazard = v_hazard, harm = coalesce(p_data->>'harm', ''), who = btrim(coalesce(p_data->>'who', '')),
      existing_controls = coalesce(p_data->>'existing_controls', ''), before_likelihood = v_bl, before_severity = v_bs,
      after_likelihood = v_al, after_severity = v_as, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id, assessment_id INTO v_id, v_assessment;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  UPDATE grc.safety_assessments SET updated_at = now() WHERE id = v_assessment;
  RETURN v_id;
END;
$$;

-- ============================================================ further actions
CREATE FUNCTION grc.save_safety_action(p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title TEXT := btrim(coalesce(p_data->>'title', ''));
  v_hazard UUID := grc.uuid_or_null(p_data->>'hazard_id');
  v_owner UUID := grc.team_user(p_tenant, grc.uuid_or_null(p_data->>'owner_id'));
  v_status TEXT := coalesce(nullif(p_data->>'status', ''), 'open');
  v_due DATE := grc.date_or_null(p_data->>'due_on');
  v_assessment UUID;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(v_title) NOT BETWEEN 1 AND 300 THEN RAISE EXCEPTION 'Say what needs doing, in up to 300 characters'; END IF;
  IF v_status NOT IN ('open', 'in_progress', 'done') THEN RAISE EXCEPTION 'Choose a status'; END IF;
  IF length(coalesce(p_data->>'note', '')) > 2000 THEN RAISE EXCEPTION 'The note can be up to 2,000 characters'; END IF;
  IF p_id IS NULL THEN
    SELECT assessment_id INTO v_assessment FROM grc.safety_hazards WHERE id = v_hazard AND tenant_id = p_tenant;
    IF v_assessment IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
    INSERT INTO grc.safety_actions (tenant_id, assessment_id, hazard_id, title, note, owner_id, due_on, status, done_at, created_by)
    VALUES (p_tenant, v_assessment, v_hazard, v_title, coalesce(p_data->>'note', ''), v_owner, v_due, v_status,
      CASE WHEN v_status = 'done' THEN now() END, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE grc.safety_actions SET title = v_title, note = coalesce(p_data->>'note', note), owner_id = v_owner, due_on = v_due,
      status = v_status, done_at = CASE WHEN v_status = 'done' THEN coalesce(done_at, now()) END, updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING id, assessment_id INTO v_id, v_assessment;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  UPDATE grc.safety_assessments SET updated_at = now() WHERE id = v_assessment;
  RETURN v_id;
END;
$$;

-- ============================================================ approve, review
-- Approval makes it active and bumps the version, so everyone asked to read it reads this version
CREATE FUNCTION grc.approve_safety_assessment(p_tenant UUID, p_id UUID)
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_status TEXT;
  v_version INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT status INTO v_status FROM grc.safety_assessments WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF v_status IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_status = 'archived' THEN RAISE EXCEPTION 'This assessment is archived. Set it back to draft to approve it again.'; END IF;
  IF NOT EXISTS (SELECT 1 FROM grc.safety_hazards WHERE assessment_id = p_id) THEN
    RAISE EXCEPTION 'Add at least one hazard before you approve it';
  END IF;
  UPDATE grc.safety_assessments SET status = 'active', approved_by = auth.uid(), approved_at = now(), version = version + 1,
    last_reviewed_on = current_date, last_reviewed_by = auth.uid(),
    next_review_on = CASE WHEN next_review_on < current_date THEN (current_date + make_interval(months => review_months))::date ELSE next_review_on END,
    updated_at = now()
  WHERE id = p_id RETURNING version INTO v_version;
  RETURN v_version;
END;
$$;

-- Records today's review with no change needing a re-read, and sets the next review from the frequency
CREATE FUNCTION grc.review_safety_assessment(p_tenant UUID, p_id UUID, p_note TEXT DEFAULT NULL)
RETURNS DATE
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_status TEXT;
  v_approved TIMESTAMPTZ;
  v_next DATE;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF length(coalesce(p_note, '')) > 2000 THEN RAISE EXCEPTION 'The review note can be up to 2,000 characters'; END IF;
  SELECT status, approved_at INTO v_status, v_approved FROM grc.safety_assessments WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF v_status IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF v_status NOT IN ('active', 'under_review') OR v_approved IS NULL THEN
    RAISE EXCEPTION 'Only an approved assessment can be marked reviewed. Approve it first.';
  END IF;
  UPDATE grc.safety_assessments SET status = 'active', last_reviewed_on = current_date, last_reviewed_by = auth.uid(),
    last_review_note = coalesce(btrim(p_note), ''), next_review_on = (current_date + make_interval(months => review_months))::date,
    updated_at = now()
  WHERE id = p_id RETURNING next_review_on INTO v_next;
  RETURN v_next;
END;
$$;

-- ============================================================ readers and acknowledgement
CREATE FUNCTION grc.add_safety_readers(p_tenant UUID, p_assessment UUID, p_users UUID[])
RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  n INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM grc.safety_assessments WHERE id = p_assessment AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF coalesce(cardinality(p_users), 0) = 0 THEN RAISE EXCEPTION 'Choose who must read it'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(p_users) u WHERE NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = u)) THEN
    RAISE EXCEPTION 'Choose someone on your team';
  END IF;
  INSERT INTO grc.safety_readers (tenant_id, assessment_id, user_id, assigned_by)
  SELECT DISTINCT p_tenant, p_assessment, u, auth.uid() FROM unnest(p_users) u
  ON CONFLICT (assessment_id, user_id) DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END;
$$;

-- Anyone asked to read an active assessment confirms they have read and understood this version
CREATE FUNCTION grc.acknowledge_safety_assessment(p_tenant UUID, p_id UUID)
RETURNS TIMESTAMPTZ
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_status TEXT;
  v_version INT;
  v_at TIMESTAMPTZ := now();
BEGIN
  PERFORM grc.must_read(p_tenant);
  IF access.gate(p_tenant, 'governance.view') = 'deny' THEN
    RAISE EXCEPTION '%', access.deny_message(p_tenant, 'governance.view') USING ERRCODE = '42501';
  END IF;
  SELECT status, version INTO v_status, v_version FROM grc.safety_assessments WHERE id = p_id AND tenant_id = p_tenant;
  IF v_status IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM grc.safety_readers WHERE assessment_id = p_id AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'You haven''t been asked to read this assessment';
  END IF;
  IF v_status <> 'active' THEN RAISE EXCEPTION 'This assessment isn''t active, so there is nothing to acknowledge yet'; END IF;
  UPDATE grc.safety_readers SET acknowledged_at = v_at, acknowledged_version = v_version
  WHERE assessment_id = p_id AND user_id = auth.uid();
  RETURN v_at;
END;
$$;

-- ============================================================ incidents
CREATE FUNCTION grc.link_safety_incident(p_tenant UUID, p_assessment UUID, p_incident UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM grc.safety_assessments WHERE id = p_assessment AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM grc.incidents WHERE id = p_incident AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Choose one of your incidents'; END IF;
  INSERT INTO grc.safety_incident_links (tenant_id, assessment_id, incident_id, created_by)
  VALUES (p_tenant, p_assessment, p_incident, auth.uid())
  ON CONFLICT (assessment_id, incident_id) DO UPDATE SET created_at = grc.safety_incident_links.created_at
  RETURNING id INTO v_id;
  UPDATE grc.safety_assessments SET updated_at = now() WHERE id = p_assessment;
  RETURN v_id;
END;
$$;

-- ============================================================ delete
-- Managers only. An assessment takes its hazards, actions, readers and incident links with it.
CREATE FUNCTION grc.delete_safety_record(p_tenant UUID, p_kind TEXT, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  n INT;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_kind = 'assessment' THEN
    DELETE FROM grc.safety_assessments WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'hazard' THEN
    DELETE FROM grc.safety_hazards WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'action' THEN
    DELETE FROM grc.safety_actions WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'reader' THEN
    DELETE FROM grc.safety_readers WHERE id = p_id AND tenant_id = p_tenant;
  ELSIF p_kind = 'incident_link' THEN
    DELETE FROM grc.safety_incident_links WHERE id = p_id AND tenant_id = p_tenant;
  ELSE
    RAISE EXCEPTION 'Not found';
  END IF;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n = 0 THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION grc.safety_manager(UUID), grc.safety_can_read(UUID, UUID), grc.safety_templates(),
  grc.safety_text_array(JSONB, TEXT[], TEXT), grc.safety_register(UUID), grc.save_safety_assessment(UUID, UUID, JSONB),
  grc.load_safety_template(UUID, TEXT), grc.save_safety_hazard(UUID, UUID, JSONB), grc.save_safety_action(UUID, UUID, JSONB),
  grc.approve_safety_assessment(UUID, UUID), grc.review_safety_assessment(UUID, UUID, TEXT),
  grc.add_safety_readers(UUID, UUID, UUID[]), grc.acknowledge_safety_assessment(UUID, UUID),
  grc.link_safety_incident(UUID, UUID, UUID), grc.delete_safety_record(UUID, TEXT, UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION grc.safety_manager(UUID), grc.safety_can_read(UUID, UUID), grc.safety_templates(),
  grc.safety_text_array(JSONB, TEXT[], TEXT), grc.safety_register(UUID), grc.save_safety_assessment(UUID, UUID, JSONB),
  grc.load_safety_template(UUID, TEXT), grc.save_safety_hazard(UUID, UUID, JSONB), grc.save_safety_action(UUID, UUID, JSONB),
  grc.approve_safety_assessment(UUID, UUID), grc.review_safety_assessment(UUID, UUID, TEXT),
  grc.add_safety_readers(UUID, UUID, UUID[]), grc.acknowledge_safety_assessment(UUID, UUID),
  grc.link_safety_incident(UUID, UUID, UUID), grc.delete_safety_record(UUID, TEXT, UUID)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
