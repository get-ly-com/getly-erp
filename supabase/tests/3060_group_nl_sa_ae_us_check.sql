-- Multi-entity group check: Netherlands (parent, EUR) + Saudi Arabia (SAR) + UAE (AED, 80% owned) + United States (USD).
-- Run inside one transaction AFTER migration 3060. It always ends with RAISE EXCEPTION 'DRYRUN ...', so nothing is kept.
-- One real owner creates four companies, installs each country pack, groups them under the Dutch parent,
-- books sales, an intercompany sale NL -> AE and a management fee US -> SA, sets group rates and consolidates in EUR.
-- Every check is {s: what, ok: true/false, ...}; the run passes when no row has ok = false.
DO $t$
DECLARE
  o uuid := '904f6277-9896-4e95-9a83-db71478f19eb';   -- real owner who builds the group
  outsider uuid := '684da5d4-b128-4226-b8b8-e191b2544688';   -- real owner of other companies: the outsider
  nl uuid; sa uuid; ae uuid; us uuid; g uuid;
  c_nl uuid; c_sa uuid; c_ae uuid; c_us uuid;
  i_nl uuid; i_sa uuid; i_ae uuid; i_us uuid; ic_inv uuid; ic_fee uuid;
  w jsonb; pl jsonb; bs jsonb; v jsonb; d jsonb; n numeric; m numeric; k int; pend uuid; pend2 uuid;
  r jsonb := '[]'::jsonb;
  from_d date := '2026-01-01'; to_d date := '2026-06-30';
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object('sub', o, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  EXECUTE 'SET LOCAL ROLE authenticated';

  -- 1. Four companies, each with its own country pack
  nl := (public.create_tenant('GM Check Holding B.V.')).id;
  sa := (public.create_tenant('GM Check Arabia LLC')).id;
  ae := (public.create_tenant('GM Check Gulf FZ-LLC')).id;
  us := (public.create_tenant('GM Check Americas Inc.')).id;
  PERFORM accounting.install_country_pack(nl, 'NL');
  PERFORM accounting.install_country_pack(sa, 'SA');
  PERFORM accounting.install_country_pack(ae, 'AE');
  PERFORM accounting.install_country_pack(us, 'US');
  PERFORM core.set_country(nl, 'NL', true, true);
  PERFORM core.set_country(sa, 'SA', true, true);
  PERFORM core.set_country(ae, 'AE', true, true);
  PERFORM core.set_country(us, 'US', true, true);

  r := r || jsonb_build_object('s', 'base currencies EUR/SAR/AED/USD',
    'ok', accounting.base_currency(nl) = 'EUR' AND accounting.base_currency(sa) = 'SAR' AND accounting.base_currency(ae) = 'AED' AND accounting.base_currency(us) = 'USD',
    'got', jsonb_build_array(accounting.base_currency(nl), accounting.base_currency(sa), accounting.base_currency(ae), accounting.base_currency(us)));

  -- 2. Group with the Dutch company as parent, UAE 80% owned
  g := accounting.create_group(nl, 'GM Check Group', 'EUR');
  PERFORM accounting.add_group_company(nl, sa);
  PERFORM accounting.add_group_company(nl, ae);
  PERFORM accounting.add_group_company(nl, us);
  PERFORM accounting.set_group_ownership(nl, nl, 100, true);
  PERFORM accounting.set_group_ownership(nl, ae, 80, false);
  EXECUTE 'RESET ROLE';   -- group_parent / group_share are internal helpers
  r := r || jsonb_build_object('s', 'parent is the Dutch company', 'ok', accounting.group_parent(g) = nl);
  r := r || jsonb_build_object('s', 'UAE share 80%', 'ok', accounting.group_share(g, ae) = 0.8);
  EXECUTE 'SET LOCAL ROLE authenticated';

  -- 3. Group rates (EUR per 1 unit): opening on 1 Jan, period average and closing on 30 Jun
  PERFORM accounting.save_group_rate(nl, 'SAR', from_d, 0.25, 0.25);
  PERFORM accounting.save_group_rate(nl, 'AED', from_d, 0.25, 0.25);
  PERFORM accounting.save_group_rate(nl, 'USD', from_d, 0.92, 0.92);
  PERFORM accounting.save_group_rate(nl, 'SAR', to_d, 0.24, 0.245);
  PERFORM accounting.save_group_rate(nl, 'AED', to_d, 0.245, 0.248);
  PERFORM accounting.save_group_rate(nl, 'USD', to_d, 0.90, 0.91);

  -- 4. Opening capital 100,000 local in each company
  PERFORM accounting.create_journal_entry(t.id, from_d, 'Share capital', jsonb_build_array(
      jsonb_build_object('account_id', (SELECT id FROM accounting.accounts WHERE tenant_id = t.id AND code = '1000'), 'debit', 100000),
      jsonb_build_object('account_id', (SELECT id FROM accounting.accounts WHERE tenant_id = t.id AND code = '3000'), 'credit', 100000)))
    FROM (SELECT unnest(ARRAY[nl, sa, ae, us]) AS id) t;

  -- 5. One outside sale per company, taxed with that company's own pack rate (US: no state sales tax set)
  INSERT INTO accounting.customers (tenant_id, name) VALUES (nl, 'Rotterdam Retail B.V.') RETURNING id INTO c_nl;
  INSERT INTO accounting.customers (tenant_id, name) VALUES (sa, 'Riyadh Trading Co.') RETURNING id INTO c_sa;
  INSERT INTO accounting.customers (tenant_id, name) VALUES (ae, 'Dubai Marina Towers') RETURNING id INTO c_ae;
  INSERT INTO accounting.customers (tenant_id, name) VALUES (us, 'Austin Supply LLC') RETURNING id INTO c_us;
  EXECUTE 'RESET ROLE';   -- invoices are created by the gateway (service role) in the app
  INSERT INTO accounting.invoices (tenant_id, customer_id, invoice_date, due_date, amount, line_items, description)
    VALUES (nl, c_nl, '2026-03-15', '2026-04-14', 0, jsonb_build_array(jsonb_build_object('description', 'Consulting', 'quantity', 1, 'unit_price', 1000,
      'tax_rate_id', (SELECT id FROM accounting.tax_rates WHERE tenant_id = nl AND rate = 21 LIMIT 1))), 'NL sale') RETURNING id INTO i_nl;
  INSERT INTO accounting.invoices (tenant_id, customer_id, invoice_date, due_date, amount, line_items, description)
    VALUES (sa, c_sa, '2026-03-15', '2026-04-14', 0, jsonb_build_array(jsonb_build_object('description', 'Consulting', 'quantity', 1, 'unit_price', 4000,
      'tax_rate_id', (SELECT id FROM accounting.tax_rates WHERE tenant_id = sa AND rate = 15 LIMIT 1))), 'SA sale') RETURNING id INTO i_sa;
  INSERT INTO accounting.invoices (tenant_id, customer_id, invoice_date, due_date, amount, line_items, description)
    VALUES (ae, c_ae, '2026-03-15', '2026-04-14', 0, jsonb_build_array(jsonb_build_object('description', 'Consulting', 'quantity', 1, 'unit_price', 4000,
      'tax_rate_id', (SELECT id FROM accounting.tax_rates WHERE tenant_id = ae AND rate = 5 LIMIT 1))), 'AE sale') RETURNING id INTO i_ae;
  INSERT INTO accounting.invoices (tenant_id, customer_id, invoice_date, due_date, amount, line_items, description)
    VALUES (us, c_us, '2026-03-15', '2026-04-14', 0, jsonb_build_array(jsonb_build_object('description', 'Consulting', 'quantity', 1, 'unit_price', 1000)), 'US sale')
    RETURNING id INTO i_us;
  UPDATE accounting.invoices SET status = 'sent' WHERE id IN (i_nl, i_sa, i_ae, i_us);
  EXECUTE 'SET LOCAL ROLE authenticated';

  SELECT jsonb_object_agg(t.name, i.tax_amount) INTO v FROM accounting.invoices i JOIN public.tenants t ON t.id = i.tenant_id WHERE i.id IN (i_nl, i_sa, i_ae, i_us);
  r := r || jsonb_build_object('s', 'each company taxes with its own rate (NL 21% = 210, SA 15% = 600, AE 5% = 200, US 0)',
    'ok', (SELECT tax_amount FROM accounting.invoices WHERE id = i_nl) = 210 AND (SELECT tax_amount FROM accounting.invoices WHERE id = i_sa) = 600
      AND (SELECT tax_amount FROM accounting.invoices WHERE id = i_ae) = 200 AND (SELECT tax_amount FROM accounting.invoices WHERE id = i_us) = 0, 'got', v);
  EXECUTE 'RESET ROLE';
  SELECT jsonb_object_agg(t.name, (SELECT jsonb_agg(DISTINCT trim_scale(x.rate) ORDER BY trim_scale(x.rate)) FROM accounting.tax_rates x WHERE x.tenant_id = t.id)) INTO v
    FROM public.tenants t WHERE t.id IN (nl, sa, ae, us);
  r := r || jsonb_build_object('s', 'tax rate lists stay separate per company',
    'ok', NOT EXISTS (SELECT 1 FROM accounting.tax_rates WHERE tenant_id = sa AND rate IN (21, 9, 5))
      AND NOT EXISTS (SELECT 1 FROM accounting.tax_rates WHERE tenant_id = nl AND rate IN (15, 5))
      AND NOT EXISTS (SELECT 1 FROM accounting.tax_rates WHERE tenant_id = us AND rate > 0), 'got', v);
  SELECT jsonb_object_agg(t.name, jsonb_build_object('pack', p.code, 'einvoicing', cp.pack #>> '{einvoicing,mandate}', 'local_book', p.result->>'local_book',
      'corporate_rate', (SELECT corporate_rate FROM accounting.tax_settings s WHERE s.tenant_id = t.id), 'accounts', (SELECT count(*) FROM accounting.accounts a WHERE a.tenant_id = t.id)))
    INTO v FROM public.tenants t JOIN accounting.tenant_packs p ON p.tenant_id = t.id AND p.kind = 'country' JOIN accounting.country_packs cp ON cp.country = p.code
    WHERE t.id IN (nl, sa, ae, us);
  r := r || jsonb_build_object('s', 'own pack, e-invoicing rule and corporate tax per company (NL none, SA live, AE phased, US none)',
    'ok', (v #>> '{GM Check Holding B.V.,einvoicing}') = 'none' AND (v #>> '{GM Check Arabia LLC,einvoicing}') = 'live'
      AND (v #>> '{GM Check Gulf FZ-LLC,einvoicing}') = 'phased' AND (v #>> '{GM Check Americas Inc.,einvoicing}') = 'none'
      AND (v #>> '{GM Check Holding B.V.,corporate_rate}')::numeric = 25.8 AND (v #>> '{GM Check Arabia LLC,corporate_rate}')::numeric = 20, 'got', v);
  EXECUTE 'SET LOCAL ROLE authenticated';

  -- 6. Intercompany: NL sells to AE (EUR 500 at 4.00 AED), US charges SA a management fee (USD 200 at 3.75 SAR)
  ic_inv := accounting.create_intercompany_invoice(nl, ae, '2026-04-01', '2026-05-01',
    jsonb_build_array(jsonb_build_object('description', 'Equipment resale', 'quantity', 1, 'unit_price', 500,
      'expense_account', (SELECT id FROM accounting.accounts WHERE tenant_id = ae AND code = '6000'))), 4.0, 'Equipment for Dubai');
  ic_fee := accounting.create_intercompany(nl, 'charge', us, sa, '2026-05-01', 200, 3.75,
    (SELECT id FROM accounting.accounts WHERE tenant_id = us AND code = '4000'), (SELECT id FROM accounting.accounts WHERE tenant_id = sa AND code = '6000'),
    'Q2 management fee');
  r := r || jsonb_build_object('s', 'intercompany sale NL->AE and fee US->SA recorded', 'ok', ic_inv IS NOT NULL AND ic_fee IS NOT NULL);
  EXECUTE 'RESET ROLE';
  r := r || jsonb_build_object('s', 'buyer side books in its own currency (AE bill 2,000 AED; SA cost 750 SAR)',
    'ok', (SELECT b.base_amount FROM accounting.intercompany_invoices x JOIN accounting.bills b ON b.id = x.bill_id WHERE x.id = ic_inv) = 2000
      AND (SELECT to_amount FROM accounting.intercompany_entries WHERE id = ic_fee) = 750);
  EXECUTE 'SET LOCAL ROLE authenticated';

  -- 7. Consolidation worksheet in EUR, run from the parent
  w := accounting.consolidation_worksheet(nl, from_d, to_d)::jsonb;
  r := r || jsonb_build_object('s', 'group balance sheet balances', 'ok', (w->>'balanced')::boolean, 'diff', w->'check_difference');
  r := r || jsonb_build_object('s', 'group trial balance debits = credits', 'ok', (w #>> '{totals,tb_debit}')::numeric = (w #>> '{totals,tb_credit}')::numeric,
    'dr', w #> '{totals,tb_debit}', 'cr', w #> '{totals,tb_credit}');
  -- outside revenue only, translated at average rates: 1000 + 4000*0.245 + 4000*0.248 + 1000*0.91 = 3,882.00
  r := r || jsonb_build_object('s', 'group revenue = outside sales only at average rates (3,882.00)', 'ok', (w #>> '{totals,revenue}')::numeric = 3882,
    'got', w #> '{totals,revenue}');
  SELECT coalesce(sum((x->>'consolidated')::numeric), 0) INTO n FROM jsonb_array_elements(w->'profit_and_loss') x WHERE x->>'code' = '6000';
  r := r || jsonb_build_object('s', 'intercompany costs eliminated (6000 nets to 0)', 'ok', n = 0, 'got', n);
  SELECT coalesce(sum((x->>'consolidated')::numeric), 0) INTO n FROM jsonb_array_elements(w->'balance_sheet') x WHERE x->>'code' IN ('1300', '2300');
  r := r || jsonb_build_object('s', 'due from / due to group companies eliminated', 'ok', n = 0, 'got', n);
  -- receivables: NL 1,210 + SA 4,600*0.24 + AE 4,200*0.245 + US 1,000*0.90 (the EUR 500 intercompany invoice removed) = 4,243.00
  SELECT coalesce(sum((x->>'consolidated')::numeric), 0) INTO n FROM jsonb_array_elements(w->'balance_sheet') x WHERE x->>'code' = '1200';
  r := r || jsonb_build_object('s', 'receivables at closing rates, intercompany invoice removed (4,243.00)', 'ok', n = 4243, 'got', n);
  -- each company's VAT stays its own liability: NL 210 + SA 600*0.24 + AE 200*0.245 = 403.00
  SELECT coalesce(sum((x->>'consolidated')::numeric), 0) INTO n FROM jsonb_array_elements(w->'balance_sheet') x WHERE x->>'code' = '2100';
  r := r || jsonb_build_object('s', 'tax payable = sum of local VAT at closing rates (403.00)', 'ok', n = 403, 'got', n);
  -- NCI: 20% of the UAE profit (4,000 - 2,000 AED) * 0.248 = 99.20
  r := r || jsonb_build_object('s', 'minority share of profit = 20% of UAE profit (99.20)', 'ok', (w #>> '{totals,profit_nci}')::numeric = 99.2, 'got', w #> '{totals,profit_nci}');
  r := r || jsonb_build_object('s', 'minority interest shown in equity', 'ok', (w #>> '{totals,nci}')::numeric > 0, 'got', w #> '{totals,nci}');
  r := r || jsonb_build_object('s', 'translation reserve is recorded (rates moved)', 'ok', coalesce((w #>> '{totals,translation_reserve}')::numeric, 0) <> 0,
    'got', w #> '{totals,translation_reserve}');
  r := r || jsonb_build_object('s', 'totals', 'ok', true, 'got', w->'totals');

  -- 8. Older group screens (Accounting > Company group) on the same data. KNOWN GAP (not fixed here: it needs the
  -- existing consolidated_pl / consolidated_bs to be replaced): they eliminate Due from / Due to and register charges,
  -- but not intercompany INVOICES, so the EUR 500 NL->AE sale stays in group revenue (4,382 instead of 3,882) and the
  -- open invoice stays in receivables. Net income is still right. The Consolidation worksheet (section 7) is right.
  pl := accounting.consolidated_pl(nl, from_d, to_d)::jsonb;
  r := r || jsonb_build_object('s', 'KNOWN GAP Company group P&L keeps the intercompany invoice in revenue (4,382; worksheet 3,882), net income matches',
    'ok', (pl->>'net_income')::numeric = (w #>> '{totals,profit}')::numeric, 'known_gap', (pl->>'total_revenue')::numeric <> 3882,
    'revenue', pl->'total_revenue', 'net_income', pl->'net_income');
  bs := accounting.consolidated_bs(nl, to_d)::jsonb;
  r := r || jsonb_build_object('s', 'Company group balance sheet balances', 'ok', (bs->>'balanced')::boolean,
    'known_gap', (bs->>'total_assets')::numeric <> (w #>> '{totals,assets}')::numeric, 'assets', bs->'total_assets', 'worksheet_assets', w #> '{totals,assets}');

  -- 9. Group dashboard and the new pieces (migration 3060)
  d := accounting.group_entities_overview(nl)::jsonb;
  r := r || jsonb_build_object('s', 'dashboard lists 4 entities with country, currency, pack status',
    'ok', jsonb_array_length(d->'entities') = 4
      AND (SELECT bool_and(e->>'country' IS NOT NULL AND e->>'currency' IS NOT NULL AND e->>'pack_status' = 'verified') FROM jsonb_array_elements(d->'entities') e),
    'got', (SELECT jsonb_agg(jsonb_build_object('n', e->>'name', 'c', e->>'country', 'cur', e->>'currency', 'st', e->>'pack_status', 'parent', e->'is_parent', 'own', e->'ownership_pct'))
            FROM jsonb_array_elements(d->'entities') e));
  r := r || jsonb_build_object('s', 'next VAT return due dates per country (US none)',
    'ok', (SELECT count(*) FROM jsonb_array_elements(d->'entities') e WHERE e->'next_tax_return'->>'due_on' IS NOT NULL) = 3
      AND (SELECT e->'next_tax_return' FROM jsonb_array_elements(d->'entities') e WHERE e->>'country' = 'US') = 'null'::jsonb,
    'got', (SELECT jsonb_object_agg(e->>'country', e->'next_tax_return') FROM jsonb_array_elements(d->'entities') e));
  r := r || jsonb_build_object('s', 'open intercompany balances: NL<-AE 500 EUR invoice, US<-SA 200 USD fee',
    'ok', (SELECT count(*) FROM jsonb_array_elements(d->'open_intercompany') b) = 2
      AND EXISTS (SELECT 1 FROM jsonb_array_elements(d->'open_intercompany') b WHERE (b->>'from')::uuid = nl AND (b->>'to')::uuid = ae AND (b->>'owed_from')::numeric = 500 AND (b->>'owed_to')::numeric = 2000)
      AND EXISTS (SELECT 1 FROM jsonb_array_elements(d->'open_intercompany') b WHERE (b->>'from')::uuid = us AND (b->>'to')::uuid = sa AND (b->>'owed_from')::numeric = 200 AND (b->>'owed_to')::numeric = 750),
    'got', d->'open_intercompany');
  r := r || jsonb_build_object('s', 'missing transfer pricing policy flagged for both pairs',
    'ok', jsonb_array_length(d->'pairs_without_policy') = 2, 'got', d->'pairs_without_policy');

  -- transfer pricing note
  PERFORM accounting.save_transfer_pricing(nl, NULL, jsonb_build_object('from_tenant', us, 'to_tenant', sa, 'kind', 'management_fee',
    'method', 'cost_plus', 'markup_pct', 5, 'note', 'Head office services at cost plus 5% (OECD low value-adding services).', 'reviewed_on', '2026-06-30'));
  PERFORM accounting.save_transfer_pricing(nl, NULL, jsonb_build_object('from_tenant', nl, 'to_tenant', ae, 'kind', 'goods',
    'method', 'cup', 'note', 'Same price list as outside dealers.'));
  d := accounting.group_entities_overview(nl)::jsonb;
  r := r || jsonb_build_object('s', 'transfer pricing notes saved, nothing left unflagged', 'ok', jsonb_array_length(d->'policies') = 2 AND jsonb_array_length(d->'pairs_without_policy') = 0);
  BEGIN
    PERFORM accounting.save_transfer_pricing(nl, NULL, jsonb_build_object('from_tenant', nl, 'to_tenant', nl, 'kind', 'goods', 'method', 'cup', 'note', 'x'));
    r := r || jsonb_build_object('s', 'same company on both sides refused', 'ok', false);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s', 'same company on both sides refused', 'ok', true, 'err', SQLERRM); END;
  BEGIN
    PERFORM accounting.save_transfer_pricing(nl, NULL, jsonb_build_object('from_tenant', nl, 'to_tenant', '57ac5e69-0b2e-45da-98b1-fb99e77f1d74', 'kind', 'goods', 'method', 'cup', 'note', 'x'));
    r := r || jsonb_build_object('s', 'company outside the group refused', 'ok', false);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s', 'company outside the group refused', 'ok', true, 'err', SQLERRM); END;

  -- group approvals: limit 1,000 EUR; a 2,000 USD fee needs approval, the requester cannot approve it alone
  PERFORM accounting.save_group_approval_limit(nl, 1000);
  v := accounting.request_group_intercompany(nl, jsonb_build_object('kind', 'charge', 'from_tenant', us, 'to_tenant', sa, 'entry_date', '2026-06-15',
    'amount', 2000, 'rate', 3.75, 'from_account', (SELECT id FROM accounting.accounts WHERE tenant_id = us AND code = '4000'),
    'to_account', (SELECT id FROM accounting.accounts WHERE tenant_id = sa AND code = '6000'), 'memo', 'Q2 IT support'))::jsonb;
  r := r || jsonb_build_object('s', '2,000 USD (1,840 EUR at 0.92) above the 1,000 EUR limit waits for approval', 'ok', v->>'status' = 'pending', 'got', v);
  pend := (v->>'id')::uuid;
  BEGIN
    PERFORM accounting.decide_group_request(nl, pend, true, NULL);
    r := r || jsonb_build_object('s', 'requester cannot approve own request', 'ok', false);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s', 'requester cannot approve own request', 'ok', true, 'err', SQLERRM); END;
  v := accounting.request_group_intercompany(nl, jsonb_build_object('kind', 'charge', 'from_tenant', us, 'to_tenant', sa, 'entry_date', '2026-06-15',
    'amount', 100, 'rate', 3.75, 'from_account', (SELECT id FROM accounting.accounts WHERE tenant_id = us AND code = '4000'),
    'to_account', (SELECT id FROM accounting.accounts WHERE tenant_id = sa AND code = '6000'), 'memo', 'Small recharge'))::jsonb;
  m := CASE WHEN v->>'status' = 'posted' AND v->>'posted' IS NOT NULL THEN 1 ELSE 0 END;
  r := r || jsonb_build_object('s', '100 USD under the limit posts straight away', 'ok', m = 1, 'got', v);
  BEGIN
    PERFORM accounting.create_intercompany(nl, 'charge', us, sa, '2026-06-20', 5000, 3.75,
      (SELECT id FROM accounting.accounts WHERE tenant_id = us AND code = '4000'), (SELECT id FROM accounting.accounts WHERE tenant_id = sa AND code = '6000'), 'Direct big fee');
    r := r || jsonb_build_object('s', 'direct entry above the limit (Company group page) refused', 'ok', false);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s', 'direct entry above the limit (Company group page) refused', 'ok', true, 'err', SQLERRM); END;
  v := accounting.request_group_intercompany(nl, jsonb_build_object('kind', 'invoice', 'from_tenant', nl, 'to_tenant', ae, 'entry_date', '2026-06-20',
    'due_date', '2026-07-20', 'rate', 4.0, 'memo', 'Second equipment batch', 'lines', jsonb_build_array(jsonb_build_object('description', 'Machines',
      'quantity', 2, 'unit_price', 1500, 'expense_account', (SELECT id FROM accounting.accounts WHERE tenant_id = ae AND code = '6000')))))::jsonb;
  pend2 := (v->>'id')::uuid;
  r := r || jsonb_build_object('s', 'EUR 3,000 intercompany invoice above the limit waits for approval', 'ok', v->>'status' = 'pending', 'got', v);
  PERFORM accounting.decide_group_request(nl, pend, false, 'Wrong quarter');
  d := accounting.group_entities_overview(nl)::jsonb;
  EXECUTE 'RESET ROLE';
  k := (SELECT count(*) FROM accounting.intercompany_entries WHERE group_id = g AND memo = 'Q2 IT support');
  EXECUTE 'SET LOCAL ROLE authenticated';
  r := r || jsonb_build_object('s', 'rejected request stays out of the books and is listed',
    'ok', k = 0
      AND EXISTS (SELECT 1 FROM jsonb_array_elements(d->'requests') q WHERE q->>'status' = 'rejected' AND q->>'decision_note' = 'Wrong quarter'));

  -- 10. Outsider and anonymous access
  PERFORM set_config('request.jwt.claims', json_build_object('sub', outsider, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  BEGIN PERFORM accounting.group_entities_overview(nl); r := r || jsonb_build_object('s', 'outsider: dashboard refused', 'ok', false);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s', 'outsider: dashboard refused', 'ok', true, 'err', SQLERRM); END;
  BEGIN PERFORM accounting.consolidation_worksheet(nl, from_d, to_d); r := r || jsonb_build_object('s', 'outsider: worksheet refused', 'ok', false);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s', 'outsider: worksheet refused', 'ok', true, 'err', SQLERRM); END;
  BEGIN PERFORM accounting.save_transfer_pricing(nl, NULL, jsonb_build_object('from_tenant', us, 'to_tenant', sa, 'kind', 'loan', 'method', 'other', 'note', 'x'));
    r := r || jsonb_build_object('s', 'outsider: transfer pricing refused', 'ok', false);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s', 'outsider: transfer pricing refused', 'ok', true, 'err', SQLERRM); END;
  BEGIN PERFORM accounting.decide_group_request(nl, pend2, true, NULL); r := r || jsonb_build_object('s', 'outsider: approval refused', 'ok', false);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s', 'outsider: approval refused', 'ok', true, 'err', SQLERRM); END;
  BEGIN PERFORM 1 FROM accounting.group_transfer_pricing LIMIT 1; r := r || jsonb_build_object('s', 'table read denied (transfer pricing)', 'ok', false);
  EXCEPTION WHEN insufficient_privilege THEN r := r || jsonb_build_object('s', 'table read denied (transfer pricing)', 'ok', true); END;
  BEGIN PERFORM 1 FROM accounting.group_requests LIMIT 1; r := r || jsonb_build_object('s', 'table read denied (requests)', 'ok', false);
  EXCEPTION WHEN insufficient_privilege THEN r := r || jsonb_build_object('s', 'table read denied (requests)', 'ok', true); END;
  BEGIN PERFORM 1 FROM accounting.group_settings LIMIT 1; r := r || jsonb_build_object('s', 'table read denied (settings)', 'ok', false);
  EXCEPTION WHEN insufficient_privilege THEN r := r || jsonb_build_object('s', 'table read denied (settings)', 'ok', true); END;
  EXECUTE 'RESET ROLE';
  r := r || jsonb_build_object('s', 'anon cannot call the new functions', 'ok',
    NOT has_function_privilege('anon', 'accounting.group_entities_overview(uuid)', 'execute')
    AND NOT has_function_privilege('anon', 'accounting.save_transfer_pricing(uuid, uuid, jsonb)', 'execute')
    AND NOT has_function_privilege('anon', 'accounting.request_group_intercompany(uuid, jsonb)', 'execute')
    AND NOT has_function_privilege('anon', 'accounting.decide_group_request(uuid, uuid, boolean, text)', 'execute')
    AND NOT has_function_privilege('anon', 'accounting.save_group_approval_limit(uuid, numeric)', 'execute')
    AND NOT has_function_privilege('anon', 'accounting.delete_transfer_pricing(uuid, uuid)', 'execute')
    AND NOT has_function_privilege('authenticated', 'accounting.group_request_post(accounting.group_requests)', 'execute')
    AND NOT has_function_privilege('authenticated', 'accounting.group_open_intercompany(uuid)', 'execute'));

  -- 11. A second person (made admin of all four companies) approves the invoice request: it posts, consolidation still balances
  INSERT INTO public.tenant_members (tenant_id, user_id, role) SELECT t, outsider, 'admin' FROM unnest(ARRAY[nl, sa, ae, us]) t
    ON CONFLICT (tenant_id, user_id) DO UPDATE SET role = 'admin';
  EXECUTE 'SET LOCAL ROLE authenticated';
  v := accounting.decide_group_request(sa, pend2, true, 'Checked against the order')::jsonb;
  r := r || jsonb_build_object('s', 'second admin approves: the intercompany invoice is created', 'ok', v->>'status' = 'approved' AND v->>'posted' IS NOT NULL, 'got', v);
  BEGIN PERFORM accounting.decide_group_request(sa, pend2, true, NULL); r := r || jsonb_build_object('s', 'cannot approve twice', 'ok', false);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s', 'cannot approve twice', 'ok', true, 'err', SQLERRM); END;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', o, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  w := accounting.consolidation_worksheet(nl, from_d, to_d)::jsonb;
  r := r || jsonb_build_object('s', 'after the approved invoice: still balanced, revenue still 3,882.00 (outside sales only)',
    'ok', (w->>'balanced')::boolean AND (w #>> '{totals,revenue}')::numeric = 3882, 'got', w #> '{totals,revenue}');
  d := accounting.group_entities_overview(nl)::jsonb;
  r := r || jsonb_build_object('s', 'open NL->AE balance now EUR 3,500 / AED 14,000',
    'ok', EXISTS (SELECT 1 FROM jsonb_array_elements(d->'open_intercompany') b WHERE (b->>'from')::uuid = nl AND (b->>'to')::uuid = ae AND (b->>'owed_from')::numeric = 3500 AND (b->>'owed_to')::numeric = 14000),
    'got', d->'open_intercompany');
  EXECUTE 'RESET ROLE';

  RAISE EXCEPTION 'DRYRUN %', jsonb_build_object('failed', (SELECT coalesce(jsonb_agg(e), '[]'::jsonb) FROM jsonb_array_elements(r) e WHERE e->>'ok' = 'false'),
    'checks', jsonb_array_length(r), 'all', r);
END $t$;
