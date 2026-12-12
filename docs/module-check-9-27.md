# Module check 9-27 (2026-12-12)

Branch `build/module-check-9-27` (worktree `D:\erp-module-check-9-27`), not pushed. Every test ran on production
Supabase `tgnlwebvbuppafytztym` inside DO blocks ending in `RAISE EXCEPTION 'TEST ...'`, so nothing was saved.
No migration was applied live. Email sending skipped (known outage).

Method per module: plpgsql_check over every plpgsql function, cross-company FK check (parent vs child tenant_id),
main frontend flow end to end in Test Cool Air HVAC (Northwind where HVAC had no data), journal/VAT/trial balance
where money moves. Each fix was re-run rolled back by the integrator (applied twice: idempotent, each target
patched exactly once).

Note: 4903 (`accounting.with_default_tax`) was found LIVE in production during this run (applied by another
session), so 5000 and 5050 can be applied on their own.

## Summary

| # | Module | Schema | Fns checked | Real errors | FK links / mismatches | Fix |
|---|---|---|---|---|---|---|
| 9 | Projects | projects | 314 | 0 (+ known VAT gap) | 139 / 0 | 5000 (de0e26cb7) |
| 10 | Governance & risk | grc | 232 | 0 | 87 / 0 | - |
| 11 | Learning | learning | 182 | 1 | 99 / 0 | 5020 (861f93ad9) |
| 12 | Marketing | marketing | 283 | 0 (3 false positives) | 72 / 0 | - |
| 13 | Revenue | revenue | 132 | 0 | 69 / 0 | - |
| 14 | Procurement | procure | 120 | 0 (+ VAT gap found in flow) | 80 / 0 | 5050 (4afb81795) |
| 15 | Planning | planning | 314 | 0 (2 false positives) | 28 / 0 | - |
| 16 | Marketplace | market | 88 | 0 (1 false positive) | 46 / 0 | - |
| 17 | Chat | chat | 115 | 0 | 23 / 0 | - |
| 18 | Compensation | comp | 46 | 0 | 34 / 0 | - |
| 19 | Spend | spend | 61 | 0 | 39 / 0 | - |
| 20 | Docs | docs | 74 | 0 | 31 / 0 | - |
| 21 | Treasury | treasury | 56 | 0 | 7 / 0 | - |
| 22 | Analytics | analytics | 161 | 0 (1 false positive) | 11 / 0 | - |
| 23 | Social | social | 63 | 0 | 11 / 0 | - |
| 24 | Discovery | discovery | 60 | 0 | 11 / 0 | - |
| 25 | Workforce | workforce | 43 | 0 (2 guarded) | 22 / 0 | - |
| 26 | IoT | iot | 41 | 0 (1 false positive) | 5 / 0 | - |
| 27 | E-invoicing | einvoice | 184 | 0 | 23 / 0 | - |

Total: 2,569 functions checked, 837 cross-company links checked, 0 cross-company rows.

## Per module detail

### 9 Projects (projects)
- 314 fns, 0 errors. 139 FK links, 0 mismatches.
- Known gap: 4 invoice makers carry no VAT (before: milestone 1,000 + 0 VAT).
- Fix 5000_module_check_projects.sql (needs 4903 first): wraps lines in accounting.with_default_tax for invoice_milestone, invoice_time, release_retention, create_progress_claim; retention-deduction line uses p_tax_rate so it matches the claim line.
- Test (4903 + 5000, rolled back): milestone 10,000+500=10,500; time 8h x 200 =1,600+80; progress claim 50,000-5,000 retention =45,000+2,250; retention release 5,000+250. All Dr 1200 / Cr 4000 / Cr 2100. Total VAT 2,500 = 5% of 50,000. TB 74,680=74,680.
- Affects: project milestone/time invoicing, /dashboard/projects/contracts progress claims + retention; tenants with a default or single active tax rate.
### 10 Governance & risk (grc)
- 232 fns, 0 errors. 87 FK links, 0 mismatches.
- Flow: save_risk (4x5=20 inherent, 2x3=6 residual), save_control, link_risk_control, add_evidence, save_risk_action, review_risk (+3 months -> 2027-03-12), risk_register, report_incident, save_incident (closed), delete_risk_record. All OK. No money.
- Not run end to end: speak-up, vendors, trust centre, zero-trust, safety, board.
- No bugs, no migration.
### 11 Learning (learning)
- 182 fns, 1 raw error, 1 real: school_tt_autobuild fails "record n is not assigned yet" when p_clear=true (DELETE alias n clashes with loop var).
- 99 FK links, 0 mismatches.
- Flow: school fees term billing: invoice 2,300 (2,400 - 100 sibling discount); Dr 1200 AR 2,300 / Cr 4000 2,300; rerun -> already_billed 2. VAT 0 (education zero-rated; books line = 4903 gap).
- Fix 5020_module_check_learning.sql: alias -> tn, delete scoped to tenant. Test: build {"placed":3} and rebuild-with-clear {"placed":3}, 3 rows.
- Affects: all companies using school timetable rebuild (/dashboard/school).
### 12 Marketing (marketing)
- 283 fns, 3 raw errors, all temp-table false positives (segment_refresh_core, event_followup, funnel); 0 real.
- 72 FK links, 0 mismatches.
- Flow: campaign create/save/delete (stop-draft refused), landing page create/publish/delete, journey save+activate, ad spend 250.50 (negative refused; no journal), referral code ALI-ED8P + 10% discount (idempotent), content library, funnel. Cross-tenant writes refused. No email sent.
- No bugs, no migration.
### 13 Revenue (revenue)
- 132 plpgsql fns, 0 errors. 69 FK links, 0 mismatches.
- Flow 1: quote 2x500 +5% -> order_from_quote 1,050 (contract, 1 obligation 1,000) -> activate_contract -> invoice_order 1,050: Dr 1200 1,050 / Cr 4000 1,000 / Cr 2100 50. run_recognition 0 (obligation not done; expected). TB 1,050=1,050.
- Flow 2: order 4x100 -> delivery 3 (DN-0001), COGS Dr 5000/Cr 1400 6 -> invoice_delivery 315 (Dr 1200 315/Cr 4000 300/Cr 2100 15) -> return 1, restock Dr 1400/Cr 5000 2 -> credit note 105 (Dr 4000 100, Dr 2100 5, Cr 1200 105). Stock 8. TB 428=428.
- Note (not chased): inventory.move_stock_at receipt posts no journal (Inventory module scope).
- No bugs, no migration.
### 14 Procurement (procure)
- 120 fns, 0 errors. 80 FK links, 0 mismatches.
- Flow: save_request -> submit -> decide (owner approves) -> order_request PO-0001 1,000 -> receive GR-0001 (Dr 1400 1,000 / Cr 2150 1,000) -> bill_purchase_order -> bill_match matched.
- Bug: order_request and award_rfq build PO lines with no tax rate; BILL-0001 1,000 + 0 VAT; all 3 PO-linked bills in prod have tax 0.
- Fix 5050_module_check_procure.sql: wrap lines in accounting.with_default_tax (helper confirmed live in prod 2026-12-12: 4903 has been applied).
- Test: PO 1,050; bill 1,000 + 50 = 1,050 matched; Dr 1400 1,000, Dr 2100 50, Cr 2000 1,050; GRNI clears; TB 3,050=3,050.
- Not fixed: create_calloff same gap (low priority); bill_match says pay_ready for draft bill (minor).
- Policy choice: default rate applied even to unregistered suppliers (bill stays draft, editable).
### 15 Planning (planning)
- 314 plpgsql fns, 2 raw errors, both temp-table false positives (seed_from_actuals ran fine; approve_tax_calendar_sync gives expected Not found). 28 FK links, 0 mismatches.
- Flow (Test Cool Air: all zero, no journals; repeated on Northwind): seed from actuals Sep-Nov 2026 -> 12 drivers, 9 people; 4000 Oct 14,345.64, year 217,467.91; edit cell 12,345 -> manual; budget vs actual Oct: revenue 12,345 vs 21,571.81 (matches ledger), costs 52,068.59 vs 8,990.11. No journals posted by module.
- Oddity: planning.compare returns key "months" twice (12 and list); chart works.
- No bugs, no migration.
### 16 Marketplace (market)
- 88 fns, 1 raw error: rate_change_guard "no field fee_pct" = shared trigger false positive (branches on tg_table_name). 46 FK links, 0 mismatches.
- Flow: settings (payouts acct 5000, fee 12%), seller + KYC verified, listing AC filter 250 x10; order 2 units 500 (fee 60, net 440); second order refunded (stock back to 8); run_payouts 440 -> bill SP-0001 440 tax 0; bulk_bills: Dr 5000 440 / Cr 2000 440; TB 440=440. Partner save + calculate_commissions OK (empty data).
- Not end to end: create_statement / bill_statement (needs approved deal + paid invoice).
- Payout bill no VAT: treated as pass-through (correct).
- No bugs, no migration.
### 17 Chat (chat)
- 115 fns, 0 errors. 23 FK links, 0 mismatches.
- Flow: help category + published article (slug how-to-reset-ac) + delete; inbox settings + webhook token; inbound email -> new thread; inbox list; internal note; close thread; helpdesk summary. Reply/retry skipped (email outage). Bot screens go via /api/chatbot (backend, not tested).
- Minor: thread still unread:true after owner opens it (may be by design).
- No bugs, no migration.
### 18 Compensation (comp)
- 46 plpgsql fns, 0 errors. 34 FK links, 0 mismatches.
- Flow: grade G5 band 80k/100k/120k, base 90,000 (compa 0.900); merit cycle 5% + 1,000 bonus -> 94,500 (compa 0.945, 2 history rows, AED); benefits plan + window + enrol + approve; equity 4,800 options strike 2, price 10, 12m cliff/48m -> 2,300 vested, value 18,400 vested / 20,000 unvested. No journal (module posts nothing).
- No bugs, no migration.
### 19 Spend (spend)
- 61 fns, 0 errors. 39 FK links, 0 mismatches.
- Flow: advance 500 (Dr 1160/Cr 1000), return 200 (Dr 1000/Cr 1160), void; card statement import 3 lines -> 2 added, 1 duplicate skipped; review purchase 105 (Dr 6000/Cr 2520), refund 20 reverse; pay card 85 (Dr 2520/Cr 1000); TB 1,610=1,610. Requests: self-approval refused; limit 3,000 approved at 2,500; new-card request creates card.
- Note: card spend posts gross to expense, no input-VAT split (statement lines carry no VAT; design choice, no reclaim).
- No bugs, no migration.
### 20 Docs (docs)
- 74 fns, 0 errors. 31 FK links, 0 mismatches.
- Flow: workspaces (auto default), folders create/rename/delete (non-empty refused), upload_start + upload_finish (PDF), doc update/trash/restore, record links add/remove, share_create/share_open, e-sign create/get/cancel (send/remind skipped: email), KB save/edit/search/favourite/revert/trash/restore, SOP save/publish/acknowledge, file requests create/cancel. Version approval: self-approval refused; full path not run (1 member). No money.
- Observation: docs.link_add does not check the linked record exists in the same company (rows stay in caller's tenant; low risk).
- No bugs, no migration.
### 21 Treasury (treasury)
- 56 fns, 0 errors. 7 FK links, 0 mismatches.
- Flow: overview, min cash 50,000, term loan AED 200k @6.5%, revolver 100k limit / 20k drawn, USD 10,000 sell hedge @3.6725, buy 10 AAPL @200 + 1 fee (cost 2,001); oversell 20 refused. cash_cockpit, command_centre, risk_overview, bond_overview, deriv_book, desk, payment_runs_list, attribution_proxies, set_targets all ran. Payment run (Northwind): created; self-approval blocked; bank file needs 2 approvers; mark-sent needs download. Post-approval path not run (1 member). No journals (registers only).
- No bugs, no migration.
### 22 Analytics (analytics)
- 161 plpgsql fns, 1 raw error (process_mining pm_rows temp table, false positive; ran fine). 11 FK links, 0 mismatches.
- Flow: save_dashboard, save_tile (Sales by month), run_tile (AED, empty rows: 0 invoices), reorder_tiles, list_dashboards, save_alert (next 2026-12-13 08:00 UTC), rollup_rebuild 400 days, rollup_series 30 days, process_mining, delete tile/dashboard. fix_scenario_save refuses (no data; expected). No money.
- Not run: ceo_*, strategic_review_save, framework_item_delete.
- No bugs, no migration.
### 23 Social (social)
- 63 plpgsql fns, 0 errors. 11 FK links, 0 mismatches.
- Flow (inbox.tsx, listening.tsx): save_inbox_item, inbox, inbox_update (done), inbox_sync_info (no accounts), listen_save matched 1, listen_scan_now 0 more, listen_list, listen_mark reviewed (1 row), listen_overview week 1, deletes. No money, no network calls.
- No bugs, no migration.
### 24 Discovery (discovery)
- 60 plpgsql fns, 0 errors. 11 FK links, 0 mismatches.
- Flow: save_profile, save_source (RSS), add_prospects 2, set_watch, add_to_crm (lead Acme Cooling, source "Discovery: Test feed"), dismiss, overview, prospect_search 2, prospect list save/add/export, savings quote save/remove, save_research_settings, delete_source (lead kept). No money, no AI/outreach.
- Not run: connector-key RPCs, research runs.
- Minor: save_research_settings fails on empty payload (screen always sends all fields).
- No bugs, no migration.
### 25 Workforce (workforce)
- 43 fns, 2 raw errors (procurement.contracts missing) in check_contract/contracts: guarded by existence check, not bugs. Side effect: engagement contract picker always "not available" (contracts live in clm/revenue/platform). 22 FK links, 0 mismatches.
- Flow: contractor + engagement 100 AED/h; portal logs 40h; approved; bill_engagement BILL-0001 4,000 VAT 0 (vendor auto-created); approve: Dr 6000 4,000 / Cr 2000 4,000; TB 4,000=4,000. Milestone 2,500 accepted + billed. Job request 500/day -> vendor invite -> candidate 450 selected -> contractor + planned engagement.
- Decision: contractor bills carry no VAT (fine for individuals; VAT-registered agencies would need 5% input VAT).
- No bugs, no migration.
### 26 IoT (iot)
- 41 plpgsql fns, 1 raw error (after_readings "fresh" = trigger transition table, false positive; ran fine). 5 FK links, 0 mismatches.
- Flow: save_device (iotk_ key), ingest; rule temp>30 + reading 35 -> alert, ack, resolve; simulate 144 (1 device 6h) + 432 (all 24h); history/detail/health/overview/tiles/summary/map/rules_list; geofence 500 m leave -> 1 alert; rule off; key revoke -> "Invalid device key"; purge_simulated 576; delete_device refuses real readings (archive). Northwind lookup -> Not found. No money.
- Note: same-metric readings in one batch with no timestamp collapse as duplicates (by design).
- No bugs, no migration.
### 27 E-invoicing (einvoice)
- 184 plpgsql fns, 0 errors. 23 FK links, 0 mismatches.
- Flow (UAE): customer Gulf Towers FM; with_default_tax + issue_invoice_from_lines INV-0001 1,000 + 50 = 1,050 (Dr 1200 1,050 / Cr 4000 1,000 / Cr 2100 50); uae_save_profile TRN 100123456700003 -> 0235:1001234567, DXB, flick sandbox; uae_save_buyer 0235:1009876543; uae_data correct; credit note 105 (VAT 5, reason VD; Cr 1200 105 / Dr 4000 100 / Dr 2100 5); submission queued -> accepted (attempts 2); uae_doc/batch/overview OK; TB 1,155=1,155. Nothing sent to any authority.
- Low: uae_submission_save does not check ref_id belongs to tenant (no data exposure; route checks via uae_data).
- No bugs, no migration.


## Product decisions raised (not changed)
- Spend: (card VAT fixed by 5100: the reviewer marks VAT per charge; posting splits it to 2100.)
- Workforce: (contractor-bill VAT fixed by 5160: suppliers with a tax number get the default rate.) Engagement contract picker reads missing `procurement.contracts`, so it always shows "not available".
- Procurement: `bill_match` reports a draft bill as `pay_ready`. (The call-off VAT gap is fixed by 5051.)
- 5050 fills the default rate even for unregistered suppliers; bills stay drafts and can be corrected.
- Low-risk tenant checks: `docs.link_add` and `einvoice.uae_submission_save` accept ids without checking the company (no data exposure).

## Migrations waiting to be applied

| Migration | Commit | What it changes | Who it affects | Depends on |
|---|---|---|---|---|
| 5000_module_check_projects.sql | de0e26cb7 | Milestone, time, retention-release and progress-claim invoices get the default VAT rate; retention line uses the claim's rate | Every company invoicing from Projects (project pages, /dashboard/projects/contracts) with a shop default or single active tax rate | 4903 (now live) |
| 5020_module_check_learning.sql | 861f93ad9 | School timetable "rebuild with clear" no longer fails; delete scoped to company | Every company using the school timetable (/dashboard/school) | - |
| 5050_module_check_procure.sql | 4afb81795 | POs from approved purchase requests and awarded RFQs (and their bills) get the default VAT rate | Every company raising POs from requests/RFQs with a default or single active tax rate | 4903 (now live) |
| 5051_procure_calloff_default_vat.sql | see git log | Call-off POs from blanket orders (and their bills) get the default VAT rate when the blanket line has none | Every company calling off blanket orders whose lines lack a tax rate (all 6 lines in prod today carry one) | 4903 (live) |

Status 2026-12-12: 5000, 5020 and 5050 were APPLIED LIVE (one batch migration `module_check_5000_5020_5050`); 5051 APPLIED LIVE as `procure_calloff_default_vat_5051`. Nothing is waiting.

5051 rolled-back test (Test Cool Air HVAC): before, call-off PO-0001 = 1,000 with no tax rate; after, PO 1,050, BILL-0001 1,000 + 50 = 1,050, approve posts Dr 6000 1,000 / Dr 2100 50 / Cr 2000 1,050, TB 1,050 = 1,050; applying twice patches once.

| 5160_workforce_bill_vat_registered.sql | see git log | Contractor bills get the default VAT rate when the supplier record has a tax number (TRN); individuals without one stay VAT-free | Companies billing VAT-registered agencies or contractors from External workforce | 4903 (live) |

5160 rolled-back test (Test Cool Air HVAC): agency with TRN, milestone 4,000 -> BILL-0001 4,000 + 200 = 4,200 at 5%; individual without TRN, 2,500 -> BILL-0002 2,500 + 0; approving both posts Dr 6000 6,500 / Dr 2100 200 / Cr 2000 6,700; TB 6,700 = 6,700; applying twice patches once. 5160 APPLIED LIVE 2026-12-12 as `workforce_bill_vat_registered_5160`.

| 5100_spend_card_vat.sql + frontend/pages/dashboard/spend/transactions.tsx, frontend/lib/spend.ts | see git log | Card charges can carry a VAT rate (VAT picker on Spend > Transactions); posting splits gross into net expense + input VAT on 2100; no rate = unchanged | Companies posting card spend in VAT countries; screen change needs a frontend deploy | 4903 not needed |

5100 rolled-back test (Test Cool Air HVAC): 105 at 5% -> 6000 Dr 100 / 2100 Dr 5; 50 no rate -> 6000 Dr 50; refund -21 at 5% -> 6000 Cr 20 / 2100 Cr 1; rule-posted 210 at 5% -> 6000 Dr 200 / 2100 Dr 10; card 2520 Cr 365 / Dr 21; TB 386 = 386; unpost reverses cleanly; VAT change on a posted charge refused; overview returns tax_rate_id; applying twice patches once. 5100 APPLIED LIVE 2026-12-12 as `spend_card_vat_5100`; the VAT picker screen still needs a frontend deploy.
