-- 160: Bank matching agent.
-- Finds unmatched bank lines with exactly one ledger entry of the same account and amount
-- within 7 days (and that entry has no other candidate), proposes the match with a
-- confidence score, and on approval matches through accounting.match_bank_line.
-- Ambiguous lines are never proposed. It may run on its own (auto-run) under a line-count
-- limit. It learns lines you skip and measures whether its matches stay matched.
-- Implemented by patching the existing agent functions in place, so nothing else changes.

DO $mig$
DECLARE c RECORD; src TEXT; fn TEXT;
BEGIN
  -- 1. Allow the new agent in every check constraint
  FOR c IN SELECT con.conname, con.conrelid::regclass AS t, pg_get_constraintdef(con.oid) AS d
    FROM pg_constraint con JOIN pg_namespace n ON n.oid = con.connamespace
    WHERE n.nspname IN ('planning', 'brain') AND con.contype = 'c' AND pg_get_constraintdef(con.oid) ~ '''purchasing'''
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', c.t, c.conname);
    EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.t, c.conname,
      replace(c.d, '''purchasing''::text', '''purchasing''::text, ''banking''::text'));
  END LOOP;

  -- 2. Agent lists in settings, policies, scheduler and overview
  FOREACH fn IN ARRAY ARRAY['planning.save_agent_settings(uuid,text,boolean,boolean,numeric)',
      'brain.save_agent_policy(uuid,text,text,numeric,integer,numeric,boolean)',
      'planning.run_agents_scheduled()', 'planning.agents_overview(uuid)'] LOOP
    src := pg_get_functiondef(fn::regprocedure);
    src := replace(src, '(''collections'', ''purchasing'', ''close'', ''cash'')', '(''collections'', ''purchasing'', ''close'', ''cash'', ''banking'')');
    src := replace(src, 'ARRAY[''collections'', ''purchasing'', ''close'', ''cash'']', 'ARRAY[''collections'', ''purchasing'', ''close'', ''cash'', ''banking'']');
    src := replace(src, 'IN (''collections'', ''purchasing'')', 'IN (''collections'', ''purchasing'', ''banking'')');
    src := replace(src, 'Only the collections and purchasing agents', 'Only the collections, purchasing and bank matching agents');
    EXECUTE src;
  END LOOP;

  -- 3. run_agent: the matching itself
  src := pg_get_functiondef('planning.run_agent(uuid,text)'::regprocedure);
  IF position('''banking''' IN src) = 0 THEN
    src := replace(src, 'IF p_agent NOT IN (''collections'', ''purchasing'', ''close'') THEN', 'IF p_agent NOT IN (''collections'', ''purchasing'', ''close'', ''banking'') THEN');
    src := replace(src, '  ELSIF p_agent = ''purchasing'' THEN', $b$  ELSIF p_agent = 'banking' THEN
    WITH c AS (
      SELECT b.id AS bid, b.line_date, b.description, b.amount, l.id AS jid, e.memo, e.entry_date,
        abs(e.entry_date - b.line_date) AS gap,
        count(*) OVER (PARTITION BY b.id) AS n_line, count(*) OVER (PARTITION BY l.id) AS n_entry
      FROM accounting.bank_lines b
      JOIN accounting.journal_lines l ON l.tenant_id = p_tenant AND l.account_id = b.account_id AND l.debit - l.credit = b.amount
      JOIN accounting.journal_entries e ON e.id = l.entry_id
      WHERE b.tenant_id = p_tenant AND b.status = 'unmatched' AND b.fingerprint NOT LIKE 'manual:%'
        AND abs(e.entry_date - b.line_date) <= 7
        AND NOT EXISTS (SELECT 1 FROM accounting.bank_lines u WHERE u.journal_line_id = l.id)
    )
    SELECT coalesce(jsonb_agg(jsonb_build_object(
        'key', 'bank:' || c.bid, 'bank_line_id', c.bid, 'journal_line_id', c.jid, 'date', c.line_date, 'detail', c.description,
        'amount', c.amount, 'memo', c.memo, 'entry_date', c.entry_date, 'label', 'Match bank line',
        'confidence', CASE WHEN c.gap <= 1 THEN 99 WHEN c.gap <= 3 THEN 95 ELSE 90 END
      ) ORDER BY c.line_date), '[]'::jsonb), coalesce(sum(abs(c.amount)), 0)
      INTO items, total
    FROM c WHERE c.n_line = 1 AND c.n_entry = 1;
    title := CASE WHEN jsonb_array_length(items) = 1 THEN '1 bank line to match' ELSE jsonb_array_length(items) || ' bank lines to match' END;
    summary := 'Bank lines with exactly one ledger entry of the same amount on the same account within 7 days. Lines with more than one possible entry are left for you. Approving matches them; you can unmatch any from Banking.';

  ELSIF p_agent = 'purchasing' THEN$b$);
    src := replace(src, 'OR (p_agent = ''collections'' AND jsonb_array_length(items) <= coalesce(st.spend_limit, 0)))',
      'OR (p_agent IN (''collections'', ''banking'') AND jsonb_array_length(items) <= coalesce(st.spend_limit, 0)))');
    EXECUTE src;
  END IF;

  -- 4. decide_agent: carry out the matches
  src := pg_get_functiondef('planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure);
  IF position('''banking''' IN src) = 0 THEN
    src := replace(src, '    ELSIF p.agent = ''purchasing'' THEN', $b$    ELSIF p.agent = 'banking' THEN
      FOR it IN SELECT x FROM jsonb_array_elements(p.items) x WHERE NOT (x->>'key' = ANY(skip)) LOOP
        BEGIN
          PERFORM accounting.match_bank_line(p_tenant, (it->>'bank_line_id')::uuid, (it->>'journal_line_id')::uuid);
          logged := logged + 1;
        EXCEPTION WHEN OTHERS THEN queued := queued + 1;
        END;
      END LOOP;
      res := jsonb_build_object('matched', logged, 'changed', queued,
        'message', logged || ' bank lines matched' || CASE WHEN queued > 0 THEN ', ' || queued || ' had changed since and were left for you' ELSE '' END || '. Unmatch any from Banking.');

    ELSIF p.agent = 'purchasing' THEN$b$);
    EXECUTE src;
  END IF;

  -- 5. Learning: skips and results
  FOREACH fn IN ARRAY ARRAY['planning.learn_from_decision()', 'planning.apply_lessons()', 'planning.measure_outcomes()'] LOOP
    src := pg_get_functiondef(fn::regprocedure);
    src := replace(src, '(''collections'', ''purchasing'', ''close'')', '(''collections'', ''purchasing'', ''close'', ''banking'')');
    IF fn = 'planning.measure_outcomes()' AND position('''banking''' IN split_part(src, 'LOOP', 2)) = 0 THEN
      src := replace(src, '    ELSIF r.agent = ''purchasing'' THEN', $b$    ELSIF r.agent = 'banking' THEN
      ok := EXISTS (SELECT 1 FROM accounting.bank_lines b WHERE b.id = (r.it->>'bank_line_id')::uuid
               AND b.journal_line_id = (r.it->>'journal_line_id')::uuid);
    ELSIF r.agent = 'purchasing' THEN$b$);
    END IF;
    IF fn = 'planning.apply_lessons()' THEN
      src := replace(src, 'IF NEW.agent = ''close'' THEN tot := jsonb_array_length(kept); END IF;',
        'IF NEW.agent = ''close'' THEN tot := jsonb_array_length(kept); END IF;
  IF NEW.agent = ''banking'' THEN SELECT coalesce(sum(abs((x->>''amount'')::numeric)), 0) INTO tot FROM jsonb_array_elements(kept) x; END IF;');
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
    ELSE NULL END
$$;
CREATE OR REPLACE FUNCTION planning.lesson_label(p_agent TEXT, it JSONB)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE p_agent
    WHEN 'collections' THEN it->>'customer'
    WHEN 'purchasing' THEN coalesce(it->>'name', it->>'sku')
    WHEN 'close' THEN coalesce(it->>'label', 'Item') || coalesce(': ' || nullif(it->>'detail', ''), '')
    WHEN 'banking' THEN coalesce(nullif(it->>'detail', ''), 'Bank line') || coalesce(' (' || (it->>'amount') || ')', '')
    ELSE NULL END
$$;
