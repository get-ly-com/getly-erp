-- 292: Discovery finds companies that opened recently
--
-- * prospects.opened_on: the date a company was incorporated or opened, when a source says so.
-- * settings.new_months (default 7): how far back "new" reaches.
-- * Research gets a third mode, 'new': it looks for companies that opened within new_months and
--   the database drops any result without an opened_on date inside that window.
-- * UK Companies House results fill opened_on from the registry's incorporation date.

ALTER TABLE discovery.prospects ADD COLUMN IF NOT EXISTS opened_on DATE;
ALTER TABLE discovery.settings ADD COLUMN IF NOT EXISTS new_months INT NOT NULL DEFAULT 7;
ALTER TABLE discovery.settings DROP CONSTRAINT IF EXISTS settings_new_months_check;
ALTER TABLE discovery.settings ADD CONSTRAINT settings_new_months_check CHECK (new_months BETWEEN 1 AND 36);

ALTER TABLE discovery.research_runs DROP CONSTRAINT IF EXISTS research_runs_mode_check;
ALTER TABLE discovery.research_runs ADD CONSTRAINT research_runs_mode_check CHECK (mode = ANY (ARRAY['research', 'watch', 'new']));

-- research_begin: accept 'new' and tell the route how many months count as new
DO $mig$
DECLARE def TEXT;
BEGIN
  def := pg_get_functiondef('discovery.research_begin(uuid,text,text,uuid,integer)'::regprocedure);
  IF position('new_months' IN def) > 0 THEN RETURN; END IF;
  def := replace(def, 'IF v_mode NOT IN (''research'', ''watch'') THEN', 'IF v_mode NOT IN (''research'', ''watch'', ''new'') THEN');
  def := replace(def, '''run'', v_run, ''mode'', v_mode,', '''run'', v_run, ''mode'', v_mode, ''new_months'', coalesce(s.new_months, 7),');
  IF position('new_months' IN def) = 0 OR position('''new'') THEN' IN def) = 0 THEN
    RAISE EXCEPTION 'research_begin did not match; not changed';
  END IF;
  EXECUTE def;
END $mig$;

-- research_end: keep opened_on; in 'new' runs drop anything without a date inside the window
DO $mig$
DECLARE def TEXT;
BEGIN
  def := pg_get_functiondef('discovery.research_end(uuid,uuid,integer,integer,numeric,jsonb,jsonb,text)'::regprocedure);
  IF position('v_opened' IN def) > 0 THEN RETURN; END IF;
  def := replace(def, 'v_score INT; v_contact JSONB;', 'v_score INT; v_contact JSONB; v_opened DATE; v_months INT;');
  def := replace(def, '      v_contact := discovery.company_contact(it, d);',
'      v_contact := discovery.company_contact(it, d);
      v_opened := CASE WHEN (it->>''opened_on'') ~ ''^\d{4}-\d{2}(-\d{2})?$''
        THEN (CASE WHEN length(it->>''opened_on'') = 7 THEN (it->>''opened_on'') || ''-01'' ELSE it->>''opened_on'' END)::date END;
      IF v_opened > current_date THEN v_opened := NULL; END IF;
      IF r.mode = ''new'' THEN
        SELECT coalesce(s.new_months, 7) INTO v_months FROM discovery.settings s WHERE s.tenant_id = p_tenant;
        IF v_opened IS NULL OR v_opened < (current_date - make_interval(months => coalesce(v_months, 7)))::date THEN
          n_drop := n_drop + 1; CONTINUE;
        END IF;
      END IF;');
  def := replace(def, '          contact_email = coalesce(v_contact->>''email'', contact_email),',
                      '          opened_on = coalesce(v_opened, opened_on),
          contact_email = coalesce(v_contact->>''email'', contact_email),');
  def := replace(def, 'last_checked_at, contact_email, contact_phone, contact_source)',
                      'last_checked_at, contact_email, contact_phone, contact_source, opened_on)');
  def := replace(def, 'v_contact->>''email'', v_contact->>''phone'', v_contact->>''source'')',
                      'v_contact->>''email'', v_contact->>''phone'', v_contact->>''source'', v_opened)');
  IF (length(def) - length(replace(def, 'v_opened', ''))) / length('v_opened') < 8 THEN
    RAISE EXCEPTION 'research_end did not match; not changed (count %)', (length(def) - length(replace(def, 'v_opened', ''))) / length('v_opened');
  END IF;
  EXECUTE def;
END $mig$;

-- Registry evidence that carries a creation date fills opened_on on its prospect
CREATE OR REPLACE FUNCTION discovery.opened_from_evidence() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF NEW.kind = 'registry' AND (NEW.data->>'created') ~ '^\d{4}-\d{2}-\d{2}$' AND (NEW.data->>'created')::date <= current_date THEN
    UPDATE discovery.prospects SET opened_on = (NEW.data->>'created')::date
     WHERE id = NEW.prospect_id AND opened_on IS NULL;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS prospect_evidence_opened ON discovery.prospect_evidence;
CREATE TRIGGER prospect_evidence_opened AFTER INSERT ON discovery.prospect_evidence
  FOR EACH ROW EXECUTE FUNCTION discovery.opened_from_evidence();

-- research_overview: send opened_on and the new_months setting to the page
DO $mig$
DECLARE def TEXT;
BEGIN
  def := pg_get_functiondef('discovery.research_overview(uuid)'::regprocedure);
  IF position('opened_on' IN def) > 0 THEN RETURN; END IF;
  def := replace(def, '''email'', p.contact_email,', '''opened_on'', p.opened_on, ''email'', p.contact_email,');
  def := replace(def, '''nightly'', coalesce(s.nightly, false))', '''nightly'', coalesce(s.nightly, false), ''new_months'', coalesce(s.new_months, 7))');
  IF position('opened_on' IN def) = 0 OR position('new_months' IN def) = 0 THEN RAISE EXCEPTION 'research_overview did not match; not changed'; END IF;
  EXECUTE def;
END $mig$;
