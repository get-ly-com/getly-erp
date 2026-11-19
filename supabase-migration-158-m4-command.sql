-- Mission 4: the universal command center.
-- Every command typed or spoken into Ctrl+K is logged so the parser can learn which phrases
-- people use. The log is private: each person sees and changes only their own rows, inside a
-- company they belong to. The log holds what was asked and what the palette planned; it never
-- holds document data, and nothing here saves, sends or pays anything.

CREATE TABLE IF NOT EXISTS core.command_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id uuid NOT NULL DEFAULT auth.uid(),
  text text NOT NULL CHECK (char_length(text) BETWEEN 1 AND 500),
  intent text NOT NULL CHECK (intent IN ('navigate', 'answer', 'prepare', 'search', 'unknown')),
  plan jsonb NOT NULL DEFAULT '{}'::jsonb,
  source text NOT NULL DEFAULT 'local' CHECK (source IN ('local', 'model', 'voice_local', 'voice_model')),
  ms integer CHECK (ms IS NULL OR ms BETWEEN 0 AND 600000),
  outcome text NOT NULL DEFAULT 'planned' CHECK (outcome IN ('planned', 'opened', 'answered', 'dismissed', 'failed')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS command_log_user_idx ON core.command_log (tenant_id, user_id, created_at DESC);

ALTER TABLE core.command_log ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS command_log_own ON core.command_log;
CREATE POLICY command_log_own ON core.command_log FOR SELECT TO authenticated
  USING (user_id = auth.uid() AND EXISTS (
    SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = command_log.tenant_id AND m.user_id = auth.uid()));
REVOKE ALL ON core.command_log FROM PUBLIC, anon;
GRANT SELECT ON core.command_log TO authenticated;

CREATE OR REPLACE FUNCTION core.command_member(p_tenant uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'You are not a member of this company' USING ERRCODE = '42501';
  END IF;
END $$;

-- Log one command; returns its id so the outcome can be added afterwards
CREATE OR REPLACE FUNCTION core.log_command(p_tenant uuid, p_text text, p_intent text, p_plan jsonb DEFAULT '{}'::jsonb,
  p_source text DEFAULT 'local', p_ms integer DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid;
BEGIN
  PERFORM core.command_member(p_tenant);
  IF coalesce(btrim(p_text), '') = '' THEN RAISE EXCEPTION 'Type a command first'; END IF;
  INSERT INTO core.command_log (tenant_id, user_id, text, intent, plan, source, ms)
  VALUES (p_tenant, auth.uid(), left(btrim(p_text), 500),
    CASE WHEN p_intent IN ('navigate', 'answer', 'prepare', 'search') THEN p_intent ELSE 'unknown' END,
    CASE WHEN jsonb_typeof(p_plan) = 'object' AND pg_column_size(p_plan) < 8000 THEN p_plan ELSE '{}'::jsonb END,
    CASE WHEN p_source IN ('local', 'model', 'voice_local', 'voice_model') THEN p_source ELSE 'local' END,
    CASE WHEN p_ms BETWEEN 0 AND 600000 THEN p_ms END)
  RETURNING id INTO v_id;
  -- Keep the newest 500 per person per company
  DELETE FROM core.command_log WHERE id IN (
    SELECT id FROM core.command_log WHERE tenant_id = p_tenant AND user_id = auth.uid()
    ORDER BY created_at DESC OFFSET 500);
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION core.command_outcome(p_tenant uuid, p_id uuid, p_outcome text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM core.command_member(p_tenant);
  IF p_outcome NOT IN ('opened', 'answered', 'dismissed', 'failed') THEN RAISE EXCEPTION 'Unknown outcome'; END IF;
  UPDATE core.command_log SET outcome = p_outcome, updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant AND user_id = auth.uid();
END $$;

-- The person's own recent commands, for "Recent" suggestions
CREATE OR REPLACE FUNCTION core.my_commands(p_tenant uuid, p_limit integer DEFAULT 8)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM core.command_member(p_tenant);
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('text', text, 'intent', intent, 'at', at) ORDER BY at DESC)
    FROM (SELECT DISTINCT ON (lower(text)) text, intent, created_at AS at FROM core.command_log
          WHERE tenant_id = p_tenant AND user_id = auth.uid() AND outcome IN ('opened', 'answered')
          ORDER BY lower(text), created_at DESC) r
    LIMIT least(greatest(coalesce(p_limit, 8), 1), 25)), '[]'::jsonb);
END $$;

-- The person's own response times by source (p50 and p90 in ms), for measuring local against model
CREATE OR REPLACE FUNCTION core.command_stats(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM core.command_member(p_tenant);
  RETURN coalesce((SELECT jsonb_object_agg(source, jsonb_build_object(
      'commands', n, 'p50_ms', p50, 'p90_ms', p90))
    FROM (SELECT source, count(*) n,
            round(percentile_cont(0.5) WITHIN GROUP (ORDER BY ms))::int p50,
            round(percentile_cont(0.9) WITHIN GROUP (ORDER BY ms))::int p90
          FROM core.command_log WHERE tenant_id = p_tenant AND user_id = auth.uid() AND ms IS NOT NULL
          GROUP BY source) s), '{}'::jsonb);
END $$;

REVOKE ALL ON FUNCTION core.command_member(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.log_command(uuid, text, text, jsonb, text, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.command_outcome(uuid, uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.my_commands(uuid, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION core.command_stats(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.command_member(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION core.log_command(uuid, text, text, jsonb, text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION core.command_outcome(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION core.my_commands(uuid, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION core.command_stats(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
