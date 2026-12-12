# Module audit brief (ErpJoy, modules 9-27)

You audit ONE module of the ErpJoy ERP against PRODUCTION Supabase project `tgnlwebvbuppafytztym`
using the Supabase connector's `execute_sql` (load it via ToolSearch "select:mcp__82858458-433d-4639-a3d5-4248a06c5746__execute_sql").

## HARD RULES
- NEVER apply a migration, never commit, never push, never deploy, never change data. Every SQL that writes
  MUST be inside a `DO $$ ... $$` block that ends with `RAISE EXCEPTION 'TEST ...'` so it rolls back.
  Report results via the exception message (build a text/jsonb log and raise it at the end).
  Read-only SELECTs on catalogs/data are fine.
- Do not touch migrations numbered outside your block. Write at most ONE migration file:
  `D:\erp-module-check-9-27\supabase\migrations\<NNNN>_module_check_<schema>.sql` in your number block.
- No secrets. English only. Skip anything involving sending email (known outage).

## Context
- Test company: Test Cool Air HVAC, tenant `1d0d70fc-9226-43a3-829f-09c71c925b1a`, country AE, UAE 5% VAT rate id
  `382553d8-ba34-4267-ad6b-35cfd54cda61`. Northwind demo tenant `57ac5e69-0b2e-45da-98b1-fb99e77f1d74`.
- Act as a user: `PERFORM set_config('request.jwt.claims', json_build_object('sub', <owner user_id from public.tenant_members for the tenant>, 'role','authenticated','aal','aal2')::text, true);`
- Frontend source: `D:\erp-module-check-9-27\frontend` (look in frontend/pages/dashboard/<module> and grep `rpc(` / `'<schema>'`).
- Known, do NOT re-report: first stock movement "Location not found" without warehouse (run `PERFORM inventory.main_location(t);` first);
  invoices from service work carry no VAT (4903 — now LIVE in prod, `accounting.with_default_tax(tenant, lines)` exists — file
  `D:\erp-approval-engine\supabase\migrations\4903_service_invoices_default_vat.sql`, NOT live — if you need it, EXECUTE its contents at the start of your rolled-back DO block).

## Method
1. Function check: in a rolled-back DO block, `CREATE EXTENSION IF NOT EXISTS plpgsql_check;` then run
   `plpgsql_check_function_tb(oid[, relid])` over every plpgsql function in the schema (trigger fns: pass relid of the
   first trigger using them). Collect errors (level error). Ignore known false positives: pg_temp / runtime-created tables
   (incl. "record X is not assigned yet" on loops over temp tables), unqualified temp tables, one trigger fn shared by
   several tables (field errors). Confirm each remaining error by actually running the function (rolled back) before calling it a bug.
2. Cross-company check: for every single-column FK touching the schema where both tables have tenant_id, count rows where
   parent.tenant_id <> child.tenant_id. Must be 0. (Read-only SELECT.)
3. Main flow: find RPCs the frontend calls for this module and run the core happy path end to end in Test Cool Air HVAC
   (rolled back). Where money moves, check the journal posts to the right accounts, VAT at 5%, and
   `accounting.trial_balance` still balances. Watch for: a function that INSERTs a row being called inside the same SELECT
   that looks that row up (the SELECT can't see it) — fix by calling it in its own statement first.
4. Fix real bugs only, one migration file. Patch live functions with exact-anchor replace:
   `DO $m$ DECLARE d text := pg_get_functiondef('schema.fn(argtypes)'::regprocedure); BEGIN
     IF position('<new text>' in d) > 0 THEN RETURN; END IF;  -- already patched
     IF (length(d) - length(replace(d,'<anchor>','')))/length('<anchor>') <> 1 THEN RAISE EXCEPTION 'anchor count'; END IF;
     EXECUTE replace(d,'<anchor>','<new>'); END $m$;`
   Never hand-copy whole function bodies. Keep `SET search_path TO ''`, schema-qualify everything (pgcrypto = `extensions.`),
   REVOKE new helpers FROM PUBLIC, anon, authenticated. Test each fix rolled back together with the flow that exposed it
   (EXECUTE the file's contents inside the DO block, then rerun the flow). Functions nothing in the frontend calls are low
   priority: fix only if cheap.

## Return (final message, concise)
- schema name (actual), functions checked count, plpgsql_check raw error count, real errors (each confirmed by running)
- FK links checked count and mismatches
- flow tested: steps, key numbers (amounts, VAT, journal accounts, TB debit=credit)
- bugs found; migration file path written (or none); rolled-back test output proving the fix
- who the fix affects (which screens/tenants)
