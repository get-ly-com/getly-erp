-- 4913: Let AI staff finish low-risk follow-ups on their own.
-- Founder 2026-12-13: "Yes, build it" (reminders, follow-ups, supplier chasing).
--
-- Six duties, all off until an owner switches each one on, each with a daily cap:
--   Reminders to your team (to-dos for the person who must act, nothing leaves the company)
--     receipt_chase  card spend without a receipt
--     docchase       documents waiting for a signature
--     bookings       bookings that need a follow-up
--   Follow-ups to customers (email queued in the messaging hub)
--     quotes         sent quotes that went quiet
--     stale_deal     open deals nobody has touched (also adds a to-do for the owner)
--   Supplier chasing (email queued in the messaging hub)
--     chase          purchase orders that are late or about to be
--
-- Nothing new is executed here: "on" writes brain.agent_policies mode 'auto', so the
-- existing path does the work (run_agent -> brain.agent_auto_ok -> decide_agent), with
-- the same re-checks each approve step already makes (order still open, quote still
-- sent, deal still quiet), the company emergency stop, learned autonomy rules and the
-- daily action cap. Payment reminders (collections) already have auto mode on the
-- Agents page and are not repeated here. No money moves and no record is approved.

CREATE OR REPLACE FUNCTION planning.follow_up_agents()
RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT '{receipt_chase,docchase,bookings,quotes,stale_deal,chase}'::text[]
$$;

-- Owner switch, one per duty. Off keeps the policy row as 'suggest' so the history stays.
CREATE OR REPLACE FUNCTION planning.save_follow_up(p_tenant uuid, p_agent text, p_on boolean, p_daily_cap integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  IF accounting.require_manager(p_tenant) <> 'owner' THEN
    RAISE EXCEPTION 'Only an owner can let AI staff finish follow-ups on their own' USING errcode = '42501';
  END IF;
  IF NOT (p_agent = ANY (planning.follow_up_agents())) THEN
    RAISE EXCEPTION 'This duty can only prepare work for a person';
  END IF;
  IF coalesce(p_on, false) THEN
    IF p_daily_cap IS NULL OR p_daily_cap < 1 OR p_daily_cap > 200 THEN
      RAISE EXCEPTION 'Set how many it may do in a day, from 1 to 200';
    END IF;
    IF NOT (planning.agent_setting(p_tenant, p_agent)).enabled THEN
      RAISE EXCEPTION 'This duty is switched off. Hire the AI staff member or switch the duty on first';
    END IF;
  END IF;

  -- Auto needs a named human owner (brain.agent_auto_needs_owner). If none is named yet, the
  -- owner switching it on becomes the person responsible; an existing one is kept.
  IF coalesce(p_on, false) AND NOT EXISTS (
       SELECT 1 FROM brain.agent_profiles pr JOIN public.tenant_members m ON m.tenant_id = pr.tenant_id AND m.user_id = pr.owner_user
        WHERE pr.tenant_id = p_tenant AND pr.agent = p_agent) THEN
    INSERT INTO brain.agent_profiles (tenant_id, agent, owner_user, updated_by)
    VALUES (p_tenant, p_agent, auth.uid(), auth.uid())
    ON CONFLICT (tenant_id, agent) DO UPDATE SET owner_user = excluded.owner_user, updated_by = excluded.updated_by, updated_at = now();
  END IF;

  INSERT INTO brain.agent_policies (tenant_id, agent, mode, auto_approve_below, daily_action_cap, daily_spend_cap, paused, updated_by)
  VALUES (p_tenant, p_agent, CASE WHEN coalesce(p_on, false) THEN 'auto' ELSE 'suggest' END,
          999999999, p_daily_cap, NULL, false, auth.uid())
  ON CONFLICT (tenant_id, agent) DO UPDATE SET mode = excluded.mode, auto_approve_below = excluded.auto_approve_below,
    daily_action_cap = coalesce(excluded.daily_action_cap, brain.agent_policies.daily_action_cap),
    daily_spend_cap = NULL, paused = false, updated_by = excluded.updated_by, updated_at = now();

  PERFORM planning.audit(p_tenant, NULL, p_agent, 'limits',
    jsonb_build_object('finish_on_its_own', coalesce(p_on, false), 'daily_cap', p_daily_cap));
  RETURN jsonb_build_object('agent', p_agent, 'on', coalesce(p_on, false), 'daily_cap', p_daily_cap);
END $$;

-- What the My work panel shows: each duty, whether it is on, today's count, and why it may be held.
CREATE OR REPLACE FUNCTION planning.follow_ups_list(p_tenant uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
        'agent', a.k,
        'on', coalesce(pol.mode = 'auto' AND NOT pol.paused, false),
        'daily_cap', pol.daily_action_cap,
        'duty_on', (planning.agent_setting(p_tenant, a.k)).enabled,
        'responsible', (SELECT coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), u.email)
                          FROM brain.agent_profiles pr JOIN auth.users u ON u.id = pr.owner_user
                         WHERE pr.tenant_id = p_tenant AND pr.agent = a.k),
        'done_today', (SELECT coalesce(sum(jsonb_array_length(p.items) - coalesce(cardinality(p.skipped), 0)), 0)
                         FROM planning.agent_proposals p
                        WHERE p.tenant_id = p_tenant AND p.agent = a.k AND p.auto AND p.status = 'done'
                          AND p.executed_at >= date_trunc('day', now())),
        'held', (SELECT b.message FROM brain.agent_blocks b
                  WHERE b.tenant_id = p_tenant AND b.agent = a.k AND b.at >= now() - interval '2 days'
                  ORDER BY b.at DESC LIMIT 1)
      ) ORDER BY a.n), '[]'::jsonb)
    FROM unnest(planning.follow_up_agents()) WITH ORDINALITY a(k, n)
    LEFT JOIN brain.agent_policies pol ON pol.tenant_id = p_tenant AND pol.agent = a.k
  );
END $$;

REVOKE ALL ON FUNCTION planning.follow_up_agents() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION planning.save_follow_up(uuid, text, boolean, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION planning.follow_ups_list(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION planning.save_follow_up(uuid, text, boolean, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION planning.follow_ups_list(uuid) TO authenticated;

-- The Agents page saves the same policy row: let it keep these six in auto for owners,
-- for every company (not only the auto pilot list).
DO $do$
DECLARE def text := pg_get_functiondef('brain.save_agent_policy(uuid,text,text,numeric,integer,numeric,boolean)'::regprocedure);
        anchor text := 'AND NOT (p_agent = ANY (planning.auto_act_agents())';
BEGIN
  IF position('follow_up_agents' IN def) > 0 THEN RETURN; END IF;
  IF (length(def) - length(replace(def, anchor, ''))) / length(anchor) <> 1 THEN
    RAISE EXCEPTION 'save_agent_policy anchor not found exactly once';
  END IF;
  EXECUTE replace(def, anchor,
    'AND NOT (p_agent = ANY (planning.follow_up_agents()) AND accounting.require_manager(p_tenant) = ''owner'') ' || anchor);
END $do$;

-- When the hub queues the emails, drop the old "Send the drafted emails from your mail app"
-- line from the late-deliveries message (it only removed the bracketed form before).
DO $do$
DECLARE def text := pg_get_functiondef('planning.agent_queue_drafts(uuid,uuid)'::regprocedure);
        anchor text := $a$regexp_replace(coalesce(result->>'message', ''), ' \(send the drafted [^)]*\)', '', 'g')$a$;
BEGIN
  IF position('from your mail app' IN def) > 0 THEN RETURN; END IF;
  IF (length(def) - length(replace(def, anchor, ''))) / length(anchor) <> 1 THEN
    RAISE EXCEPTION 'agent_queue_drafts message anchor not found exactly once';
  END IF;
  EXECUTE replace(def, anchor,
    $a$regexp_replace(regexp_replace(coalesce(result->>'message', ''), ' \(send the drafted [^)]*\)', '', 'g'), '\. Send the drafted emails from your mail app', '', 'g')$a$);
END $do$;
