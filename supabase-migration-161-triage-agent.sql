-- 161: Support ticket triage agent.
-- For new tickets it proposes priority, type and team, and says why for each. Team comes from
-- the company's own history (the team whose past tickets share the most words), otherwise the
-- default team. Changes go through chat.save_ticket, so SLA refresh, history, auto-assign and
-- ticket rules all run as if a person had made them. Low risk: may auto-run under a count limit.
-- Learns customers you skip; a change counts as "worked" if nobody changed it back within 3 days.

CREATE OR REPLACE FUNCTION planning.triage_suggest(p_tenant UUID, t chat.tickets)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  txt TEXT := lower(coalesce(t.subject, '') || ' ' || coalesce(t.description, ''));
  pr TEXT := t.priority; ty TEXT := t.type; tm UUID := t.team_id; tm_name TEXT; why TEXT[] := '{}'; conf INT := 90;
  words TEXT[];
BEGIN
  -- Priority from what the customer wrote
  IF txt ~ '(urgent|asap|emergency|outage|is down|site down|system down|can.?t log ?in|cannot log ?in|locked out|hacked|security|data loss|lost (all|my) data)' THEN
    pr := 'urgent'; why := why || 'Urgent words in the message';
  ELSIF txt ~ '(not working|broken|error|failed|failing|crash|refund|charged twice|double charged|cancel|complain|angry|unacceptable)' THEN
    pr := CASE WHEN t.priority = 'urgent' THEN 'urgent' ELSE 'high' END;
    IF pr <> t.priority THEN why := why || 'Something is broken, or money is involved'; END IF;
  ELSIF txt ~ '(feature request|suggestion|idea for|would be nice|no rush|when you get a chance|just wondering)' THEN
    pr := 'low'; why := why || 'Reads as a nice-to-have';
  END IF;
  IF t.tier = 'vip' AND pr IN ('low', 'normal') THEN pr := 'high'; why := why || 'VIP customer'; END IF;

  -- Type
  IF txt ~ '(again|keeps|every time|recurring|still happening|third time|second time)' THEN ty := 'problem';
  ELSIF txt ~ '(outage|is down|error|broken|not working|bug|crash|failed|failing)' THEN ty := 'incident';
  ELSIF txt ~ '(please (change|update|add|remove|cancel|delete|reset|send)|can you (change|update|add|remove|cancel|reset|send)|request)' THEN ty := 'task';
  END IF;
  IF ty <> t.type THEN why := why || ('Looks like ' || CASE ty WHEN 'problem' THEN 'a repeat problem' WHEN 'incident' THEN 'an incident' WHEN 'task' THEN 'a request to do something' ELSE 'a question' END); END IF;

  -- Team, learned from this company's own past tickets
  IF t.team_id IS NULL THEN
    SELECT array_agg(DISTINCT w) INTO words FROM regexp_split_to_table(txt, '[^a-z0-9]+') w WHERE length(w) >= 4
      AND w NOT IN ('this', 'that', 'with', 'have', 'from', 'they', 'what', 'when', 'your', 'there', 'please', 'thanks', 'hello', 'would', 'could', 'about', 'just');
    IF words IS NOT NULL THEN
      SELECT h.team_id, max(tt.name) INTO tm, tm_name FROM (
        SELECT o.team_id, w FROM chat.tickets o CROSS JOIN LATERAL unnest(words) w
        WHERE o.tenant_id = p_tenant AND o.id <> t.id AND o.team_id IS NOT NULL AND o.created_at > now() - interval '180 days'
          AND lower(coalesce(o.subject, '') || ' ' || coalesce(o.description, '')) ~ ('\m' || w || '\M')
      ) h JOIN chat.teams tt ON tt.id = h.team_id
      GROUP BY h.team_id HAVING count(*) >= 2 ORDER BY count(*) DESC LIMIT 1;
      IF tm IS NOT NULL THEN why := why || ('Past tickets like this went to ' || tm_name); END IF;
    END IF;
    IF tm IS NULL THEN
      SELECT id, name INTO tm, tm_name FROM chat.teams WHERE tenant_id = p_tenant AND is_default LIMIT 1;
      IF tm IS NOT NULL THEN why := why || ('No team yet, so the default team ' || tm_name); conf := 80; END IF;
    END IF;
  ELSE
    SELECT name INTO tm_name FROM chat.teams WHERE id = t.team_id;
  END IF;

  IF pr = t.priority AND ty = t.type AND tm IS NOT DISTINCT FROM t.team_id THEN RETURN NULL; END IF;
  RETURN jsonb_build_object(
    'key', 'ticket:' || t.id, 'ticket_id', t.id, 'number', t.number, 'subject', t.subject,
    'customer', coalesce(t.customer_name, t.customer_email), 'customer_email', lower(t.customer_email),
    'from', jsonb_build_object('priority', t.priority, 'type', t.type, 'team_id', t.team_id),
    'to', jsonb_build_object('priority', pr, 'type', ty, 'team_id', tm, 'team', tm_name),
    'why', to_jsonb(why), 'confidence', conf, 'link', '/saas/chat/tickets?t=' || t.id);
END $$;
REVOKE ALL ON FUNCTION planning.triage_suggest(UUID, chat.tickets) FROM PUBLIC, anon, authenticated;

DO $mig$
DECLARE c RECORD; src TEXT; f RECORD;
BEGIN
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''banking'''
      AND pg_get_constraintdef(con.oid) !~ '''triage'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname, replace(c.d, '''banking''::text', '''banking''::text, ''triage''::text'));
  END LOOP;

  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('planning', 'brain') AND p.prokind = 'f' AND pg_get_functiondef(p.oid) ~ '''banking''[)\]]'
      AND pg_get_functiondef(p.oid) !~ '''triage'''
  LOOP
    src := pg_get_functiondef(f.oid);
    src := replace(src, '''banking'')', '''banking'', ''triage'')');
    src := replace(src, '''banking'']', '''banking'', ''triage'']');
    src := replace(src, 'Only the collections, purchasing and bank matching agents', 'Only the collections, purchasing, bank matching and ticket triage agents');

    IF f.oid = 'planning.run_agent(uuid,text)'::regprocedure THEN
      src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'triage' THEN
    SELECT coalesce(jsonb_agg(s ORDER BY (s->>'number')::int), '[]'::jsonb), count(s) INTO items, total
    FROM (
      SELECT planning.triage_suggest(p_tenant, t) AS s
      FROM chat.tickets t
      WHERE t.tenant_id = p_tenant AND t.status = 'new' AND t.merged_into IS NULL
        AND t.created_at > now() - interval '30 days'
        AND NOT EXISTS (SELECT 1 FROM planning.agent_proposals d WHERE d.tenant_id = p_tenant AND d.agent = 'triage'
          AND d.status IN ('done', 'approved') AND d.items @> jsonb_build_array(jsonb_build_object('ticket_id', t.id)))
      ORDER BY t.created_at LIMIT 200
    ) q WHERE s IS NOT NULL;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 new ticket to triage' ELSE jsonb_array_length(items) || ' new tickets to triage' END;
    summary := 'Priority, type and team for new tickets, with the reason for each. Team comes from where past tickets like it went. Approving saves each ticket as if you had, so SLA, history, auto-assign and ticket rules all run.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure THEN
      src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'triage' THEN
      FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
        BEGIN
          IF NOT EXISTS (SELECT 1 FROM chat.tickets t WHERE t.id = (it->>'ticket_id')::uuid AND t.tenant_id = p_tenant
              AND t.status NOT IN ('closed', 'solved') AND t.priority = it->'from'->>'priority' AND t.type = it->'from'->>'type'
              AND t.team_id IS NOT DISTINCT FROM nullif(it->'from'->>'team_id', '')::uuid) THEN
            queued := queued + 1; CONTINUE;
          END IF;
          PERFORM chat.save_ticket(p_tenant, (it->>'ticket_id')::uuid,
            (SELECT to_jsonb(t) FROM chat.tickets t WHERE t.id = (it->>'ticket_id')::uuid)
              || jsonb_build_object('priority', it->'to'->>'priority', 'type', it->'to'->>'type')
              || CASE WHEN it->'to'->>'team_id' IS NOT NULL THEN jsonb_build_object('team_id', it->'to'->>'team_id') ELSE '{}'::jsonb END);
          logged := logged + 1;
        EXCEPTION WHEN OTHERS THEN queued := queued + 1;
        END;
      END LOOP;
      res := jsonb_build_object('triaged', logged, 'changed', queued,
        'message', logged || ' tickets triaged' || CASE WHEN queued > 0 THEN ', ' || queued || ' had changed since and were left alone' ELSE '' END || '.');

    ELSIF p.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.measure_outcomes()'::regprocedure THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'triage' THEN
      ok := EXISTS (SELECT 1 FROM chat.tickets t WHERE t.id = (r.it->>'ticket_id')::uuid
               AND t.priority = r.it->'to'->>'priority' AND t.type = r.it->'to'->>'type'
               AND (r.it->'to'->>'team_id' IS NULL OR t.team_id = (r.it->'to'->>'team_id')::uuid));
      IF NOT ok AND r.executed_at < now() - interval '3 days' THEN
        INSERT INTO planning.agent_outcomes (tenant_id, proposal_id, agent, item_key, subject_key, subject_label, outcome, days)
          VALUES (r.tenant_id, r.id, r.agent, r.it->>'key', k, planning.lesson_label(r.agent, r.it), 'no_result', 3);
        n := n + 1; CONTINUE;
      END IF;
    ELSIF r.agent = 'purchasing' THEN$b$);
    END IF;

    IF f.oid = 'planning.apply_lessons()'::regprocedure THEN
      src := replace(src, 'IF NEW.agent = ''close'' THEN tot := jsonb_array_length(kept); END IF;',
        'IF NEW.agent IN (''close'', ''triage'') THEN tot := jsonb_array_length(kept); END IF;');
    END IF;

    EXECUTE src;
  END LOOP;
END $mig$;

CREATE OR REPLACE FUNCTION planning.lesson_subject(p_agent TEXT, it JSONB)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE p_agent
    WHEN 'collections' THEN coalesce(nullif(it->>'customer_id', ''), 'name:' || lower(it->>'customer'))
    WHEN 'purchasing' THEN it->>'item_id'
    WHEN 'close' THEN it->>'key'
    WHEN 'banking' THEN it->>'key'
    WHEN 'triage' THEN coalesce('cust:' || nullif(it->>'customer_email', ''), it->>'key')
    ELSE NULL END
$$;
CREATE OR REPLACE FUNCTION planning.lesson_label(p_agent TEXT, it JSONB)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE p_agent
    WHEN 'collections' THEN it->>'customer'
    WHEN 'purchasing' THEN coalesce(it->>'name', it->>'sku')
    WHEN 'close' THEN coalesce(it->>'label', 'Item') || coalesce(': ' || nullif(it->>'detail', ''), '')
    WHEN 'banking' THEN coalesce(nullif(it->>'detail', ''), 'Bank line') || coalesce(' (' || (it->>'amount') || ')', '')
    WHEN 'triage' THEN coalesce(it->>'customer', 'Ticket #' || (it->>'number'))
    ELSE NULL END
$$;

-- 161b (applied separately): decide_agent had no agent list for the loop above to match, so its
-- triage branch is added directly. Same block as in the loop; idempotent.
-- 161c: triage_suggest appends reasons with array_append(why, '...'::text) instead of why || '...'.
DO $fix$
DECLARE src TEXT := pg_get_functiondef('planning.triage_suggest(uuid,chat.tickets)'::regprocedure);
BEGIN
  IF position('array_append(why' IN src) = 0 THEN
    src := regexp_replace(src, 'why := why \|\| ', 'why := array_append(why, ', 'g');
    src := regexp_replace(src, '(array_append\(why, [^;]*?)(; |;$|;\n)', '\1::text)\2', 'gn');
    EXECUTE src;
  END IF;
END $fix$;
