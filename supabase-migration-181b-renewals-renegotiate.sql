-- 181b: Renewals agent, applied to the live database after 181. Low use becomes "renegotiate" (log + drafted email,
-- contract unchanged); lateness needs 2+ deliveries; no notice email for contracts that already end on their own.
CREATE OR REPLACE FUNCTION planning.contract_renewals(p_tenant UUID)
RETURNS TABLE (contract_id UUID, number INT, title TEXT, kind TEXT, counterparty TEXT, party_id UUID, email TEXT,
  value NUMERIC, currency TEXT, end_date DATE, decide_by DATE, days_left INT, auto_renew BOOLEAN, renewal_months INT,
  usual_late NUMERIC, deliveries INT, spent_12m NUMERIC, overdue NUMERIC, billed_12m NUMERIC,
  recommend TEXT, reasons TEXT[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  WITH c AS (
    SELECT c.*, coalesce(c.vendor_id, c.customer_id) AS party,
      CASE WHEN c.auto_renew AND c.notice_days > 0 THEN c.end_date - c.notice_days ELSE c.end_date END AS by_date
    FROM revenue.contracts c
    WHERE c.tenant_id = p_tenant AND c.status = 'active' AND c.end_date IS NOT NULL
  ), s AS (
    SELECT c.*,
      coalesce(nullif(btrim(v.email), ''), nullif(btrim(cu.email), '')) AS mail,
      vl.avg_late, vl.deliveries AS dl,
      (SELECT sum(b.amount) FROM accounting.bills b WHERE b.tenant_id = p_tenant AND b.vendor_id = c.vendor_id
         AND b.status <> 'void' AND b.bill_date >= current_date - 365) AS spent,
      (SELECT sum(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0)) FROM accounting.invoices i
         WHERE i.tenant_id = p_tenant AND i.customer_id = c.customer_id AND i.status IN ('sent', 'partial') AND i.due_date < current_date - 30) AS od,
      (SELECT sum(i.amount) FROM accounting.invoices i WHERE i.tenant_id = p_tenant AND i.customer_id = c.customer_id
         AND i.status NOT IN ('draft', 'void') AND i.invoice_date >= current_date - 365) AS billed
    FROM c
    LEFT JOIN accounting.vendors v ON v.id = c.vendor_id
    LEFT JOIN accounting.customers cu ON cu.id = c.customer_id
    LEFT JOIN planning.vendor_lateness(p_tenant) vl ON vl.vendor_id = c.vendor_id
    -- Decision due within its alert window (at least 30 days), or already missed and still open
    WHERE c.by_date <= current_date + greatest(coalesce(c.alert_days, 30), 30)
      AND NOT EXISTS (SELECT 1 FROM revenue.contract_events e WHERE e.contract_id = c.id
            AND e.kind IN ('renewal_decided', 'renewed', 'terminated') AND e.created_at >= now() - interval '14 days')
  ), r AS (
    SELECT s.*, array_remove(ARRAY[
        CASE WHEN s.avg_late >= 3 AND s.dl >= 2 THEN 'Usually ' || round(s.avg_late, 1) || ' days late over ' || s.dl || ' deliveries' END,
        CASE WHEN coalesce(s.od, 0) > 0 THEN round(s.od, 2) || ' more than 30 days overdue' END
      ], NULL) AS bad,
      array_remove(ARRAY[
        CASE WHEN s.vendor_id IS NOT NULL AND s.value > 0 AND coalesce(s.spent, 0) < s.value * 0.25
          THEN 'You spent ' || coalesce(round(s.spent), 0) || ' with them this year, under a quarter of the ' || round(s.value) || ' contract' END,
        CASE WHEN s.customer_id IS NOT NULL AND s.value > 0 AND coalesce(s.billed, 0) < s.value * 0.25
          THEN 'Invoiced ' || coalesce(round(s.billed), 0) || ' this year against a ' || round(s.value) || ' contract' END
      ], NULL) AS soft
    FROM s
  )
  SELECT r.id, r.number, r.title, r.kind, r.counterparty, r.party, r.mail, r.value, r.currency, r.end_date, r.by_date,
    (r.by_date - current_date)::int, r.auto_renew, r.renewal_months,
    round(r.avg_late, 1), r.dl, round(r.spent, 2), round(r.od, 2), round(r.billed, 2),
    CASE WHEN cardinality(r.bad) > 0 THEN 'end' WHEN cardinality(r.soft) > 0 THEN 'renegotiate' ELSE 'renew' END,
    CASE WHEN cardinality(r.bad) > 0 THEN r.bad || r.soft WHEN cardinality(r.soft) > 0 THEN r.soft
      ELSE ARRAY[CASE WHEN r.vendor_id IS NOT NULL THEN 'Delivers on time and you use the contract'
                      WHEN r.customer_id IS NOT NULL THEN 'Pays on time and buys under the contract'
                      ELSE 'Nothing against it' END] END
  FROM r
  ORDER BY r.by_date
$$;

DO $mig$
DECLARE src TEXT; f OID;
BEGIN
  FOREACH f IN ARRAY ARRAY['planning.run_agent(uuid,text)'::regprocedure::oid, 'planning.decide_agent(uuid,uuid,boolean,text,text[])'::regprocedure::oid, 'planning.measure_outcomes()'::regprocedure::oid] LOOP
    src := pg_get_functiondef(f);
    src := replace(src, $q1$          'subject', CASE WHEN d.recommend = 'end' THEN 'Notice: ' || d.title || ' will not renew' END,
          'body', CASE WHEN d.recommend = 'end' THEN 'Hello,'$q1$, $q2$          'subject', CASE WHEN d.recommend = 'end' AND d.auto_renew THEN 'Notice: ' || d.title || ' will not renew'
                          WHEN d.recommend = 'renegotiate' THEN 'Reviewing ' || d.title || ' before it ' || CASE WHEN d.auto_renew THEN 'renews' ELSE 'ends' END END,
          'body', CASE WHEN d.recommend = 'renegotiate' THEN 'Hello,' || chr(10) || chr(10) || 'Our agreement "' || d.title || '" '
            || CASE WHEN d.auto_renew THEN 'renews on ' ELSE 'ends on ' END || to_char(d.end_date, 'FMDD FMMonth YYYY')
            || '. Our volume this year has been lower than the agreement assumed, so before ' || CASE WHEN d.auto_renew THEN 'it renews' ELSE 'we renew' END
            || ' we would like to review the terms and the committed amount with you.' || chr(10) || chr(10)
            || 'Could we set up a short call in the next two weeks?' || chr(10) || chr(10) || 'Thank you'
            WHEN d.recommend = 'end' AND d.auto_renew THEN 'Hello,'$q2$);
    src := replace(src, $q1$          ELSE
            UPDATE revenue.contracts SET auto_renew = false$q1$, $q2$          ELSIF it->>'recommend' = 'renegotiate' THEN
            PERFORM revenue.contract_event((it->>'contract_id')::uuid, 'renewal_decided',
              'Renewals agent: renegotiate before ' || to_char((it->>'end_date')::date, 'FMDD Mon YYYY') || '. '
              || coalesce((SELECT string_agg(r, '; ') FROM jsonb_array_elements_text(it->'reasons') r), ''));
            talk := talk + 1;
          ELSE
            UPDATE revenue.contracts SET auto_renew = false$q2$);
    src := replace(src, $q1$DECLARE ended INT := 0;$q1$, $q2$DECLARE ended INT := 0; talk INT := 0;$q2$);
    src := replace(src, $q1$        res := jsonb_build_object('renewed', logged, 'ending', ended, 'changed', queued,
          'message', logged || ' renewed, ' || ended || ' set to end' || CASE WHEN ended > 0 THEN ' (send the notice emails from your mail)' ELSE '' END$q1$, $q2$        res := jsonb_build_object('renewed', logged, 'ending', ended, 'renegotiate', talk, 'changed', queued,
          'message', logged || ' renewed, ' || ended || ' set to end, ' || talk || ' to renegotiate' || CASE WHEN ended + talk > 0 THEN ' (send the drafted emails from your mail)' ELSE '' END$q2$);
    src := replace(src, $q1$      ok := CASE WHEN r.it->>'recommend' = 'renew'$q1$, $q2$      ok := CASE WHEN r.it->>'recommend' = 'renegotiate'
        THEN EXISTS (SELECT 1 FROM revenue.contract_events e WHERE e.contract_id = (r.it->>'contract_id')::uuid
               AND e.kind IN ('modified', 'renewed', 'terminated', 'expired') AND e.created_at > r.executed_at)
        WHEN r.it->>'recommend' = 'renew'$q2$);
    EXECUTE src;
  END LOOP;
END $mig$;