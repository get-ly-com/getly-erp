-- 856: Sales territories. A territory has a parent (hierarchy), rules (countries, regions or states, postcode
-- prefixes, industries, company size bands, named accounts), reps with an assignment mode (owner, round robin,
-- least loaded, or a queue nobody owns yet) and a manager. New leads and companies match the most specific
-- territory and get an owner from it. Unmatched records go to the default territory if one is set.
--
-- Routing hook: crm.prepare_lead (the existing BEFORE INSERT/UPDATE trigger on crm.leads, migration 017) now
-- asks crm.route_facts for a territory and owner before it falls back to the lead settings round robin
-- (crm.next_owner) and then the creator. A lead given an owner keeps it. Tenants with no territories behave
-- exactly as before. crm.companies gets a new BEFORE INSERT trigger (b_route_company) that sets the territory,
-- and an owner only when none was given.
--
-- Targets: crm.targets is keyed by person and month, and crm.save_targets replaces a whole month, so
-- territory targets live in a small crm.territory_targets table. Actuals come from won deals, whose territory
-- is the deal company's territory, or else the territory of the lead it was converted from.
-- Additive only.

-- Where a record is, for routing. Leads and companies had no address fields; custom fields with the same
-- names (country, region or state, postcode or zip, industry, employees) are read too.
ALTER TABLE crm.leads
  ADD COLUMN IF NOT EXISTS country TEXT CHECK (length(country) <= 100),
  ADD COLUMN IF NOT EXISTS region TEXT CHECK (length(region) <= 100),
  ADD COLUMN IF NOT EXISTS postcode TEXT CHECK (length(postcode) <= 20),
  ADD COLUMN IF NOT EXISTS industry TEXT CHECK (length(industry) <= 100),
  ADD COLUMN IF NOT EXISTS employees INT CHECK (employees >= 0);
ALTER TABLE crm.companies
  ADD COLUMN IF NOT EXISTS country TEXT CHECK (length(country) <= 100),
  ADD COLUMN IF NOT EXISTS region TEXT CHECK (length(region) <= 100),
  ADD COLUMN IF NOT EXISTS postcode TEXT CHECK (length(postcode) <= 20),
  ADD COLUMN IF NOT EXISTS employees INT CHECK (employees >= 0);

CREATE TABLE IF NOT EXISTS crm.territories (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 100),
  parent_id UUID REFERENCES crm.territories(id) ON DELETE SET NULL,
  description TEXT CHECK (length(description) <= 2000),
  assign_mode TEXT NOT NULL DEFAULT 'round_robin' CHECK (assign_mode IN ('owner', 'round_robin', 'least_loaded', 'queue')),
  owner_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  manager_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  next_turn INT NOT NULL DEFAULT 0,
  is_default BOOLEAN NOT NULL DEFAULT false,
  active BOOLEAN NOT NULL DEFAULT true,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (parent_id IS DISTINCT FROM id)
);
CREATE UNIQUE INDEX IF NOT EXISTS crm_territories_name ON crm.territories (tenant_id, lower(btrim(name)));
CREATE UNIQUE INDEX IF NOT EXISTS crm_territories_default ON crm.territories (tenant_id) WHERE is_default;
CREATE INDEX IF NOT EXISTS crm_territories_parent ON crm.territories (parent_id);
CREATE INDEX IF NOT EXISTS crm_territories_owner ON crm.territories (owner_id);
CREATE INDEX IF NOT EXISTS crm_territories_manager ON crm.territories (manager_id);
CREATE INDEX IF NOT EXISTS crm_territories_created_by ON crm.territories (created_by);

CREATE TABLE IF NOT EXISTS crm.territory_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  territory_id UUID NOT NULL REFERENCES crm.territories(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('country', 'region', 'postcode', 'industry', 'size', 'account')),
  value TEXT CHECK (length(value) <= 100),
  size_min INT CHECK (size_min >= 0),
  size_max INT CHECK (size_max >= 0),
  company_id UUID REFERENCES crm.companies(id) ON DELETE CASCADE,
  CHECK ((kind = 'account') = (company_id IS NOT NULL)),
  CHECK (kind <> 'size' OR size_min IS NOT NULL OR size_max IS NOT NULL),
  CHECK (kind IN ('size', 'account') OR length(btrim(value)) > 0)
);
CREATE INDEX IF NOT EXISTS crm_territory_rules_territory ON crm.territory_rules (territory_id);
CREATE INDEX IF NOT EXISTS crm_territory_rules_tenant ON crm.territory_rules (tenant_id, kind);
CREATE INDEX IF NOT EXISTS crm_territory_rules_company ON crm.territory_rules (company_id);

CREATE TABLE IF NOT EXISTS crm.territory_reps (
  territory_id UUID NOT NULL REFERENCES crm.territories(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  position INT NOT NULL DEFAULT 0,
  PRIMARY KEY (territory_id, user_id)
);
CREATE INDEX IF NOT EXISTS crm_territory_reps_user ON crm.territory_reps (user_id);
CREATE INDEX IF NOT EXISTS crm_territory_reps_tenant ON crm.territory_reps (tenant_id);

CREATE TABLE IF NOT EXISTS crm.territory_targets (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  territory_id UUID NOT NULL REFERENCES crm.territories(id) ON DELETE CASCADE,
  month DATE NOT NULL CHECK (month = date_trunc('month', month)::date),
  amount NUMERIC NOT NULL CHECK (amount >= 0 AND amount < 1000000000000),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (territory_id, month)
);
CREATE INDEX IF NOT EXISTS crm_territory_targets_tenant ON crm.territory_targets (tenant_id, month);
CREATE INDEX IF NOT EXISTS crm_territory_targets_updated_by ON crm.territory_targets (updated_by);

ALTER TABLE crm.leads ADD COLUMN IF NOT EXISTS territory_id UUID REFERENCES crm.territories(id) ON DELETE SET NULL;
ALTER TABLE crm.companies ADD COLUMN IF NOT EXISTS territory_id UUID REFERENCES crm.territories(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS crm_leads_territory ON crm.leads (territory_id);
CREATE INDEX IF NOT EXISTS crm_companies_territory ON crm.companies (territory_id);

ALTER TABLE crm.territories ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm.territory_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm.territory_reps ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm.territory_targets ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON crm.territories, crm.territory_rules, crm.territory_reps, crm.territory_targets FROM anon, authenticated;
GRANT SELECT ON crm.territories, crm.territory_rules, crm.territory_reps, crm.territory_targets TO authenticated;
DROP POLICY IF EXISTS tenant_rows ON crm.territories;
CREATE POLICY tenant_rows ON crm.territories FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS tenant_rows ON crm.territory_rules;
CREATE POLICY tenant_rows ON crm.territory_rules FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS tenant_rows ON crm.territory_reps;
CREATE POLICY tenant_rows ON crm.territory_reps FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));
DROP POLICY IF EXISTS tenant_rows ON crm.territory_targets;
CREATE POLICY tenant_rows ON crm.territory_targets FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (SELECT auth.uid())));

-- Anyone in the company can look; only owners and admins (or an Access Brain allow) change territories
CREATE OR REPLACE FUNCTION crm.territories_require(p_tenant UUID, p_manage BOOLEAN)
RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_manage THEN
    PERFORM accounting.require_manager(p_tenant);
  ELSIF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN
    RAISE EXCEPTION 'You don''t have access to territories in this company' USING ERRCODE = '42501';
  END IF;
END $$;

-- The facts routing looks at, from a lead row or a company row
CREATE OR REPLACE FUNCTION crm.lead_facts(p_lead crm.leads)
RETURNS JSONB LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'country', coalesce(p_lead.country, p_lead.custom->>'country'),
    'region', coalesce(p_lead.region, p_lead.custom->>'region', p_lead.custom->>'state'),
    'postcode', coalesce(p_lead.postcode, p_lead.custom->>'postcode', p_lead.custom->>'zip', p_lead.custom->>'postal_code'),
    'industry', coalesce(p_lead.industry, p_lead.custom->>'industry'),
    'employees', coalesce(p_lead.employees::text, p_lead.custom->>'employees'),
    'company_id', p_lead.converted_company_id,
    'company_name', p_lead.company_name);
$$;

CREATE OR REPLACE FUNCTION crm.company_facts(p_company crm.companies)
RETURNS JSONB LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'country', coalesce(p_company.country, p_company.custom->>'country'),
    'region', coalesce(p_company.region, p_company.custom->>'region', p_company.custom->>'state'),
    'postcode', coalesce(p_company.postcode, p_company.custom->>'postcode', p_company.custom->>'zip', p_company.custom->>'postal_code'),
    'industry', coalesce(p_company.industry, p_company.custom->>'industry'),
    'employees', coalesce(p_company.employees::text, p_company.custom->>'employees'),
    'company_id', p_company.id,
    'company_name', p_company.name);
$$;

-- Which territory a record belongs to. Named accounts win outright. Otherwise a territory matches when, for
-- every kind of rule it has, the record matches one of its values, and its parent matches too. The winner
-- has the highest score (postcode prefixes count more the longer they are, then regions, industries and
-- size bands, then countries, summed down the tree), then the deepest level. A territory needs a rule of
-- its own to win, so a child with no rules never takes its parent's records. No match: the default territory.
CREATE OR REPLACE FUNCTION crm.territory_match(p_tenant UUID, p_facts JSONB)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_country TEXT := nullif(upper(btrim(coalesce(p_facts->>'country', ''))), '');
  v_region TEXT := nullif(lower(btrim(coalesce(p_facts->>'region', ''))), '');
  v_post TEXT := nullif(upper(regexp_replace(coalesce(p_facts->>'postcode', ''), '[^A-Za-z0-9]', '', 'g')), '');
  v_industry TEXT := nullif(lower(btrim(coalesce(p_facts->>'industry', ''))), '');
  v_size INT := CASE WHEN btrim(coalesce(p_facts->>'employees', '')) ~ '^\d{1,9}$' THEN btrim(p_facts->>'employees')::int END;
  v_company UUID := CASE WHEN coalesce(p_facts->>'company_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    THEN (p_facts->>'company_id')::uuid END;
  v_cname TEXT := nullif(lower(btrim(coalesce(p_facts->>'company_name', ''))), '');
  v_best JSONB;
  v_reasons JSONB;
  v_others JSONB;
BEGIN
  IF v_company IS NOT NULL AND NOT EXISTS (SELECT 1 FROM crm.companies WHERE id = v_company AND tenant_id = p_tenant) THEN
    v_company := NULL;
  END IF;
  IF v_company IS NULL AND v_cname IS NOT NULL THEN
    SELECT c.id INTO v_company FROM crm.companies c WHERE c.tenant_id = p_tenant AND lower(btrim(c.name)) = v_cname ORDER BY c.created_at LIMIT 1;
  END IF;

  WITH RECURSIVE hits AS (
    SELECT r.territory_id, r.kind,
      CASE r.kind
        WHEN 'country' THEN v_country IS NOT NULL AND upper(btrim(r.value)) = v_country
        WHEN 'region' THEN v_region IS NOT NULL AND lower(btrim(r.value)) = v_region
        WHEN 'postcode' THEN v_post IS NOT NULL
          AND left(v_post, length(regexp_replace(upper(r.value), '[^A-Z0-9]', '', 'g'))) = regexp_replace(upper(r.value), '[^A-Z0-9]', '', 'g')
        WHEN 'industry' THEN v_industry IS NOT NULL AND lower(btrim(r.value)) = v_industry
        WHEN 'size' THEN v_size IS NOT NULL AND v_size >= coalesce(r.size_min, 0) AND v_size <= coalesce(r.size_max, 2147483647)
        ELSE v_company IS NOT NULL AND r.company_id = v_company
      END AS hit,
      CASE r.kind WHEN 'country' THEN 10 WHEN 'region' THEN 30
        WHEN 'postcode' THEN 50 + 5 * length(regexp_replace(upper(r.value), '[^A-Z0-9]', '', 'g'))
        WHEN 'industry' THEN 20 WHEN 'size' THEN 20 ELSE 1000 END AS score,
      CASE r.kind WHEN 'country' THEN 'Country is ' || r.value WHEN 'region' THEN 'Region is ' || r.value
        WHEN 'postcode' THEN 'Postcode starts with ' || r.value WHEN 'industry' THEN 'Industry is ' || r.value
        WHEN 'size' THEN 'Company size ' || coalesce(r.size_min::text, '0') || CASE WHEN r.size_max IS NULL THEN '+' ELSE ' to ' || r.size_max END
        ELSE 'Named account' END AS label
    FROM crm.territory_rules r JOIN crm.territories t ON t.id = r.territory_id
    WHERE r.tenant_id = p_tenant AND t.active
  ), kinds AS (
    SELECT h.territory_id, h.kind, bool_or(h.hit) AS ok, coalesce(max(h.score) FILTER (WHERE h.hit), 0) AS score
    FROM hits h GROUP BY 1, 2
  ), own AS (
    SELECT t.id, t.parent_id, t.name,
      coalesce(bool_and(k.ok) FILTER (WHERE k.kind <> 'account'), true) AS crit_ok,
      count(k.kind) FILTER (WHERE k.kind <> 'account') AS crit_kinds,
      coalesce(sum(k.score) FILTER (WHERE k.kind <> 'account'), 0) AS crit_score,
      coalesce(bool_or(k.ok) FILTER (WHERE k.kind = 'account'), false) AS account_hit
    FROM crm.territories t LEFT JOIN kinds k ON k.territory_id = t.id
    WHERE t.tenant_id = p_tenant AND t.active
    GROUP BY t.id, t.parent_id, t.name
  ), tree AS (
    SELECT o.id, o.name, 1 AS depth, o.crit_ok AS ok, o.crit_score::int AS score, o.account_hit, o.crit_kinds AS own_kinds,
      ARRAY[o.id] AS ids, o.name::text AS path
    FROM own o WHERE o.parent_id IS NULL
    UNION ALL
    SELECT o.id, o.name, tr.depth + 1, tr.ok AND o.crit_ok, tr.score + o.crit_score::int, o.account_hit, o.crit_kinds,
      tr.ids || o.id, tr.path || ' / ' || o.name
    FROM own o JOIN tree tr ON o.parent_id = tr.id
    WHERE tr.depth < 20 AND NOT o.id = ANY(tr.ids)
  ), ranked AS (
    SELECT tr.*, row_number() OVER (ORDER BY tr.account_hit DESC, tr.score DESC, tr.depth DESC, tr.name) AS place
    FROM tree tr WHERE tr.account_hit OR (tr.ok AND tr.own_kinds > 0)
  )
  SELECT
    (SELECT to_jsonb(x) FROM ranked x WHERE x.place = 1),
    coalesce((SELECT jsonb_agg(jsonb_build_object('id', y.id, 'name', y.path, 'score', y.score, 'account', y.account_hit) ORDER BY y.place)
      FROM ranked y WHERE y.place BETWEEN 2 AND 6), '[]'::jsonb),
    (SELECT coalesce(jsonb_agg(DISTINCT h.label), '[]'::jsonb) FROM hits h, ranked w
      WHERE w.place = 1 AND h.hit AND h.territory_id = ANY(w.ids) AND (h.kind <> 'account' OR h.territory_id = w.id))
  INTO v_best, v_others, v_reasons;

  IF v_best IS NULL THEN
    -- Nothing matched: the default territory, if there is one
    RETURN coalesce((SELECT jsonb_build_object('territory_id', t.id, 'territory', t.name, 'path', t.name, 'default', true, 'score', 0,
        'account', false, 'reasons', jsonb_build_array('No territory rule matched, so it goes to the default territory'), 'others', '[]'::jsonb)
      FROM crm.territories t WHERE t.tenant_id = p_tenant AND t.is_default AND t.active LIMIT 1),
      jsonb_build_object('territory_id', NULL, 'territory', NULL, 'path', NULL, 'default', false, 'score', 0, 'account', false,
        'reasons', jsonb_build_array('No territory rule matched and there is no default territory'), 'others', '[]'::jsonb));
  END IF;

  RETURN jsonb_build_object('territory_id', v_best->>'id', 'territory', v_best->>'name', 'path', v_best->>'path', 'default', false,
    'score', (v_best->>'score')::int, 'account', (v_best->>'account_hit')::boolean, 'reasons', v_reasons, 'others', v_others);
END $$;

-- Who in a territory gets the next record. p_preview reads without taking a round robin turn.
-- Reps who are viewers or have left are skipped; with nobody left, the territory manager.
CREATE OR REPLACE FUNCTION crm.territory_owner(p_tenant UUID, p_territory UUID, p_preview BOOLEAN DEFAULT false)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t crm.territories;
  team UUID[];
  pick UUID;
BEGIN
  IF p_preview THEN
    SELECT * INTO t FROM crm.territories WHERE id = p_territory AND tenant_id = p_tenant;
  ELSE
    SELECT * INTO t FROM crm.territories WHERE id = p_territory AND tenant_id = p_tenant FOR UPDATE;
  END IF;
  IF NOT FOUND OR t.assign_mode = 'queue' THEN
    RETURN NULL;
  END IF;

  SELECT array_agg(r.user_id ORDER BY r.position, r.user_id) INTO team
  FROM crm.territory_reps r JOIN public.tenant_members m ON m.tenant_id = p_tenant AND m.user_id = r.user_id AND m.role <> 'viewer'
  WHERE r.territory_id = t.id;

  IF t.assign_mode = 'owner' THEN
    SELECT m.user_id INTO pick FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = t.owner_id AND m.role <> 'viewer';
    pick := coalesce(pick, team[1]);
  ELSIF team IS NOT NULL AND t.assign_mode = 'round_robin' THEN
    pick := team[(t.next_turn % array_length(team, 1)) + 1];
    IF NOT p_preview THEN
      UPDATE crm.territories SET next_turn = (t.next_turn + 1) % array_length(team, 1) WHERE id = t.id;
    END IF;
  ELSIF team IS NOT NULL AND t.assign_mode = 'least_loaded' THEN
    -- Fewest open leads plus open deals; ties go to the earlier rep in the list
    SELECT person INTO pick FROM unnest(team) WITH ORDINALITY AS u(person, n)
    ORDER BY (SELECT count(*) FROM crm.leads l WHERE l.tenant_id = p_tenant AND l.owner_id = u.person AND l.status IN ('new', 'working'))
      + (SELECT count(*) FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id WHERE d.tenant_id = p_tenant AND d.owner_id = u.person AND s.kind = 'open'),
      u.n
    LIMIT 1;
  END IF;

  IF pick IS NULL THEN
    SELECT m.user_id INTO pick FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = t.manager_id AND m.role <> 'viewer';
  END IF;
  RETURN pick;
END $$;

-- One routing decision: the territory (kept if p_territory is given) and, when p_need_owner, an owner.
-- queue = true means the territory deliberately leaves the record unowned.
CREATE OR REPLACE FUNCTION crm.route_facts(p_tenant UUID, p_facts JSONB, p_territory UUID, p_need_owner BOOLEAN, p_preview BOOLEAN DEFAULT false)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_match JSONB;
  v_territory UUID := p_territory;
  v_mode TEXT;
  v_owner UUID;
BEGIN
  IF v_territory IS NULL THEN
    IF NOT EXISTS (SELECT 1 FROM crm.territories WHERE tenant_id = p_tenant AND active) THEN
      RETURN jsonb_build_object('territory_id', NULL, 'owner_id', NULL, 'queue', false);
    END IF;
    v_match := crm.territory_match(p_tenant, p_facts);
    v_territory := (v_match->>'territory_id')::uuid;
  END IF;
  IF v_territory IS NOT NULL AND p_need_owner THEN
    SELECT assign_mode INTO v_mode FROM crm.territories WHERE id = v_territory AND tenant_id = p_tenant;
    v_owner := crm.territory_owner(p_tenant, v_territory, p_preview);
  END IF;
  RETURN jsonb_build_object('territory_id', v_territory, 'owner_id', v_owner, 'queue', coalesce(v_mode = 'queue', false), 'match', v_match);
END $$;

-- The lead trigger from 017, unchanged except for the territory step on insert
CREATE OR REPLACE FUNCTION crm.prepare_lead()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  scoring crm.score_rules;
  touches INT := 0;
  earned INT;
  label TEXT;
  total INT := 0;
  reasons JSONB := '[]'::jsonb;
  routed JSONB;
BEGIN
  NEW.name := trim(NEW.name);
  NEW.email := nullif(lower(trim(coalesce(NEW.email, ''))), '');
  NEW.phone := nullif(trim(coalesce(NEW.phone, '')), '');
  NEW.company_name := nullif(trim(coalesce(NEW.company_name, '')), '');
  NEW.job_title := nullif(trim(coalesce(NEW.job_title, '')), '');
  NEW.source := nullif(trim(coalesce(NEW.source, '')), '');

  IF NOT crm.trusted() THEN
    IF NEW.status = 'converted' AND (TG_OP = 'INSERT' OR OLD.status <> 'converted') THEN
      RAISE EXCEPTION 'Use Convert to turn a lead into a contact';
    END IF;
    IF TG_OP = 'INSERT' THEN
      NEW.from_form := false;
      NEW.converted_contact_id := NULL;
      NEW.converted_company_id := NULL;
      NEW.converted_deal_id := NULL;
      NEW.converted_at := NULL;
    ELSE
      NEW.from_form := OLD.from_form;
      NEW.converted_contact_id := OLD.converted_contact_id;
      NEW.converted_company_id := OLD.converted_company_id;
      NEW.converted_deal_id := OLD.converted_deal_id;
      NEW.converted_at := OLD.converted_at;
    END IF;
  END IF;
  IF TG_OP = 'UPDATE' AND OLD.status = 'converted' AND NEW.status <> 'converted' THEN
    RAISE EXCEPTION 'This lead has already been converted';
  END IF;
  IF NEW.status <> 'disqualified' THEN
    NEW.disqualified_reason := NULL;
  END IF;

  IF NEW.territory_id IS NOT NULL AND NEW.territory_id IS DISTINCT FROM (CASE WHEN TG_OP = 'UPDATE' THEN OLD.territory_id END)
     AND NOT EXISTS (SELECT 1 FROM crm.territories t WHERE t.id = NEW.territory_id AND t.tenant_id = NEW.tenant_id) THEN
    RAISE EXCEPTION 'Territory not found';
  END IF;

  IF TG_OP = 'INSERT' THEN
    -- Territory routing (856): the most specific territory, and an owner from it when none was given
    IF NEW.territory_id IS NULL OR NEW.owner_id IS NULL THEN
      routed := crm.route_facts(NEW.tenant_id, crm.lead_facts(NEW), NEW.territory_id, NEW.owner_id IS NULL);
      NEW.territory_id := (routed->>'territory_id')::uuid;
      NEW.owner_id := coalesce(NEW.owner_id, (routed->>'owner_id')::uuid);
    END IF;
    IF NOT coalesce((routed->>'queue')::boolean, false) THEN
      NEW.owner_id := coalesce(NEW.owner_id, crm.next_owner(NEW.tenant_id), auth.uid());
    END IF;
  ELSE
    SELECT count(*) INTO touches FROM crm.activities a WHERE a.lead_id = NEW.id AND a.automation_id IS NULL;
  END IF;

  FOR scoring IN SELECT * FROM crm.score_rules r WHERE r.tenant_id = NEW.tenant_id LOOP
    earned := 0;
    IF scoring.kind = 'email' AND NEW.email IS NOT NULL THEN
      earned := scoring.points;
      label := 'Has an email';
    ELSIF scoring.kind = 'phone' AND NEW.phone IS NOT NULL THEN
      earned := scoring.points;
      label := 'Has a phone number';
    ELSIF scoring.kind = 'company' AND NEW.company_name IS NOT NULL THEN
      earned := scoring.points;
      label := 'Has a company';
    ELSIF scoring.kind = 'title_contains' AND position(lower(scoring.match) IN lower(coalesce(NEW.job_title, ''))) > 0 THEN
      earned := scoring.points;
      label := 'Job title has ' || scoring.match;
    ELSIF scoring.kind = 'source_is' AND lower(scoring.match) = lower(coalesce(NEW.source, '')) THEN
      earned := scoring.points;
      label := 'Came from ' || scoring.match;
    ELSIF scoring.kind = 'activity' AND touches > 0 THEN
      earned := scoring.points * least(touches, 5);
      label := least(touches, 5) || ' logged on the timeline';
    END IF;
    IF earned <> 0 THEN
      total := total + earned;
      reasons := reasons || jsonb_build_object('label', label, 'points', earned);
    END IF;
  END LOOP;

  NEW.score := greatest(0, least(100, total));
  NEW.score_reasons := reasons;
  NEW.updated_at := now();
  RETURN NEW;
END;
$function$;

-- New companies get a territory, and an owner from it only when none was given
CREATE OR REPLACE FUNCTION crm.route_company()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE routed JSONB;
BEGIN
  IF NEW.territory_id IS NOT NULL AND NEW.territory_id IS DISTINCT FROM (CASE WHEN TG_OP = 'UPDATE' THEN OLD.territory_id END)
     AND NOT EXISTS (SELECT 1 FROM crm.territories t WHERE t.id = NEW.territory_id AND t.tenant_id = NEW.tenant_id) THEN
    RAISE EXCEPTION 'Territory not found';
  END IF;
  IF TG_OP = 'INSERT' AND (NEW.territory_id IS NULL OR NEW.owner_id IS NULL) THEN
    routed := crm.route_facts(NEW.tenant_id, crm.company_facts(NEW), NEW.territory_id, NEW.owner_id IS NULL);
    NEW.territory_id := (routed->>'territory_id')::uuid;
    NEW.owner_id := coalesce(NEW.owner_id, (routed->>'owner_id')::uuid);
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS b_route_company ON crm.companies;
CREATE TRIGGER b_route_company BEFORE INSERT OR UPDATE OF territory_id ON crm.companies
  FOR EACH ROW EXECUTE FUNCTION crm.route_company();

-- Everything the page needs: the tree with rules, reps and coverage, the unassigned counts and the team
CREATE OR REPLACE FUNCTION crm.territories_overview(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM crm.territories_require(p_tenant, false);
  RETURN jsonb_build_object(
    'can_manage', EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin')),
    'territories', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', t.id, 'name', t.name, 'parent_id', t.parent_id, 'description', t.description, 'assign_mode', t.assign_mode,
        'owner_id', t.owner_id, 'manager_id', t.manager_id, 'is_default', t.is_default, 'active', t.active,
        'rules', coalesce((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'kind', r.kind, 'value', r.value, 'size_min', r.size_min,
            'size_max', r.size_max, 'company_id', r.company_id, 'company', c.name) ORDER BY r.kind, r.value, c.name)
          FROM crm.territory_rules r LEFT JOIN crm.companies c ON c.id = r.company_id WHERE r.territory_id = t.id), '[]'::jsonb),
        'reps', coalesce((SELECT jsonb_agg(r.user_id ORDER BY r.position, r.user_id) FROM crm.territory_reps r WHERE r.territory_id = t.id), '[]'::jsonb),
        'open_leads', (SELECT count(*) FROM crm.leads l WHERE l.territory_id = t.id AND l.status IN ('new', 'working')),
        'unowned_leads', (SELECT count(*) FROM crm.leads l WHERE l.territory_id = t.id AND l.status IN ('new', 'working') AND l.owner_id IS NULL),
        'accounts', (SELECT count(*) FROM crm.companies c WHERE c.territory_id = t.id),
        'open_deals', (SELECT count(*) FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
          LEFT JOIN crm.companies c ON c.id = d.company_id
          WHERE d.tenant_id = p_tenant AND s.kind = 'open' AND coalesce(c.territory_id,
            (SELECT l.territory_id FROM crm.leads l WHERE l.converted_deal_id = d.id LIMIT 1)) = t.id),
        'pipeline', (SELECT coalesce(sum(d.value), 0) FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
          LEFT JOIN crm.companies c ON c.id = d.company_id
          WHERE d.tenant_id = p_tenant AND s.kind = 'open' AND coalesce(c.territory_id,
            (SELECT l.territory_id FROM crm.leads l WHERE l.converted_deal_id = d.id LIMIT 1)) = t.id)
      ) ORDER BY t.name) FROM crm.territories t WHERE t.tenant_id = p_tenant), '[]'::jsonb),
    'unassigned', jsonb_build_object(
      'leads_no_owner', (SELECT count(*) FROM crm.leads l WHERE l.tenant_id = p_tenant AND l.status IN ('new', 'working') AND l.owner_id IS NULL),
      'leads_no_territory', (SELECT count(*) FROM crm.leads l WHERE l.tenant_id = p_tenant AND l.status IN ('new', 'working') AND l.territory_id IS NULL),
      'accounts_no_owner', (SELECT count(*) FROM crm.companies c WHERE c.tenant_id = p_tenant AND c.owner_id IS NULL),
      'accounts_no_territory', (SELECT count(*) FROM crm.companies c WHERE c.tenant_id = p_tenant AND c.territory_id IS NULL)),
    'companies', coalesce((SELECT jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name) ORDER BY c.name)
      FROM (SELECT id, name FROM crm.companies WHERE tenant_id = p_tenant ORDER BY name LIMIT 2000) c), '[]'::jsonb),
    'people', grc.people(p_tenant)::jsonb
  );
END $$;

-- Add or change a territory with its rules and reps. Rules: [{kind, value, size_min, size_max, company_id}].
CREATE OR REPLACE FUNCTION crm.save_territory(p_tenant UUID, p_territory JSONB)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_id UUID := nullif(p_territory->>'id', '')::uuid;
  v_name TEXT := btrim(coalesce(p_territory->>'name', ''));
  v_parent UUID := nullif(p_territory->>'parent_id', '')::uuid;
  v_desc TEXT := nullif(btrim(coalesce(p_territory->>'description', '')), '');
  v_mode TEXT := coalesce(nullif(p_territory->>'assign_mode', ''), 'round_robin');
  v_owner UUID := nullif(p_territory->>'owner_id', '')::uuid;
  v_manager UUID := nullif(p_territory->>'manager_id', '')::uuid;
  v_default BOOLEAN := coalesce((p_territory->>'is_default')::boolean, false);
  v_active BOOLEAN := coalesce((p_territory->>'active')::boolean, true);
  v_rules JSONB := coalesce(p_territory->'rules', '[]'::jsonb);
  v_reps JSONB := coalesce(p_territory->'reps', '[]'::jsonb);
  item JSONB;
  v_kind TEXT;
  v_value TEXT;
  v_min INT;
  v_max INT;
  v_company UUID;
  v_person UUID;
  n INT := 0;
BEGIN
  PERFORM crm.territories_require(p_tenant, true);
  IF v_name = '' OR length(v_name) > 100 THEN RAISE EXCEPTION 'Enter a territory name (up to 100 characters)'; END IF;
  IF length(v_desc) > 2000 THEN RAISE EXCEPTION 'Keep the description under 2,000 characters'; END IF;
  IF v_mode NOT IN ('owner', 'round_robin', 'least_loaded', 'queue') THEN RAISE EXCEPTION 'Choose how records are assigned'; END IF;
  IF jsonb_typeof(v_rules) <> 'array' OR jsonb_array_length(v_rules) > 500 THEN RAISE EXCEPTION 'Add up to 500 rules'; END IF;
  IF jsonb_typeof(v_reps) <> 'array' OR jsonb_array_length(v_reps) > 100 THEN RAISE EXCEPTION 'Add up to 100 reps'; END IF;
  IF v_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM crm.territories WHERE id = v_id AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'That territory was not found';
  END IF;
  IF EXISTS (SELECT 1 FROM crm.territories WHERE tenant_id = p_tenant AND lower(btrim(name)) = lower(v_name) AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'There is already a territory called %', v_name;
  END IF;
  IF v_parent IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM crm.territories WHERE id = v_parent AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Parent territory not found'; END IF;
    -- The parent can't be this territory or one under it
    IF v_id IS NOT NULL AND EXISTS (
      WITH RECURSIVE below AS (
        SELECT id FROM crm.territories WHERE id = v_id
        UNION SELECT t.id FROM crm.territories t JOIN below b ON t.parent_id = b.id
      ) SELECT 1 FROM below WHERE id = v_parent) THEN
      RAISE EXCEPTION 'A territory can''t sit under itself or one of its own sub-territories';
    END IF;
  END IF;
  IF v_owner IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_owner AND role <> 'viewer') THEN
    RAISE EXCEPTION 'The territory owner must be on the team and not a viewer';
  END IF;
  IF v_mode = 'owner' AND v_owner IS NULL THEN RAISE EXCEPTION 'Choose the territory owner'; END IF;
  IF v_manager IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_manager) THEN
    RAISE EXCEPTION 'The manager must be on the team';
  END IF;

  IF v_default THEN
    UPDATE crm.territories SET is_default = false WHERE tenant_id = p_tenant AND is_default AND id IS DISTINCT FROM v_id;
  END IF;

  IF v_id IS NULL THEN
    INSERT INTO crm.territories (tenant_id, name, parent_id, description, assign_mode, owner_id, manager_id, is_default, active, created_by)
      VALUES (p_tenant, v_name, v_parent, v_desc, v_mode, v_owner, v_manager, v_default, v_active, auth.uid()) RETURNING id INTO v_id;
  ELSE
    UPDATE crm.territories SET name = v_name, parent_id = v_parent, description = v_desc, assign_mode = v_mode, owner_id = v_owner,
      manager_id = v_manager, is_default = v_default, active = v_active, updated_at = now()
      WHERE id = v_id;
  END IF;

  DELETE FROM crm.territory_rules WHERE territory_id = v_id;
  FOR item IN SELECT * FROM jsonb_array_elements(v_rules) LOOP
    v_kind := item->>'kind';
    v_value := nullif(btrim(coalesce(item->>'value', '')), '');
    v_company := NULL; v_min := NULL; v_max := NULL;
    IF v_kind NOT IN ('country', 'region', 'postcode', 'industry', 'size', 'account') THEN RAISE EXCEPTION 'Choose a rule type'; END IF;
    IF v_kind = 'account' THEN
      v_company := nullif(item->>'company_id', '')::uuid;
      IF v_company IS NULL OR NOT EXISTS (SELECT 1 FROM crm.companies WHERE id = v_company AND tenant_id = p_tenant) THEN
        RAISE EXCEPTION 'Choose a company for each named account';
      END IF;
      v_value := NULL;
    ELSIF v_kind = 'size' THEN
      BEGIN
        v_min := nullif(item->>'size_min', '')::int;
        v_max := nullif(item->>'size_max', '')::int;
      EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter company sizes as whole numbers of staff';
      END;
      IF v_min IS NULL AND v_max IS NULL THEN RAISE EXCEPTION 'Enter the smallest or largest company size'; END IF;
      IF v_min < 0 OR v_max < 0 OR v_min > v_max THEN RAISE EXCEPTION 'The smallest company size must not be above the largest'; END IF;
      v_value := NULL;
    ELSE
      IF v_value IS NULL OR length(v_value) > 100 THEN RAISE EXCEPTION 'Enter a value for each rule (up to 100 characters)'; END IF;
      IF v_kind = 'postcode' AND regexp_replace(v_value, '[^A-Za-z0-9]', '', 'g') = '' THEN RAISE EXCEPTION 'Enter a postcode prefix with letters or numbers'; END IF;
    END IF;
    INSERT INTO crm.territory_rules (tenant_id, territory_id, kind, value, size_min, size_max, company_id)
      VALUES (p_tenant, v_id, v_kind, v_value, v_min, v_max, v_company);
  END LOOP;

  DELETE FROM crm.territory_reps WHERE territory_id = v_id;
  FOR item IN SELECT * FROM jsonb_array_elements(v_reps) LOOP
    v_person := CASE WHEN jsonb_typeof(item) = 'string' THEN (item #>> '{}')::uuid ELSE nullif(item->>'user_id', '')::uuid END;
    IF v_person IS NULL OR NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_person AND role <> 'viewer') THEN
      RAISE EXCEPTION 'Reps must be on the team and not viewers';
    END IF;
    INSERT INTO crm.territory_reps (territory_id, user_id, tenant_id, position) VALUES (v_id, v_person, p_tenant, n)
      ON CONFLICT (territory_id, user_id) DO NOTHING;
    n := n + 1;
  END LOOP;
  IF v_mode IN ('round_robin', 'least_loaded') AND n = 0 THEN RAISE EXCEPTION 'Add at least one rep to take turns'; END IF;
  UPDATE crm.territories SET next_turn = CASE WHEN n > 0 THEN next_turn % n ELSE 0 END WHERE id = v_id;
  RETURN v_id;
END $$;

-- Sub-territories move up to this territory's parent. Leads and accounts keep their owner and lose the territory.
CREATE OR REPLACE FUNCTION crm.delete_territory(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t crm.territories; v_leads INT; v_accounts INT;
BEGIN
  PERFORM crm.territories_require(p_tenant, true);
  SELECT * INTO t FROM crm.territories WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That territory was not found'; END IF;
  UPDATE crm.territories SET parent_id = t.parent_id WHERE parent_id = t.id;
  SELECT count(*) INTO v_leads FROM crm.leads WHERE territory_id = t.id;
  SELECT count(*) INTO v_accounts FROM crm.companies WHERE territory_id = t.id;
  DELETE FROM crm.territories WHERE id = t.id;
  RETURN jsonb_build_object('deleted', true, 'leads', v_leads, 'accounts', v_accounts);
END $$;

-- Rule tester: which territory and owner a lead with these details would get. Takes no round robin turn.
CREATE OR REPLACE FUNCTION crm.test_territory_routing(p_tenant UUID, p_facts JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_match JSONB; v_owner UUID; v_mode TEXT;
BEGIN
  PERFORM crm.territories_require(p_tenant, false);
  v_match := crm.territory_match(p_tenant, coalesce(p_facts, '{}'::jsonb));
  IF v_match->>'territory_id' IS NOT NULL THEN
    SELECT assign_mode INTO v_mode FROM crm.territories WHERE id = (v_match->>'territory_id')::uuid;
    v_owner := crm.territory_owner(p_tenant, (v_match->>'territory_id')::uuid, true);
  END IF;
  RETURN v_match || jsonb_build_object('owner_id', v_owner, 'owner', CASE WHEN v_owner IS NOT NULL THEN grc.person_name(v_owner) END,
    'assign_mode', v_mode);
END $$;

-- Re-run routing. 'unassigned' (default): open leads and accounts with no owner or no territory get one,
-- existing owners are kept. 'territories': every open lead and account is re-matched to a territory after a
-- rule change; owners are not touched.
CREATE OR REPLACE FUNCTION crm.rerun_territory_routing(p_tenant UUID, p_mode TEXT DEFAULT 'unassigned')
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  l crm.leads;
  c crm.companies;
  routed JSONB;
  v_territory UUID;
  v_owner UUID;
  leads_owned INT := 0; leads_placed INT := 0; accounts_owned INT := 0; accounts_placed INT := 0; looked INT := 0;
BEGIN
  PERFORM crm.territories_require(p_tenant, true);
  IF coalesce(p_mode, '') NOT IN ('unassigned', 'territories') THEN RAISE EXCEPTION 'Choose what to re-run'; END IF;
  IF NOT EXISTS (SELECT 1 FROM crm.territories WHERE tenant_id = p_tenant AND active) THEN
    RAISE EXCEPTION 'Add a territory first';
  END IF;

  FOR l IN SELECT * FROM crm.leads WHERE tenant_id = p_tenant AND status IN ('new', 'working')
      AND (p_mode = 'territories' OR owner_id IS NULL OR territory_id IS NULL)
      ORDER BY created_at LIMIT 5000 FOR UPDATE LOOP
    looked := looked + 1;
    routed := crm.route_facts(p_tenant, crm.lead_facts(l), CASE WHEN p_mode = 'territories' THEN NULL ELSE l.territory_id END,
      p_mode = 'unassigned' AND l.owner_id IS NULL);
    v_territory := (routed->>'territory_id')::uuid;
    v_owner := CASE WHEN l.owner_id IS NULL THEN (routed->>'owner_id')::uuid END;
    IF v_territory IS DISTINCT FROM l.territory_id OR v_owner IS NOT NULL THEN
      UPDATE crm.leads SET territory_id = v_territory, owner_id = coalesce(owner_id, v_owner) WHERE id = l.id;
      IF v_territory IS DISTINCT FROM l.territory_id THEN leads_placed := leads_placed + 1; END IF;
      IF v_owner IS NOT NULL THEN leads_owned := leads_owned + 1; END IF;
    END IF;
  END LOOP;

  FOR c IN SELECT * FROM crm.companies WHERE tenant_id = p_tenant
      AND (p_mode = 'territories' OR owner_id IS NULL OR territory_id IS NULL)
      ORDER BY created_at LIMIT 5000 FOR UPDATE LOOP
    looked := looked + 1;
    routed := crm.route_facts(p_tenant, crm.company_facts(c), CASE WHEN p_mode = 'territories' THEN NULL ELSE c.territory_id END,
      p_mode = 'unassigned' AND c.owner_id IS NULL);
    v_territory := (routed->>'territory_id')::uuid;
    v_owner := CASE WHEN c.owner_id IS NULL THEN (routed->>'owner_id')::uuid END;
    IF v_territory IS DISTINCT FROM c.territory_id OR v_owner IS NOT NULL THEN
      UPDATE crm.companies SET territory_id = v_territory, owner_id = coalesce(owner_id, v_owner), updated_at = now() WHERE id = c.id;
      IF v_territory IS DISTINCT FROM c.territory_id THEN accounts_placed := accounts_placed + 1; END IF;
      IF v_owner IS NOT NULL THEN accounts_owned := accounts_owned + 1; END IF;
    END IF;
  END LOOP;

  RETURN jsonb_build_object('looked_at', looked, 'leads_placed', leads_placed, 'leads_owned', leads_owned,
    'accounts_placed', accounts_placed, 'accounts_owned', accounts_owned);
END $$;

-- Replaces every territory target for one month. A blank amount removes that target.
CREATE OR REPLACE FUNCTION crm.save_territory_targets(p_tenant UUID, p_month DATE, p_targets JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  the_month DATE := date_trunc('month', p_month)::date;
  item JSONB;
  v_amount NUMERIC;
  v_territory UUID;
  kept INT := 0;
BEGIN
  PERFORM crm.territories_require(p_tenant, true);
  IF the_month IS NULL OR the_month < DATE '2000-01-01' OR the_month > DATE '2100-01-01' THEN RAISE EXCEPTION 'Choose a month'; END IF;
  IF jsonb_typeof(p_targets) IS DISTINCT FROM 'array' OR jsonb_array_length(p_targets) > 500 THEN RAISE EXCEPTION 'Send up to 500 targets'; END IF;
  DELETE FROM crm.territory_targets WHERE tenant_id = p_tenant AND month = the_month;
  FOR item IN SELECT * FROM jsonb_array_elements(p_targets) LOOP
    IF coalesce(item->>'amount', '') = '' THEN CONTINUE; END IF;
    BEGIN
      v_amount := (item->>'amount')::numeric;
    EXCEPTION WHEN others THEN RAISE EXCEPTION 'Enter targets as numbers';
    END;
    IF v_amount < 0 OR v_amount >= 1000000000000 THEN RAISE EXCEPTION 'Enter targets from 0 up to 999,999,999,999'; END IF;
    v_territory := nullif(item->>'territory_id', '')::uuid;
    IF v_territory IS NULL OR NOT EXISTS (SELECT 1 FROM crm.territories WHERE id = v_territory AND tenant_id = p_tenant) THEN
      RAISE EXCEPTION 'A target is for a territory that was not found';
    END IF;
    INSERT INTO crm.territory_targets (tenant_id, territory_id, month, amount, updated_by)
      VALUES (p_tenant, v_territory, the_month, round(v_amount, 2), auth.uid())
      ON CONFLICT (territory_id, month) DO UPDATE SET amount = EXCLUDED.amount, updated_by = EXCLUDED.updated_by, updated_at = now();
    kept := kept + 1;
  END LOOP;
  RETURN jsonb_build_object('saved', kept);
END $$;

-- Targets and won deals per territory for whole months (up to 12). Each territory's own numbers; the page
-- rolls sub-territories up into their parents.
CREATE OR REPLACE FUNCTION crm.territory_performance(p_tenant UUID, p_from DATE, p_to DATE)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  first_day DATE := date_trunc('month', p_from)::date;
  after_last DATE := (date_trunc('month', p_to) + interval '1 month')::date;
BEGIN
  PERFORM crm.territories_require(p_tenant, false);
  IF first_day IS NULL OR after_last IS NULL OR after_last <= first_day THEN RAISE EXCEPTION 'Choose a start month before the end month'; END IF;
  IF after_last > (first_day + interval '12 months')::date THEN RAISE EXCEPTION 'Choose up to 12 months'; END IF;
  RETURN jsonb_build_object('from', first_day, 'to', (after_last - interval '1 month')::date,
    'months', (SELECT jsonb_agg(m::date ORDER BY m) FROM generate_series(first_day, after_last - 1, interval '1 month') m),
    'rows', coalesce((
      WITH won AS (
        SELECT coalesce(c.territory_id, (SELECT l.territory_id FROM crm.leads l WHERE l.converted_deal_id = d.id LIMIT 1)) AS territory_id,
          date_trunc('month', d.closed_at)::date AS month, coalesce(d.value, 0) AS value
        FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id LEFT JOIN crm.companies c ON c.id = d.company_id
        WHERE d.tenant_id = p_tenant AND s.kind = 'won' AND d.closed_at >= first_day AND d.closed_at < after_last
      ), cells AS (
        SELECT territory_id, month, sum(value) AS won, count(*) AS deals, NULL::numeric AS target FROM won WHERE territory_id IS NOT NULL GROUP BY 1, 2
        UNION ALL
        SELECT territory_id, month, 0, 0, amount FROM crm.territory_targets WHERE tenant_id = p_tenant AND month >= first_day AND month < after_last
      )
      SELECT jsonb_agg(jsonb_build_object('territory_id', territory_id, 'month', month, 'won', won, 'deals', deals, 'target', target))
      FROM (SELECT territory_id, month, sum(won) AS won, sum(deals) AS deals, max(target) AS target FROM cells GROUP BY 1, 2) x
    ), '[]'::jsonb),
    'unplaced_won', (SELECT coalesce(sum(coalesce(d.value, 0)), 0) FROM crm.deals d JOIN crm.stages s ON s.id = d.stage_id
      LEFT JOIN crm.companies c ON c.id = d.company_id
      WHERE d.tenant_id = p_tenant AND s.kind = 'won' AND d.closed_at >= first_day AND d.closed_at < after_last
        AND coalesce(c.territory_id, (SELECT l.territory_id FROM crm.leads l WHERE l.converted_deal_id = d.id LIMIT 1)) IS NULL)
  );
END $$;

REVOKE ALL ON FUNCTION crm.territories_require(UUID, BOOLEAN), crm.lead_facts(crm.leads), crm.company_facts(crm.companies),
  crm.territory_match(UUID, JSONB), crm.territory_owner(UUID, UUID, BOOLEAN), crm.route_facts(UUID, JSONB, UUID, BOOLEAN, BOOLEAN),
  crm.route_company(), crm.territories_overview(UUID), crm.save_territory(UUID, JSONB), crm.delete_territory(UUID, UUID),
  crm.test_territory_routing(UUID, JSONB), crm.rerun_territory_routing(UUID, TEXT), crm.save_territory_targets(UUID, DATE, JSONB),
  crm.territory_performance(UUID, DATE, DATE)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION crm.territories_overview(UUID), crm.save_territory(UUID, JSONB), crm.delete_territory(UUID, UUID),
  crm.test_territory_routing(UUID, JSONB), crm.rerun_territory_routing(UUID, TEXT), crm.save_territory_targets(UUID, DATE, JSONB),
  crm.territory_performance(UUID, DATE, DATE)
  TO authenticated;
