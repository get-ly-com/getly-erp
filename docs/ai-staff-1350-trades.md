# AI staff x 1,350 trades (2026-12-12)

Run: local getly-flowtest DB (1,350 seeded test companies, one per trade, 214 countries),
loaded with live's planning + brain code (supabase db dump, schema only) and 4905-4910 data rows.
Every company: all 27 AI staff via planning.run_staff, inside BEGIN ... ROLLBACK.
Runner: scratchpad ai1350/runner.sql + run.sh (aitest.run_company).

## Result
- 1,350 of 1,350 companies ran; 145,005 findings; 80-138 per company (avg 107); none empty.
- ~4 s per company for all 27 staff; slowest staff (accounting) 0.8 s.
- Staff with work in every company: accountant, compliance, HR, sales rep, buyer.
- Staff with nothing in any company: partner manager, support, documents, social,
  prospect researcher, device monitor (seed data has no such rows), not a fault.

## Real bug found and fixed (4911, not yet live)
Purchase order / bill line_items stored as a JSON object stopped five checks:
rfq_draft 1,329 companies, chase 872, mfg_material_shortage 801, mfg_reschedule 801, ship 696.
Live has no rule against that shape (all 33 live orders are lists today).
After 4911 the five checks run on every re-tested company.

## Not real (test copy behind live)
payready, payroll, payroll_variance, payment_run_prep (iban_enc column, 3291),
depreciation_run (fa_reval_total, 4000-4002), partner_queue (market.mdf_requests, 4066).

## Follow-up
Ten more agent helpers read line_items without the guard (ask, margin_leaks, slow_stock,
quote_expiry_candidates, scan_tax_loose_ends, einv_diagnose, asset_cap_candidates,
measure_outcomes, autonomy_check, run_agent's bill account lookup). Root fix: CHECK
(jsonb_typeof(line_items) = 'array') NOT VALID on the 9 tables with that column,
after checking every writer sends a list.
