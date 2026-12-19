-- 8690 Nightly bank auto-match
-- Already there: bank rules (save_feed_rule / apply_feed_rules), match scoring (feed_candidates), sure matches
-- (feed_sure_matches, 5311) and one-click "Match all" (feed_accept_sure -> accept_feed_line). All of it ran only when
-- someone pressed a button. Added:
--   bank_auto_match_settings  per company: suggestions on (default), auto-confirm off (default)
--   bank_auto_match_runs      log of every run: rules applied, sure matches found, lines matched, skipped, failed
--   ba8690_run_tenant         one company: (auto-confirm on) apply bank rules, then accept sure matches through the
--                             SAME feed_accept_sure / accept_feed_line the screen uses, so the journal is identical
--   ba8690_run_all            nightly cron 02:15 UTC, every company with review lines
--   bank_auto_match_get / bank_auto_match_set / bank_auto_match_run_now  for the bank feeds screen
-- Auto-confirm only takes a line when feed_accept_sure's own checks pass: exact amount owed, invoice/bill number in
-- the bank text (confidence 85+), no second candidate within 25 points. Nightly also limits to lines dated in the
-- last 60 days. Anything else stays a suggestion for a person.

CREATE TABLE IF NOT EXISTS accounting.bank_auto_match_settings (
  tenant_id     uuid PRIMARY KEY,
  suggest_on    boolean NOT NULL DEFAULT true,
  auto_confirm  boolean NOT NULL DEFAULT false,
  updated_by    uuid,
  updated_at    timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE accounting.bank_auto_match_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.bank_auto_match_settings FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS accounting.bank_auto_match_runs (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id     uuid NOT NULL,
  ran_at        timestamptz NOT NULL DEFAULT now(),
  trigger       text NOT NULL CHECK (trigger IN ('nightly', 'manual')),
  auto_confirm  boolean NOT NULL,
  rules_result  jsonb,
  suggestions   int NOT NULL DEFAULT 0,
  matched       int NOT NULL DEFAULT 0,
  skipped       int NOT NULL DEFAULT 0,
  failed        jsonb NOT NULL DEFAULT '[]',
  matched_lines jsonb NOT NULL DEFAULT '[]',
  error         text
);
CREATE INDEX IF NOT EXISTS bank_auto_match_runs_tenant_idx ON accounting.bank_auto_match_runs (tenant_id, ran_at DESC);
ALTER TABLE accounting.bank_auto_match_runs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON accounting.bank_auto_match_runs FROM PUBLIC, anon, authenticated;

-- Internal: one company. Caller must already be acting as a member (screen) or impersonating one (cron).
CREATE OR REPLACE FUNCTION accounting.ba8690_run_tenant(p_tenant uuid, p_trigger text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  s record; v_acc uuid; v_rules jsonb := '[]'; v_sure jsonb; v_ids uuid[]; v_res jsonb;
  v_matched int := 0; v_skipped int := 0; v_failed jsonb := '[]'; v_lines jsonb := '[]'; v_count int;
BEGIN
  SELECT coalesce(x.suggest_on, true) AS suggest_on, coalesce(x.auto_confirm, false) AS auto_confirm INTO s
    FROM (SELECT 1) d LEFT JOIN accounting.bank_auto_match_settings x ON x.tenant_id = p_tenant;
  IF NOT s.suggest_on AND NOT s.auto_confirm THEN RETURN jsonb_build_object('skipped', 'off'); END IF;

  -- Bank rules can auto-post, so they only run unattended when the company has turned auto-confirm on
  IF s.auto_confirm THEN
    FOR v_acc IN SELECT DISTINCT t.account_id FROM accounting.feed_transactions t
                  WHERE t.tenant_id = p_tenant AND t.status = 'review' LOOP
      BEGIN
        v_rules := v_rules || jsonb_build_object('account', v_acc, 'result', to_jsonb(accounting.apply_feed_rules(p_tenant, v_acc)));
      EXCEPTION WHEN others THEN
        v_rules := v_rules || jsonb_build_object('account', v_acc, 'error', SQLERRM);
      END;
    END LOOP;
  END IF;

  v_sure := accounting.feed_sure_matches(p_tenant, NULL);
  v_count := jsonb_array_length(v_sure);

  IF s.auto_confirm AND v_count > 0 THEN
    SELECT array_agg((e->>'txn_id')::uuid), jsonb_agg(e) INTO v_ids, v_lines
      FROM (SELECT e FROM jsonb_array_elements(v_sure) e
             WHERE (e->>'date')::date >= current_date - 60 LIMIT 500) q;
    IF v_ids IS NOT NULL THEN
      v_res := accounting.feed_accept_sure(p_tenant, v_ids);
      v_matched := (v_res->>'matched')::int; v_skipped := (v_res->>'skipped')::int; v_failed := v_res->'failed';
    END IF;
  END IF;

  INSERT INTO accounting.bank_auto_match_runs (tenant_id, trigger, auto_confirm, rules_result, suggestions, matched, skipped, failed, matched_lines)
  VALUES (p_tenant, p_trigger, s.auto_confirm, v_rules, v_count - v_matched, v_matched, v_skipped, coalesce(v_failed, '[]'),
          CASE WHEN v_matched > 0 THEN coalesce(v_lines, '[]') ELSE '[]' END);

  RETURN jsonb_build_object('suggestions', v_count - v_matched, 'matched', v_matched, 'skipped', v_skipped, 'failed', v_failed);
END $$;

-- Nightly: act as the person who last changed the setting (if still a member), else the company owner,
-- so require_member inside the existing functions passes exactly as it does on screen.
CREATE OR REPLACE FUNCTION accounting.ba8690_run_all()
RETURNS int LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE t record; v_user uuid; n int := 0;
BEGIN
  FOR t IN SELECT DISTINCT f.tenant_id FROM accounting.feed_transactions f WHERE f.status = 'review' LOOP
    BEGIN
      SELECT coalesce(
        (SELECT m.user_id FROM accounting.bank_auto_match_settings x
           JOIN public.tenant_members m ON m.tenant_id = x.tenant_id AND m.user_id = x.updated_by
          WHERE x.tenant_id = t.tenant_id),
        (SELECT o.user_id FROM public.tenant_members o WHERE o.tenant_id = t.tenant_id AND o.role = 'owner' LIMIT 1))
        INTO v_user;
      CONTINUE WHEN v_user IS NULL;
      PERFORM set_config('request.jwt.claims', jsonb_build_object('sub', v_user, 'role', 'authenticated', 'aal', 'aal2')::text, true);
      PERFORM set_config('request.jwt.claim.sub', v_user::text, true);
      PERFORM accounting.ba8690_run_tenant(t.tenant_id, 'nightly');
      n := n + 1;
    EXCEPTION WHEN others THEN
      INSERT INTO accounting.bank_auto_match_runs (tenant_id, trigger, auto_confirm, error)
      VALUES (t.tenant_id, 'nightly', false, SQLERRM);
    END;
  END LOOP;
  PERFORM set_config('request.jwt.claims', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  RETURN n;
END $$;

CREATE OR REPLACE FUNCTION accounting.bank_auto_match_get(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s record; r record;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT coalesce(x.suggest_on, true) AS suggest_on, coalesce(x.auto_confirm, false) AS auto_confirm INTO s
    FROM (SELECT 1) d LEFT JOIN accounting.bank_auto_match_settings x ON x.tenant_id = p_tenant;
  SELECT * INTO r FROM accounting.bank_auto_match_runs WHERE tenant_id = p_tenant ORDER BY ran_at DESC LIMIT 1;
  RETURN jsonb_build_object(
    'suggest_on', s.suggest_on, 'auto_confirm', s.auto_confirm,
    'last_run', CASE WHEN r.id IS NULL THEN NULL ELSE jsonb_build_object('ran_at', r.ran_at, 'trigger', r.trigger,
      'matched', r.matched, 'suggestions', r.suggestions, 'skipped', r.skipped,
      'failed', jsonb_array_length(r.failed), 'error', r.error, 'lines', r.matched_lines) END,
    'matched_7d', (SELECT coalesce(sum(matched), 0) FROM accounting.bank_auto_match_runs
                    WHERE tenant_id = p_tenant AND ran_at >= now() - interval '7 days'));
END $$;

CREATE OR REPLACE FUNCTION accounting.bank_auto_match_set(p_tenant uuid, p_suggest_on boolean, p_auto_confirm boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_suggest_on IS NULL OR p_auto_confirm IS NULL THEN RAISE EXCEPTION 'Choose on or off for both settings'; END IF;
  INSERT INTO accounting.bank_auto_match_settings (tenant_id, suggest_on, auto_confirm, updated_by, updated_at)
  VALUES (p_tenant, p_suggest_on, p_auto_confirm, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET suggest_on = excluded.suggest_on, auto_confirm = excluded.auto_confirm,
    updated_by = excluded.updated_by, updated_at = excluded.updated_at;
  RETURN accounting.bank_auto_match_get(p_tenant);
END $$;

CREATE OR REPLACE FUNCTION accounting.bank_auto_match_run_now(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  RETURN accounting.ba8690_run_tenant(p_tenant, 'manual');
END $$;

REVOKE ALL ON FUNCTION accounting.ba8690_run_tenant(uuid, text), accounting.ba8690_run_all()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION accounting.bank_auto_match_get(uuid), accounting.bank_auto_match_set(uuid, boolean, boolean),
  accounting.bank_auto_match_run_now(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.bank_auto_match_get(uuid), accounting.bank_auto_match_set(uuid, boolean, boolean),
  accounting.bank_auto_match_run_now(uuid) TO authenticated;

SELECT cron.schedule('bank-auto-match-nightly', '15 2 * * *', 'select accounting.ba8690_run_all()')
 WHERE NOT EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'bank-auto-match-nightly');
