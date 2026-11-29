-- 3061 check: Company group P&L and balance sheet remove intercompany invoices and agree with the Consolidation worksheet.
-- Run inside one transaction AFTER migration 3061; ends with RAISE EXCEPTION 'DRYRUN ...', so nothing is kept.
-- Optional: if accounting.zz_old_pl / zz_old_bs exist (copies of the pre-3061 functions made by the dry-run harness),
-- it also proves that output without intercompany invoices is byte-for-byte the same as before.
DO $t$
DECLARE
  o uuid := '904f6277-9896-4e95-9a83-db71478f19eb';
  outsider uuid := '684da5d4-b128-4226-b8b8-e191b2544688';
  nl uuid; sa uuid; ae uuid; us uuid; g uuid; ic uuid; inv uuid; bill uuid;
  w jsonb; pl jsonb; bs jsonb; v jsonb; n numeric; m numeric; k int; has_old boolean; old_pl text; old_bs text; txt_same int := 0; diff_pl text; diff_bs text;
  r jsonb := '[]'::jsonb;
  from_d date := '2026-01-01'; to_d date := '2026-06-30';
  dt date;
BEGIN
  has_old := to_regprocedure('accounting.zz_old_pl(uuid,date,date)') IS NOT NULL AND to_regprocedure('accounting.zz_old_bs(uuid,date)') IS NOT NULL;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', o, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  EXECUTE 'SET LOCAL ROLE authenticated';
  nl := (public.create_tenant('GM Check Holding B.V.')).id;
  sa := (public.create_tenant('GM Check Arabia LLC')).id;
  ae := (public.create_tenant('GM Check Gulf FZ-LLC')).id;
  us := (public.create_tenant('GM Check Americas Inc.')).id;
  PERFORM accounting.install_country_pack(nl, 'NL');
  PERFORM accounting.install_country_pack(sa, 'SA');
  PERFORM accounting.install_country_pack(ae, 'AE');
  PERFORM accounting.install_country_pack(us, 'US');
  g := accounting.create_group(nl, 'GM Check Group', 'EUR');
  PERFORM accounting.add_group_company(nl, sa);
  PERFORM accounting.add_group_company(nl, ae);
  PERFORM accounting.add_group_company(nl, us);
  PERFORM accounting.set_group_ownership(nl, nl, 100, true);
  PERFORM accounting.set_group_ownership(nl, ae, 80, false);
  PERFORM accounting.save_group_rate(nl, 'SAR', from_d, 0.25, 0.25);
  PERFORM accounting.save_group_rate(nl, 'AED', from_d, 0.25, 0.25);
  PERFORM accounting.save_group_rate(nl, 'USD', from_d, 0.92, 0.92);
  PERFORM accounting.save_group_rate(nl, 'SAR', to_d, 0.24, 0.245);
  PERFORM accounting.save_group_rate(nl, 'AED', to_d, 0.245, 0.248);
  PERFORM accounting.save_group_rate(nl, 'USD', to_d, 0.90, 0.91);
  PERFORM accounting.create_journal_entry(t.id, from_d, 'Share capital', jsonb_build_array(
      jsonb_build_object('account_id', (SELECT id FROM accounting.accounts WHERE tenant_id = t.id AND code = '1000'), 'debit', 100000),
      jsonb_build_object('account_id', (SELECT id FROM accounting.accounts WHERE tenant_id = t.id AND code = '3000'), 'credit', 100000)))
    FROM (SELECT unnest(ARRAY[nl, sa, ae, us]) AS id) t;
  EXECUTE 'RESET ROLE';   -- outside sales are created by the gateway (service role) in the app
  INSERT INTO accounting.customers (tenant_id, name) SELECT x.t, 'Outside customer' FROM unnest(ARRAY[nl, sa, ae, us]) x(t);
  WITH s(t, price, rate) AS (VALUES (nl, 1000, 21), (sa, 4000, 15), (ae, 4000, 5), (us, 1000, NULL))
  INSERT INTO accounting.invoices (tenant_id, customer_id, invoice_date, due_date, amount, line_items, description)
    SELECT s.t, (SELECT id FROM accounting.customers c WHERE c.tenant_id = s.t AND c.name = 'Outside customer'), '2026-03-15', '2026-04-14', 0,
      jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('description', 'Consulting', 'quantity', 1, 'unit_price', s.price,
        'tax_rate_id', (SELECT id FROM accounting.tax_rates x WHERE x.tenant_id = s.t AND x.rate = s.rate LIMIT 1)))), 'Outside sale'
    FROM s;
  UPDATE accounting.invoices SET status = 'sent' WHERE tenant_id IN (nl, sa, ae, us) AND description = 'Outside sale';
  EXECUTE 'SET LOCAL ROLE authenticated';
  PERFORM accounting.create_intercompany(nl, 'charge', us, sa, '2026-05-01', 200, 3.75,
    (SELECT id FROM accounting.accounts WHERE tenant_id = us AND code = '4000'), (SELECT id FROM accounting.accounts WHERE tenant_id = sa AND code = '6000'),
    'Q2 management fee');

  -- A. No intercompany invoices yet: new output must equal the pre-3061 output exactly
  IF has_old THEN
    k := 0;
    FOREACH dt IN ARRAY ARRAY['2026-03-31', '2026-05-31', '2026-06-30']::date[] LOOP
      EXECUTE 'RESET ROLE';
      old_pl := accounting.zz_old_pl(nl, from_d, dt)::text; old_bs := accounting.zz_old_bs(nl, dt)::text;
      EXECUTE 'SET LOCAL ROLE authenticated';
      -- same values (jsonb compares numbers and keys, not key order inside json_object_agg); text match counted too
      IF accounting.consolidated_pl(nl, from_d, dt)::jsonb = old_pl::jsonb THEN k := k + 1; END IF;
      IF accounting.consolidated_bs(nl, dt)::jsonb = old_bs::jsonb THEN k := k + 1; END IF;
      IF accounting.consolidated_pl(nl, from_d, dt)::text = old_pl THEN txt_same := txt_same + 1; ELSE diff_pl := old_pl || ' || NEW ' || accounting.consolidated_pl(nl, from_d, dt)::text; END IF;
      IF accounting.consolidated_bs(nl, dt)::text = old_bs THEN txt_same := txt_same + 1; ELSE diff_bs := left(old_bs, 1500) || ' || NEW ' || left(accounting.consolidated_bs(nl, dt)::text, 1500); END IF;
    END LOOP;
    r := r || jsonb_build_object('s', 'no intercompany invoices: P&L and balance sheet identical to before (3 dates x 2 reports)', 'ok', k = 6, 'same', k,
      'text_same', txt_same, 'pl_text_diff', diff_pl, 'bs_text_diff', diff_bs);
  END IF;

  -- B. Intercompany invoice NL -> AE, EUR 500 at 4.00 AED
  ic := accounting.create_intercompany_invoice(nl, ae, '2026-04-01', '2026-05-01',
    jsonb_build_array(jsonb_build_object('description', 'Equipment resale', 'quantity', 1, 'unit_price', 500,
      'expense_account', (SELECT id FROM accounting.accounts WHERE tenant_id = ae AND code = '6000'))), 4.0, 'Equipment for Dubai');
  w := accounting.consolidation_worksheet(nl, from_d, to_d)::jsonb;
  pl := accounting.consolidated_pl(nl, from_d, to_d)::jsonb;
  bs := accounting.consolidated_bs(nl, to_d)::jsonb;
  r := r || jsonb_build_object('s', 'group P&L revenue 3,882.00 (was 4,382) = Consolidation', 'ok', (pl->>'total_revenue')::numeric = 3882 AND (w #>> '{totals,revenue}')::numeric = 3882,
    'got', pl->'total_revenue');
  r := r || jsonb_build_object('s', 'group P&L costs: intercompany cost removed (General Expenses nets to 0)',
    'ok', coalesce((SELECT sum((x->>'total')::numeric) FROM json_array_elements((pl->'expenses')::json) x WHERE x->>'code' = '6000'), 0) = 0,
    'expenses', pl->'expenses');
  r := r || jsonb_build_object('s', 'group net income = Consolidation profit (3,884.25)', 'ok', (pl->>'net_income')::numeric = (w #>> '{totals,profit}')::numeric AND (pl->>'net_income')::numeric = 3884.25,
    'got', pl->'net_income', 'rate_difference', pl->'elimination_difference');
  r := r || jsonb_build_object('s', 'balance sheet balances', 'ok', (bs->>'balanced')::boolean);
  r := r || jsonb_build_object('s', 'total assets = Consolidation (242,743.00)', 'ok', (bs->>'total_assets')::numeric = (w #>> '{totals,assets}')::numeric,
    'got', bs->'total_assets', 'worksheet', w #> '{totals,assets}');
  r := r || jsonb_build_object('s', 'total liabilities = Consolidation (403.00)', 'ok', (bs->>'total_liabilities')::numeric = (w #>> '{totals,liabilities}')::numeric,
    'got', bs->'total_liabilities', 'worksheet', w #> '{totals,liabilities}');
  SELECT (x->>'total')::numeric, (x->>'elimination')::numeric INTO n, m FROM json_array_elements((bs->'assets')::json) x WHERE x->>'code' = '1200';
  r := r || jsonb_build_object('s', 'receivables 4,243.00 with the EUR 500 intercompany invoice eliminated', 'ok', n = 4243 AND m = 500, 'total', n, 'eliminated', m);
  r := r || jsonb_build_object('s', 'payables: AED 2,000 bill (EUR 490.00) eliminated, nothing left',
    'ok', (SELECT (x->>'total')::numeric = 0 AND (x->>'elimination')::numeric = 490 FROM json_array_elements((bs->'liabilities')::json) x WHERE x->>'code' = '2000'),
    'row', (SELECT x FROM json_array_elements((bs->'liabilities')::json) x WHERE x->>'code' = '2000'));
  r := r || jsonb_build_object('s', 'equity total = assets - liabilities', 'ok', (bs->>'total_equity')::numeric = (bs->>'total_assets')::numeric - (bs->>'total_liabilities')::numeric,
    'translation', bs->'translation');

  -- C. Both sides settle the invoice: nothing left to eliminate, still agrees with Consolidation
  EXECUTE 'RESET ROLE';
  SELECT invoice_id, bill_id INTO inv, bill FROM accounting.intercompany_invoices WHERE id = ic;
  EXECUTE 'SET LOCAL ROLE authenticated';
  BEGIN
    PERFORM accounting.record_payment(nl, inv, NULL, (SELECT id FROM accounting.accounts WHERE tenant_id = nl AND code = '1000'), '2026-06-10', 500, 'IC settle', NULL);
    PERFORM accounting.record_payment(ae, NULL, bill, (SELECT id FROM accounting.accounts WHERE tenant_id = ae AND code = '1000'), '2026-06-10', 500, 'IC settle', 4.0);
    w := accounting.consolidation_worksheet(nl, from_d, to_d)::jsonb;
    pl := accounting.consolidated_pl(nl, from_d, to_d)::jsonb;
    bs := accounting.consolidated_bs(nl, to_d)::jsonb;
    r := r || jsonb_build_object('s', 'after settlement: revenue still 3,882.00, balanced, assets and liabilities = Consolidation',
      'ok', (pl->>'total_revenue')::numeric = 3882 AND (bs->>'balanced')::boolean
        AND (bs->>'total_assets')::numeric = (w #>> '{totals,assets}')::numeric AND (bs->>'total_liabilities')::numeric = (w #>> '{totals,liabilities}')::numeric,
      'assets', bs->'total_assets', 'worksheet_assets', w #> '{totals,assets}', 'liabilities', bs->'total_liabilities');
  EXCEPTION WHEN OTHERS THEN
    r := r || jsonb_build_object('s', 'after settlement: revenue still 3,882.00, balanced, assets and liabilities = Consolidation', 'ok', false, 'err', SQLERRM);
  END;

  -- D. Access
  PERFORM set_config('request.jwt.claims', json_build_object('sub', outsider, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  BEGIN PERFORM accounting.consolidated_pl(nl, from_d, to_d); r := r || jsonb_build_object('s', 'outsider: P&L refused', 'ok', false);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s', 'outsider: P&L refused', 'ok', true, 'err', SQLERRM); END;
  BEGIN PERFORM accounting.consolidated_bs(nl, to_d); r := r || jsonb_build_object('s', 'outsider: balance sheet refused', 'ok', false);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s', 'outsider: balance sheet refused', 'ok', true, 'err', SQLERRM); END;
  EXECUTE 'RESET ROLE';
  r := r || jsonb_build_object('s', 'anon cannot call; authenticated can; still SECURITY DEFINER with empty search_path', 'ok',
    NOT has_function_privilege('anon', 'accounting.consolidated_pl(uuid,date,date)', 'execute')
    AND NOT has_function_privilege('anon', 'accounting.consolidated_bs(uuid,date)', 'execute')
    AND has_function_privilege('authenticated', 'accounting.consolidated_pl(uuid,date,date)', 'execute')
    AND has_function_privilege('authenticated', 'accounting.consolidated_bs(uuid,date)', 'execute')
    AND (SELECT bool_and(prosecdef AND proconfig = ARRAY['search_path=""']) FROM pg_proc
         WHERE oid IN ('accounting.consolidated_pl(uuid,date,date)'::regprocedure, 'accounting.consolidated_bs(uuid,date)'::regprocedure)));

  RAISE EXCEPTION 'DRYRUN %', jsonb_build_object('failed', (SELECT coalesce(jsonb_agg(e), '[]'::jsonb) FROM jsonb_array_elements(r) e WHERE e->>'ok' = 'false'),
    'checks', jsonb_array_length(r), 'all', r);
END $t$;
