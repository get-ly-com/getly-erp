-- 323: Insurers (pack insurer): rating engine, online quotes, policyholder web page. Run after 192b.
-- Rating: each product has a base rate per 1,000 of sum insured per year and a minimum premium. Rating questions
-- (for example "Building type" with options and a factor each) multiply the rate. Premium =
--   max(sum insured / 1000 x base rate x product of chosen factors x months / 12, minimum premium)
-- Quotes: staff quote from the screen; the public quote page (a link per company) lets anyone price products marked
-- "online", leave their details and accept. Accepted quotes are turned into policies by staff (issue_policy).
-- Policyholder page: a private link per insured shows their policies, instalments (with a pay link when card payments
-- are on) and claims, and lets them report a new claim.

ALTER TABLE accounting.ins_products ADD COLUMN IF NOT EXISTS base_rate numeric NOT NULL DEFAULT 0 CHECK (base_rate >= 0);
ALTER TABLE accounting.ins_products ADD COLUMN IF NOT EXISTS min_premium numeric NOT NULL DEFAULT 0 CHECK (min_premium >= 0);
ALTER TABLE accounting.ins_products ADD COLUMN IF NOT EXISTS online boolean NOT NULL DEFAULT false;
ALTER TABLE accounting.ins_products ADD COLUMN IF NOT EXISTS description text CHECK (length(description) <= 1000);

CREATE TABLE accounting.ins_rating_factors (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  product_id uuid NOT NULL REFERENCES accounting.ins_products(id) ON DELETE CASCADE,
  question text NOT NULL CHECK (length(btrim(question)) BETWEEN 1 AND 160),
  options jsonb NOT NULL,   -- [{label, factor}]
  sort int NOT NULL DEFAULT 0
);
CREATE INDEX ON accounting.ins_rating_factors (product_id);

CREATE TABLE accounting.ins_portal_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  quote_token text UNIQUE,
  quote_days int NOT NULL DEFAULT 30 CHECK (quote_days BETWEEN 1 AND 365),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE accounting.ins_quotes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  number int NOT NULL,
  product_id uuid NOT NULL REFERENCES accounting.ins_products(id),
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 160),
  email text CHECK (email IS NULL OR email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  phone text CHECK (length(phone) <= 40),
  contact_id uuid REFERENCES crm.contacts(id),
  sum_insured numeric NOT NULL CHECK (sum_insured > 0),
  term_months int NOT NULL,
  answers jsonb NOT NULL DEFAULT '{}',
  breakdown jsonb NOT NULL,
  premium numeric NOT NULL CHECK (premium > 0),
  valid_until date NOT NULL,
  status text NOT NULL DEFAULT 'quoted' CHECK (status IN ('quoted', 'accepted', 'converted', 'declined')),
  source text NOT NULL DEFAULT 'staff' CHECK (source IN ('staff', 'online')),
  token text NOT NULL UNIQUE DEFAULT encode(extensions.gen_random_bytes(24), 'hex'),
  policy_id uuid REFERENCES accounting.ins_policies(id),
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, number)
);

CREATE TABLE accounting.ins_portal_links (
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  contact_id uuid NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  token text NOT NULL UNIQUE,
  active boolean NOT NULL DEFAULT true,
  last_seen timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, contact_id)
);

ALTER TABLE accounting.ins_claims ADD COLUMN IF NOT EXISTS source text NOT NULL DEFAULT 'staff';

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['ins_rating_factors', 'ins_portal_settings', 'ins_quotes', 'ins_portal_links'] LOOP
    EXECUTE format('ALTER TABLE accounting.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON accounting.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('CREATE POLICY members_read ON accounting.%I FOR SELECT TO authenticated USING (tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid()))', t);
  END LOOP;
END $$;

-- Pay-now token for an invoice when the company takes card payments (no sign-in check: callers are portal functions
-- that already proved the link). NULL when card payments are off or nothing is owed.
CREATE OR REPLACE FUNCTION accounting.ind_pay_token(p_tenant uuid, p_invoice uuid)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE i accounting.invoices; v text;
BEGIN
  SELECT * INTO i FROM accounting.invoices WHERE id = p_invoice AND tenant_id = p_tenant;
  IF NOT FOUND OR i.status NOT IN ('sent', 'partial') OR i.amount - i.amount_paid - coalesce(i.amount_credited, 0) <= 0 THEN RETURN NULL; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.settings s JOIN accounting.accounts a ON a.id = s.online_payment_account_id AND a.tenant_id = s.tenant_id
                 WHERE s.tenant_id = p_tenant AND a.is_cash AND a.is_active) THEN RETURN NULL; END IF;
  SELECT token INTO v FROM accounting.payment_links WHERE invoice_id = p_invoice;
  IF v IS NULL THEN
    INSERT INTO accounting.payment_links (tenant_id, invoice_id, token) VALUES (p_tenant, p_invoice, encode(extensions.gen_random_bytes(32), 'hex')) ON CONFLICT (invoice_id) DO NOTHING;
    SELECT token INTO v FROM accounting.payment_links WHERE invoice_id = p_invoice;
  END IF;
  RETURN v;
END;
$$;

-- Rating -----------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.ins_rate_internal(p_product uuid, p_sum numeric, p_answers jsonb, p_months int)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE pr accounting.ins_products; f record; v_factor numeric := 1; v_opt jsonb; lines jsonb := '[]'; v_months int; v_raw numeric; v_prem numeric;
BEGIN
  SELECT * INTO pr FROM accounting.ins_products WHERE id = p_product;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a product'; END IF;
  IF pr.base_rate <= 0 THEN RAISE EXCEPTION 'This product has no rate yet'; END IF;
  IF p_sum IS NULL OR p_sum <= 0 THEN RAISE EXCEPTION 'Enter the amount to insure'; END IF;
  v_months := coalesce(p_months, pr.term_months);
  FOR f IN SELECT * FROM accounting.ins_rating_factors WHERE product_id = p_product ORDER BY sort, question LOOP
    SELECT o INTO v_opt FROM jsonb_array_elements(f.options) o WHERE o->>'label' = coalesce(p_answers->>f.id::text, p_answers->>f.question);
    IF v_opt IS NULL THEN RAISE EXCEPTION 'Answer: %', f.question; END IF;
    v_factor := v_factor * (v_opt->>'factor')::numeric;
    lines := lines || jsonb_build_object('question', f.question, 'answer', v_opt->>'label', 'factor', (v_opt->>'factor')::numeric);
  END LOOP;
  v_raw := round(p_sum / 1000 * pr.base_rate * v_factor * v_months / 12, 2);
  v_prem := greatest(v_raw, pr.min_premium);
  RETURN jsonb_build_object('base_rate', pr.base_rate, 'factors', lines, 'factor', round(v_factor, 6), 'months', v_months, 'calculated', v_raw,
    'minimum', pr.min_premium, 'premium', v_prem);
END;
$$;

-- p_data: {base_rate, min_premium, online, description, factors:[{question, options:[{label, factor}]}]}
CREATE OR REPLACE FUNCTION accounting.save_ins_rating(p_tenant uuid, p_product uuid, p_data jsonb)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE f jsonb; i int := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.ins_products WHERE id = p_product AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'Product not found'; END IF;
  IF coalesce(nullif(p_data->>'base_rate', '')::numeric, -1) < 0 THEN RAISE EXCEPTION 'Enter the base rate per 1,000 insured'; END IF;
  UPDATE accounting.ins_products SET base_rate = (p_data->>'base_rate')::numeric, min_premium = coalesce(nullif(p_data->>'min_premium', '')::numeric, 0),
    online = coalesce((p_data->>'online')::boolean, online), description = CASE WHEN p_data ? 'description' THEN nullif(btrim(left(p_data->>'description', 1000)), '') ELSE description END
    WHERE id = p_product;
  IF p_data ? 'factors' THEN
    DELETE FROM accounting.ins_rating_factors WHERE product_id = p_product;
    FOR f IN SELECT * FROM jsonb_array_elements(p_data->'factors') LOOP
      i := i + 1;
      IF btrim(coalesce(f->>'question', '')) = '' OR jsonb_typeof(f->'options') <> 'array' OR jsonb_array_length(f->'options') = 0 THEN
        RAISE EXCEPTION 'Each rating question needs a name and at least one option';
      END IF;
      IF EXISTS (SELECT 1 FROM jsonb_array_elements(f->'options') o WHERE btrim(coalesce(o->>'label', '')) = '' OR coalesce((o->>'factor')::numeric, -1) < 0) THEN
        RAISE EXCEPTION 'Each option of "%" needs a label and a factor of zero or more', f->>'question';
      END IF;
      INSERT INTO accounting.ins_rating_factors (tenant_id, product_id, question, options, sort)
        VALUES (p_tenant, p_product, btrim(left(f->>'question', 160)),
          (SELECT jsonb_agg(jsonb_build_object('label', btrim(o->>'label'), 'factor', (o->>'factor')::numeric)) FROM jsonb_array_elements(f->'options') o), i);
    END LOOP;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ins_quote_insert(p_tenant uuid, p_data jsonb, p_source text)
 RETURNS accounting.ins_quotes LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE pr accounting.ins_products; rate jsonb; q accounting.ins_quotes; v_num int; v_days int;
BEGIN
  SELECT * INTO pr FROM accounting.ins_products WHERE id = nullif(p_data->>'product_id', '')::uuid AND tenant_id = p_tenant AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose a product'; END IF;
  IF p_source = 'online' AND NOT pr.online THEN RAISE EXCEPTION 'This product can’t be quoted online'; END IF;
  IF btrim(coalesce(p_data->>'name', '')) = '' THEN RAISE EXCEPTION 'Enter your name'; END IF;
  IF p_source = 'online' AND coalesce(p_data->>'email', '') !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  rate := accounting.ins_rate_internal(pr.id, round(nullif(p_data->>'sum_insured', '')::numeric, 2), coalesce(p_data->'answers', '{}'), pr.term_months);
  SELECT coalesce((SELECT quote_days FROM accounting.ins_portal_settings WHERE tenant_id = p_tenant), 30) INTO v_days;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 32301));
  SELECT coalesce(max(number), 0) + 1 INTO v_num FROM accounting.ins_quotes WHERE tenant_id = p_tenant;
  INSERT INTO accounting.ins_quotes (tenant_id, number, product_id, name, email, phone, contact_id, sum_insured, term_months, answers, breakdown, premium, valid_until, source)
    VALUES (p_tenant, v_num, pr.id, btrim(left(p_data->>'name', 160)), nullif(lower(btrim(p_data->>'email')), ''), nullif(btrim(left(p_data->>'phone', 40)), ''),
      (SELECT id FROM crm.contacts WHERE id = nullif(p_data->>'contact_id', '')::uuid AND tenant_id = p_tenant),
      round((p_data->>'sum_insured')::numeric, 2), pr.term_months, coalesce(p_data->'answers', '{}'), rate, (rate->>'premium')::numeric, current_date + v_days, p_source)
    RETURNING * INTO q;
  RETURN q;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ins_quote_create(p_tenant uuid, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE q accounting.ins_quotes;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  q := accounting.ins_quote_insert(p_tenant, p_data, 'staff');
  RETURN jsonb_build_object('id', q.id, 'number', q.number, 'premium', q.premium, 'valid_until', q.valid_until, 'breakdown', q.breakdown);
END;
$$;

-- Turns an accepted (or quoted) quote into a policy. Creates the contact from the quote details if needed.
CREATE OR REPLACE FUNCTION accounting.ins_quote_convert(p_tenant uuid, p_quote uuid, p_start date, p_instalments int)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE q accounting.ins_quotes; v_contact uuid; v_policy uuid;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO q FROM accounting.ins_quotes WHERE id = p_quote AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Quote not found'; END IF;
  IF q.status NOT IN ('quoted', 'accepted') THEN RAISE EXCEPTION 'This quote is already %', q.status; END IF;
  IF q.valid_until < current_date THEN RAISE EXCEPTION 'This quote ran out on %. Make a new quote.', q.valid_until; END IF;
  v_contact := q.contact_id;
  IF v_contact IS NULL AND q.email IS NOT NULL THEN SELECT id INTO v_contact FROM crm.contacts WHERE tenant_id = p_tenant AND lower(email) = q.email ORDER BY created_at LIMIT 1; END IF;
  IF v_contact IS NULL THEN
    INSERT INTO crm.contacts (tenant_id, name, email, phone, source) VALUES (p_tenant, q.name, q.email, q.phone, 'insurance quote') RETURNING id INTO v_contact;
  END IF;
  v_policy := accounting.issue_policy(p_tenant, jsonb_build_object('product_id', q.product_id, 'contact_id', v_contact, 'start_date', coalesce(p_start, current_date),
    'premium', q.premium, 'sum_insured', q.sum_insured, 'instalments', coalesce(p_instalments, 1), 'notes', 'From quote ' || q.number));
  UPDATE accounting.ins_quotes SET status = 'converted', policy_id = v_policy, contact_id = v_contact WHERE id = q.id;
  RETURN v_policy;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ins_quote_decline(p_tenant uuid, p_quote uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE accounting.ins_quotes SET status = 'declined' WHERE id = p_quote AND tenant_id = p_tenant AND status IN ('quoted', 'accepted');
  IF NOT FOUND THEN RAISE EXCEPTION 'Open quote not found'; END IF;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ins_portal_settings_save(p_tenant uuid, p_data jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  INSERT INTO accounting.ins_portal_settings (tenant_id) VALUES (p_tenant) ON CONFLICT DO NOTHING;
  UPDATE accounting.ins_portal_settings SET quote_days = coalesce(nullif(p_data->>'quote_days', '')::int, quote_days),
    quote_token = CASE WHEN (p_data->>'publish')::boolean IS TRUE AND quote_token IS NULL THEN encode(extensions.gen_random_bytes(24), 'hex')
                       WHEN (p_data->>'publish')::boolean IS FALSE THEN NULL ELSE quote_token END, updated_at = now()
  WHERE tenant_id = p_tenant;
  RETURN (SELECT to_jsonb(s) - 'tenant_id' FROM accounting.ins_portal_settings s WHERE tenant_id = p_tenant);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.policyholder_link(p_tenant uuid, p_contact uuid, p_active boolean)
 RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v text;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF NOT EXISTS (SELECT 1 FROM accounting.ins_policies WHERE contact_id = p_contact AND tenant_id = p_tenant) THEN RAISE EXCEPTION 'This person has no policies'; END IF;
  IF NOT coalesce(p_active, true) THEN UPDATE accounting.ins_portal_links SET active = false WHERE tenant_id = p_tenant AND contact_id = p_contact; RETURN NULL; END IF;
  INSERT INTO accounting.ins_portal_links (tenant_id, contact_id, token) VALUES (p_tenant, p_contact, encode(extensions.gen_random_bytes(24), 'hex'))
    ON CONFLICT (tenant_id, contact_id) DO UPDATE SET active = true, token = CASE WHEN accounting.ins_portal_links.active THEN accounting.ins_portal_links.token ELSE EXCLUDED.token END;
  SELECT token INTO v FROM accounting.ins_portal_links WHERE tenant_id = p_tenant AND contact_id = p_contact;
  RETURN v;
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ins_quotes_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'is_manager', accounting.fin_is_manager(p_tenant),
    'portal', (SELECT to_jsonb(s) - 'tenant_id' FROM accounting.ins_portal_settings s WHERE tenant_id = p_tenant),
    'products', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'line', p.line, 'term_months', p.term_months, 'base_rate', p.base_rate,
        'min_premium', p.min_premium, 'online', p.online, 'description', p.description, 'active', p.active,
        'factors', coalesce((SELECT jsonb_agg(jsonb_build_object('id', f.id, 'question', f.question, 'options', f.options) ORDER BY f.sort) FROM accounting.ins_rating_factors f WHERE f.product_id = p.id), '[]')) ORDER BY p.name)
      FROM accounting.ins_products p WHERE p.tenant_id = p_tenant), '[]'),
    'quotes', coalesce((SELECT jsonb_agg(jsonb_build_object('id', q.id, 'number', q.number, 'product', p.name, 'name', q.name, 'email', q.email, 'phone', q.phone,
        'sum_insured', q.sum_insured, 'premium', q.premium, 'valid_until', q.valid_until, 'status', q.status, 'source', q.source, 'breakdown', q.breakdown,
        'policy_id', q.policy_id, 'created_at', q.created_at) ORDER BY q.number DESC)
      FROM (SELECT * FROM accounting.ins_quotes WHERE tenant_id = p_tenant ORDER BY number DESC LIMIT 300) q JOIN accounting.ins_products p ON p.id = q.product_id), '[]'),
    'holders', coalesce((SELECT jsonb_agg(jsonb_build_object('contact_id', c.id, 'name', c.name, 'email', c.email,
        'policies', (SELECT count(*) FROM accounting.ins_policies x WHERE x.contact_id = c.id AND x.tenant_id = p_tenant),
        'link', (SELECT CASE WHEN l.active THEN l.token END FROM accounting.ins_portal_links l WHERE l.contact_id = c.id AND l.tenant_id = p_tenant)) ORDER BY c.name)
      FROM crm.contacts c WHERE c.tenant_id = p_tenant AND EXISTS (SELECT 1 FROM accounting.ins_policies x WHERE x.contact_id = c.id AND x.tenant_id = p_tenant)), '[]'),
    'web_claims', coalesce((SELECT jsonb_agg(jsonb_build_object('number', k.number, 'policy', p.number, 'description', k.description, 'notified_on', k.notified_on, 'status', k.status) ORDER BY k.number DESC)
      FROM accounting.ins_claims k JOIN accounting.ins_policies p ON p.id = k.policy_id WHERE k.tenant_id = p_tenant AND k.source = 'portal'), '[]'));
END;
$$;

-- Public (no sign-in) --------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION accounting.ins_public_catalog(p_token text)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s accounting.ins_portal_settings;
BEGIN
  SELECT * INTO s FROM accounting.ins_portal_settings WHERE quote_token = p_token AND length(p_token) >= 40;
  IF NOT FOUND THEN RAISE EXCEPTION 'This quote page isn’t available'; END IF;
  RETURN jsonb_build_object('company', (SELECT name FROM public.tenants WHERE id = s.tenant_id), 'currency', accounting.base_currency(s.tenant_id),
    'products', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'line', p.line, 'term_months', p.term_months, 'description', p.description,
        'questions', coalesce((SELECT jsonb_agg(jsonb_build_object('id', f.id, 'question', f.question, 'options', (SELECT jsonb_agg(o->>'label') FROM jsonb_array_elements(f.options) o)) ORDER BY f.sort)
          FROM accounting.ins_rating_factors f WHERE f.product_id = p.id), '[]')) ORDER BY p.name)
      FROM accounting.ins_products p WHERE p.tenant_id = s.tenant_id AND p.active AND p.online AND p.base_rate > 0), '[]'));
END;
$$;

-- p_data: {product_id, sum_insured, answers:{question_id: label}, name, email, phone}. Pass p_save=false for a price only.
CREATE OR REPLACE FUNCTION accounting.ins_public_quote(p_token text, p_data jsonb, p_save boolean)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE s accounting.ins_portal_settings; q accounting.ins_quotes; rate jsonb;
BEGIN
  SELECT * INTO s FROM accounting.ins_portal_settings WHERE quote_token = p_token AND length(p_token) >= 40;
  IF NOT FOUND THEN RAISE EXCEPTION 'This quote page isn’t available'; END IF;
  IF NOT EXISTS (SELECT 1 FROM accounting.ins_products WHERE id = nullif(p_data->>'product_id', '')::uuid AND tenant_id = s.tenant_id AND active AND online) THEN
    RAISE EXCEPTION 'Choose a product';
  END IF;
  IF NOT coalesce(p_save, false) THEN
    rate := accounting.ins_rate_internal((p_data->>'product_id')::uuid, round(nullif(p_data->>'sum_insured', '')::numeric, 2), coalesce(p_data->'answers', '{}'), NULL);
    RETURN jsonb_build_object('premium', rate->'premium', 'months', rate->'months');
  END IF;
  IF (SELECT count(*) FROM accounting.ins_quotes WHERE tenant_id = s.tenant_id AND source = 'online' AND created_at > now() - interval '1 hour') >= 200 THEN
    RAISE EXCEPTION 'Too many quotes right now. Please try again later.';
  END IF;
  q := accounting.ins_quote_insert(s.tenant_id, p_data - 'contact_id', 'online');
  RETURN jsonb_build_object('number', q.number, 'premium', q.premium, 'valid_until', q.valid_until, 'quote_token', q.token);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ins_public_accept(p_quote_token text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE q accounting.ins_quotes;
BEGIN
  SELECT * INTO q FROM accounting.ins_quotes WHERE token = p_quote_token AND length(p_quote_token) >= 40 FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Quote not found'; END IF;
  IF q.valid_until < current_date THEN RAISE EXCEPTION 'This quote has run out. Please ask for a new one.'; END IF;
  IF q.status = 'quoted' THEN UPDATE accounting.ins_quotes SET status = 'accepted' WHERE id = q.id; END IF;
  RETURN jsonb_build_object('number', q.number, 'status', CASE WHEN q.status = 'quoted' THEN 'accepted' ELSE q.status END);
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ins_policyholder_portal(p_token text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE l accounting.ins_portal_links;
BEGIN
  SELECT * INTO l FROM accounting.ins_portal_links WHERE token = p_token AND active AND length(p_token) >= 40;
  IF NOT FOUND THEN RAISE EXCEPTION 'This link isn’t valid any more. Ask us for a new one.'; END IF;
  UPDATE accounting.ins_portal_links SET last_seen = now() WHERE token = p_token;
  RETURN jsonb_build_object(
    'company', (SELECT name FROM public.tenants WHERE id = l.tenant_id),
    'insured', (SELECT name FROM crm.contacts WHERE id = l.contact_id),
    'currency', accounting.base_currency(l.tenant_id),
    'policies', coalesce((SELECT jsonb_agg(jsonb_build_object('id', p.id, 'number', p.number, 'product', pr.name, 'start_date', p.start_date, 'end_date', p.end_date,
        'sum_insured', p.sum_insured, 'premium', p.premium, 'status', p.status,
        'instalments', coalesce((SELECT jsonb_agg(jsonb_build_object('n', s.n, 'due_date', s.due_date, 'amount', s.amount, 'cancelled', s.cancelled,
            'invoice', i.invoice_number, 'paid', i.status = 'paid', 'pay_token', CASE WHEN i.id IS NOT NULL THEN accounting.ind_pay_token(l.tenant_id, i.id) END) ORDER BY s.n)
          FROM accounting.ins_premium_schedule s LEFT JOIN accounting.invoices i ON i.id = s.invoice_id WHERE s.policy_id = p.id), '[]')) ORDER BY p.number DESC)
      FROM accounting.ins_policies p JOIN accounting.ins_products pr ON pr.id = p.product_id WHERE p.tenant_id = l.tenant_id AND p.contact_id = l.contact_id), '[]'),
    'claims', coalesce((SELECT jsonb_agg(jsonb_build_object('number', k.number, 'policy', p.number, 'loss_date', k.loss_date, 'description', k.description,
        'status', k.status, 'paid_amount', k.paid_amount, 'paid_on', k.paid_on) ORDER BY k.number DESC)
      FROM accounting.ins_claims k JOIN accounting.ins_policies p ON p.id = k.policy_id WHERE p.contact_id = l.contact_id AND k.tenant_id = l.tenant_id), '[]'));
END;
$$;

CREATE OR REPLACE FUNCTION accounting.ins_portal_claim(p_token text, p_data jsonb)
 RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE l accounting.ins_portal_links; p accounting.ins_policies; v_num int; v_loss date := nullif(p_data->>'loss_date', '')::date;
BEGIN
  SELECT * INTO l FROM accounting.ins_portal_links WHERE token = p_token AND active AND length(p_token) >= 40;
  IF NOT FOUND THEN RAISE EXCEPTION 'This link isn’t valid'; END IF;
  SELECT * INTO p FROM accounting.ins_policies WHERE id = nullif(p_data->>'policy_id', '')::uuid AND tenant_id = l.tenant_id AND contact_id = l.contact_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose your policy'; END IF;
  IF v_loss IS NULL OR v_loss > current_date THEN RAISE EXCEPTION 'Enter the date it happened'; END IF;
  IF v_loss < p.start_date OR v_loss > p.end_date OR (p.status = 'cancelled' AND v_loss > p.cancelled_on) THEN RAISE EXCEPTION 'That date is outside your cover'; END IF;
  IF length(btrim(coalesce(p_data->>'description', ''))) < 10 THEN RAISE EXCEPTION 'Tell us what happened (a sentence or two)'; END IF;
  IF (SELECT count(*) FROM accounting.ins_claims WHERE policy_id = p.id AND source = 'portal' AND created_at > now() - interval '1 day') >= 3 THEN
    RAISE EXCEPTION 'You have already reported claims today. We will be in touch.';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(l.tenant_id::text, 19207));
  SELECT coalesce(max(number), 0) + 1 INTO v_num FROM accounting.ins_claims WHERE tenant_id = l.tenant_id;
  INSERT INTO accounting.ins_claims (tenant_id, number, policy_id, loss_date, notified_on, description, claimed_amount, source, created_by)
    VALUES (l.tenant_id, v_num, p.id, v_loss, current_date, btrim(left(p_data->>'description', 2000)),
      greatest(round(nullif(p_data->>'claimed_amount', '')::numeric, 2), 0), 'portal', NULL);
  RETURN v_num;
END;
$$;

REVOKE ALL ON FUNCTION accounting.ind_pay_token(uuid, uuid), accounting.ins_rate_internal(uuid, numeric, jsonb, integer),
  accounting.ins_quote_insert(uuid, jsonb, text) FROM PUBLIC, anon, authenticated;
DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['save_ins_rating(uuid,uuid,jsonb)', 'ins_quote_create(uuid,jsonb)', 'ins_quote_convert(uuid,uuid,date,integer)',
    'ins_quote_decline(uuid,uuid)', 'ins_portal_settings_save(uuid,jsonb)', 'policyholder_link(uuid,uuid,boolean)', 'ins_quotes_overview(uuid)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO authenticated', f);
  END LOOP;
  FOREACH f IN ARRAY ARRAY['ins_public_catalog(text)', 'ins_public_quote(text,jsonb,boolean)', 'ins_public_accept(text)', 'ins_policyholder_portal(text)', 'ins_portal_claim(text,jsonb)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION accounting.%s FROM PUBLIC', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION accounting.%s TO anon, authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
