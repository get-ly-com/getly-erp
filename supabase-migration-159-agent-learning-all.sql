-- 159: Learning for every running agent.
-- Purchasing: results are measured (stock back above its reorder level within 14 days); a
--   supplier whose reorders keep not arriving gets flagged.
-- Close: learns checklist items you always skip, and measures whether items get cleared.
-- Cash: learns from rejection reasons (already allowed by 158; the UI now asks for all agents).

-- What an item is "about", now including close
CREATE OR REPLACE FUNCTION planning.lesson_subject(p_agent TEXT, it JSONB)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE p_agent
    WHEN 'collections' THEN coalesce(nullif(it->>'customer_id', ''), 'name:' || lower(it->>'customer'))
    WHEN 'purchasing' THEN it->>'item_id'
    WHEN 'close' THEN it->>'key'
    ELSE NULL END
$$;
CREATE OR REPLACE FUNCTION planning.lesson_label(p_agent TEXT, it JSONB)
RETURNS TEXT LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
  SELECT CASE p_agent
    WHEN 'collections' THEN it->>'customer'
    WHEN 'purchasing' THEN coalesce(it->>'name', it->>'sku')
    WHEN 'close' THEN coalesce(it->>'label', 'Item') || coalesce(': ' || nullif(it->>'detail', ''), '')
    ELSE NULL END
$$;

ALTER TABLE planning.agent_outcomes DROP CONSTRAINT IF EXISTS agent_outcomes_outcome_check;
ALTER TABLE planning.agent_outcomes ADD CONSTRAINT agent_outcomes_outcome_check CHECK (outcome IN ('worked', 'no_result'));

CREATE OR REPLACE FUNCTION planning.learn_from_decision()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE it JSONB; k TEXT;
BEGIN
  IF OLD.status <> 'pending' OR NEW.status NOT IN ('approved', 'rejected') OR NEW.agent NOT IN ('collections', 'purchasing', 'close') THEN RETURN NEW; END IF;
  IF NEW.status = 'approved' AND NOT NEW.auto THEN
    FOR it IN SELECT x FROM jsonb_array_elements(NEW.items) x LOOP
      k := planning.lesson_subject(NEW.agent, it);
      IF it->>'key' = ANY(coalesce(NEW.skipped, '{}')) THEN
        PERFORM planning.lesson_bump(NEW.tenant_id, NEW.agent, 'skip', k, planning.lesson_label(NEW.agent, it), 1);
      ELSE
        PERFORM planning.lesson_bump(NEW.tenant_id, NEW.agent, 'skip', k, NULL, -1);
      END IF;
    END LOOP;
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION planning.apply_lessons()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE it JSONB; k TEXT; kept JSONB := '[]'::jsonb; left_out JSONB := '[]'::jsonb; switched JSONB := '[]'::jsonb;
  pv planning.agent_lessons; vname TEXT; tot NUMERIC := 0; slow TEXT;
BEGIN
  IF NEW.agent NOT IN ('collections', 'purchasing', 'close') OR NEW.status <> 'pending' THEN RETURN NEW; END IF;
  FOR it IN SELECT x FROM jsonb_array_elements(NEW.items) x LOOP
    k := planning.lesson_subject(NEW.agent, it);
    IF EXISTS (SELECT 1 FROM planning.agent_lessons WHERE tenant_id = NEW.tenant_id AND agent = NEW.agent AND kind = 'skip'
               AND subject_key = k AND status IN ('active', 'pinned')) THEN
      left_out := left_out || jsonb_build_object('key', it->>'key', 'label', planning.lesson_label(NEW.agent, it));
      UPDATE planning.agent_lessons SET applied = applied + 1 WHERE tenant_id = NEW.tenant_id AND agent = NEW.agent AND kind = 'skip' AND subject_key = k;
      CONTINUE;
    END IF;
    IF NEW.agent = 'purchasing' THEN
      SELECT * INTO pv FROM planning.agent_lessons WHERE tenant_id = NEW.tenant_id AND agent = 'purchasing' AND kind = 'prefer_vendor'
        AND subject_key = it->>'item_id' AND status IN ('active', 'pinned');
      IF FOUND AND pv.value IS DISTINCT FROM it->>'vendor_id' THEN
        SELECT name INTO vname FROM accounting.vendors WHERE id = pv.value::uuid AND tenant_id = NEW.tenant_id AND coalesce(is_active, true);
        IF vname IS NOT NULL THEN
          switched := switched || jsonb_build_object('label', coalesce(it->>'name', it->>'sku'), 'from', it->>'vendor', 'to', vname);
          it := it || jsonb_build_object('vendor_id', pv.value, 'vendor', vname, 'warning', NULL, 'learned', 'Supplier you usually pick');
          UPDATE planning.agent_lessons SET applied = applied + 1 WHERE id = pv.id;
        END IF;
      END IF;
      -- Warn (never block) when this supplier's reorders keep not arriving
      SELECT subject_label INTO slow FROM planning.agent_lessons WHERE tenant_id = NEW.tenant_id AND agent = 'purchasing' AND kind = 'ineffective'
        AND subject_key = 'vendor:' || (it->>'vendor_id') AND status = 'active';
      IF slow IS NOT NULL AND it->>'warning' IS NULL THEN
        it := it || jsonb_build_object('warning', 'Past reorders from ' || slow || ' often didn''t arrive within 14 days. Consider another supplier.');
      END IF;
      IF it->>'vendor_id' IS NOT NULL THEN tot := tot + coalesce((it->>'amount')::numeric, 0); END IF;
    ELSIF NEW.agent = 'collections' THEN
      tot := tot + coalesce((it->>'base_amount')::numeric, (it->>'amount')::numeric, 0);
    END IF;
    kept := kept || it;
  END LOOP;
  IF NEW.agent = 'close' THEN tot := jsonb_array_length(kept); END IF;
  NEW.items := kept;
  IF jsonb_array_length(left_out) > 0 OR jsonb_array_length(switched) > 0 THEN
    NEW.total := tot;
    NEW.learned := jsonb_build_object('left_out', left_out, 'switched', switched);
    NEW.summary := NEW.summary || ' Learned from your past decisions: '
      || CASE WHEN jsonb_array_length(left_out) > 0 THEN jsonb_array_length(left_out) || ' left out that you always skip' ELSE '' END
      || CASE WHEN jsonb_array_length(left_out) > 0 AND jsonb_array_length(switched) > 0 THEN ', ' ELSE '' END
      || CASE WHEN jsonb_array_length(switched) > 0 THEN jsonb_array_length(switched) || ' switched to the supplier you usually pick' ELSE '' END || '.';
  END IF;
  RETURN NEW;
END $$;

-- Results for all three agents that act
CREATE OR REPLACE FUNCTION planning.measure_outcomes()
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE r RECORD; n INT := 0; k TEXT; ok BOOLEAN; id_part UUID;
BEGIN
  FOR r IN
    SELECT p.id, p.tenant_id, p.agent, p.executed_at, x AS it
    FROM planning.agent_proposals p CROSS JOIN LATERAL jsonb_array_elements(p.items) x
    WHERE p.agent IN ('collections', 'purchasing', 'close') AND p.status = 'done'
      AND p.executed_at < now() - interval '3 days' AND p.executed_at > now() - interval '120 days'
      AND NOT (x->>'key' = ANY(coalesce(p.skipped, '{}')))
      AND (p.agent <> 'purchasing' OR x->>'vendor_id' IS NOT NULL)
      AND NOT EXISTS (SELECT 1 FROM planning.agent_outcomes o WHERE o.proposal_id = p.id AND o.item_key = x->>'key')
  LOOP
    k := planning.lesson_subject(r.agent, r.it);
    IF r.agent = 'collections' THEN
      ok := EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.id = (r.it->>'invoice_id')::uuid
               AND (i.status = 'paid' OR i.amount - i.amount_paid - i.amount_credited <= 0));
    ELSIF r.agent = 'purchasing' THEN
      ok := EXISTS (SELECT 1 FROM inventory.items i WHERE i.id = (r.it->>'item_id')::uuid AND i.quantity > coalesce(i.reorder_level, 0));
    ELSE
      id_part := nullif(split_part(r.it->>'key', ':', 2), '')::uuid;
      ok := CASE r.it->>'kind'
        WHEN 'bank_line' THEN EXISTS (SELECT 1 FROM accounting.bank_lines b WHERE b.id = id_part AND b.status <> 'unmatched')
        WHEN 'draft_invoice' THEN EXISTS (SELECT 1 FROM accounting.invoices i WHERE i.id = id_part AND i.status <> 'draft')
        WHEN 'draft_bill' THEN EXISTS (SELECT 1 FROM accounting.bills b WHERE b.id = id_part AND b.status <> 'draft')
        WHEN 'expense_claim' THEN EXISTS (SELECT 1 FROM hr.expense_claims e WHERE e.id = id_part AND e.paid_on IS NOT NULL)
        ELSE false END;
    END IF;

    IF ok THEN
      INSERT INTO planning.agent_outcomes (tenant_id, proposal_id, agent, item_key, subject_key, subject_label, outcome, days)
        VALUES (r.tenant_id, r.id, r.agent, r.it->>'key', k, planning.lesson_label(r.agent, r.it), 'worked', (current_date - r.executed_at::date));
      IF r.agent = 'collections' THEN PERFORM planning.lesson_bump(r.tenant_id, 'collections', 'ineffective', k, NULL, -1); END IF;
      IF r.agent = 'purchasing' THEN PERFORM planning.lesson_bump(r.tenant_id, 'purchasing', 'ineffective', 'vendor:' || (r.it->>'vendor_id'), NULL, -1); END IF;
      n := n + 1;
    ELSIF r.executed_at < now() - interval '14 days' THEN
      INSERT INTO planning.agent_outcomes (tenant_id, proposal_id, agent, item_key, subject_key, subject_label, outcome, days)
        VALUES (r.tenant_id, r.id, r.agent, r.it->>'key', k, planning.lesson_label(r.agent, r.it), 'no_result', 14);
      IF r.agent = 'collections' THEN PERFORM planning.lesson_bump(r.tenant_id, 'collections', 'ineffective', k, r.it->>'customer', 1); END IF;
      IF r.agent = 'purchasing' THEN PERFORM planning.lesson_bump(r.tenant_id, 'purchasing', 'ineffective', 'vendor:' || (r.it->>'vendor_id'), r.it->>'vendor', 1); END IF;
      n := n + 1;
    END IF;
  END LOOP;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION planning.measure_outcomes() FROM PUBLIC, anon, authenticated;
