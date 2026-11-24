-- 1515: saved "Your current tools vs Get-ly" savings quotes (Discovery → Savings calculator).
--
-- Get-ly's own sales tool. The salesperson types the prospect's current costs and the quoted Get-ly
-- price; the page works the sums by rules. This table only keeps a copy of what was typed and the
-- totals shown, so a quote can be reopened, printed or sent again. Get-ly prices are never stored as
-- defaults anywhere: each row holds only what one salesperson typed for one prospect.
--
-- Access: members of the company can list and open quotes; anyone but a viewer can save or remove one.
-- Every call goes through access.check, so the Access Brain gates (migrations 127-135) apply. The guards
-- are named require_* so access.caller_key skips them and keys the gate on the outer function.

CREATE TABLE IF NOT EXISTS discovery.savings_quotes (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  prospect    text NOT NULL CHECK (length(btrim(prospect)) BETWEEN 1 AND 200),
  currency    text NOT NULL DEFAULT 'USD' CHECK (currency ~ '^[A-Z]{3}$'),
  inputs      jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(inputs) = 'object' AND pg_column_size(inputs) < 65536),
  summary     jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(summary) = 'object' AND pg_column_size(summary) < 16384),
  created_by  uuid DEFAULT auth.uid(),
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_by  uuid,
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS savings_quotes_tenant_idx ON discovery.savings_quotes (tenant_id, updated_at DESC);

-- Read only through the functions below
ALTER TABLE discovery.savings_quotes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON discovery.savings_quotes FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION discovery.require_savings_reader(p_tenant uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, false,
    EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()),
    'Not found');
END;
$$;

CREATE OR REPLACE FUNCTION discovery.require_savings_writer(p_tenant uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM access.check(p_tenant, false,
    EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role <> 'viewer'),
    'Only people who can edit can save quotes');
END;
$$;

CREATE OR REPLACE FUNCTION discovery.savings_quote_json(q discovery.savings_quotes) RETURNS json
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT json_build_object(
    'id', q.id, 'prospect', q.prospect, 'currency', q.currency, 'inputs', q.inputs, 'summary', q.summary,
    'created_at', q.created_at, 'updated_at', q.updated_at,
    'created_by', (SELECT u.email FROM auth.users u WHERE u.id = q.created_by));
$$;

-- Newest first, at most 200
CREATE OR REPLACE FUNCTION discovery.savings_quotes_list(p_tenant uuid) RETURNS json
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM discovery.require_savings_reader(p_tenant);
  RETURN (SELECT coalesce(json_agg(discovery.savings_quote_json(q) ORDER BY q.updated_at DESC), '[]'::json)
    FROM (SELECT * FROM discovery.savings_quotes x WHERE x.tenant_id = p_tenant ORDER BY x.updated_at DESC LIMIT 200) q);
END;
$$;

-- New quote when p_id is null, otherwise updates that quote (same company only)
CREATE OR REPLACE FUNCTION discovery.savings_quote_save(
  p_tenant uuid, p_id uuid DEFAULT NULL, p_prospect text DEFAULT NULL, p_currency text DEFAULT 'USD',
  p_inputs jsonb DEFAULT '{}'::jsonb, p_summary jsonb DEFAULT '{}'::jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE q discovery.savings_quotes; v_currency text := upper(btrim(coalesce(p_currency, 'USD')));
BEGIN
  PERFORM discovery.require_savings_writer(p_tenant);
  IF coalesce(btrim(p_prospect), '') = '' THEN RAISE EXCEPTION 'Give the prospect a name first'; END IF;
  IF v_currency !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Use a three-letter currency code, like USD or GBP'; END IF;
  IF p_inputs IS NULL OR jsonb_typeof(p_inputs) <> 'object' THEN RAISE EXCEPTION 'The quote details are missing'; END IF;
  IF p_summary IS NULL OR jsonb_typeof(p_summary) <> 'object' THEN RAISE EXCEPTION 'The quote totals are missing'; END IF;

  IF p_id IS NULL THEN
    INSERT INTO discovery.savings_quotes (tenant_id, prospect, currency, inputs, summary, created_by)
      VALUES (p_tenant, left(btrim(p_prospect), 200), v_currency, p_inputs, p_summary, auth.uid())
      RETURNING * INTO q;
  ELSE
    UPDATE discovery.savings_quotes x
       SET prospect = left(btrim(p_prospect), 200), currency = v_currency, inputs = p_inputs, summary = p_summary,
           updated_by = auth.uid(), updated_at = now()
     WHERE x.id = p_id AND x.tenant_id = p_tenant
     RETURNING * INTO q;
    IF q.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  END IF;
  RETURN discovery.savings_quote_json(q);
END;
$$;

CREATE OR REPLACE FUNCTION discovery.savings_quote_remove(p_tenant uuid, p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM discovery.require_savings_writer(p_tenant);
  DELETE FROM discovery.savings_quotes x WHERE x.id = p_id AND x.tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
END;
$$;

REVOKE ALL ON FUNCTION discovery.require_savings_reader(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION discovery.require_savings_writer(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION discovery.savings_quote_json(discovery.savings_quotes) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION discovery.savings_quotes_list(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION discovery.savings_quote_save(uuid, uuid, text, text, jsonb, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION discovery.savings_quote_remove(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION discovery.savings_quotes_list(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION discovery.savings_quote_save(uuid, uuid, text, text, jsonb, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION discovery.savings_quote_remove(uuid, uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
