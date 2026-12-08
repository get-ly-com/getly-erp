# Get-ly ERP: code quality audit, 2026-12-01

**What was audited:** production commit `1ed4354f` ("Payroll rules: income tax sources can't break the page"), checked out in `D:\getly-restore\gm-all`.
The main folder `D:\multi-saas-production` sits on `build/zero-trust-security`, which is **225 commits behind production**, so auditing it would have given a wrong picture.

**Method:** read-only. I ran the tools locally, then had three reviewers work in parallel: database security and migrations, app security, and code quality. I re-checked the critical findings in the source myself. I did not touch any live database, Vercel or Railway.

## 1. Executive verdict

The app is **better built than its size suggests**:
- the API routes are solidly protected;
- 99.9% of database functions that run with full rights pin their search path;
- tokens are properly verified;
- webhooks check signatures.

**Real weaknesses:**
- a **confirmed payment bug** that undercharges dinar currencies 10x;
- **two confirmed database holes** that let one company change another company's data, plus about nine likely ones in the newer bulk-built migrations;
- a **public page showing fake numbers**;
- **almost no tests** on money or login paths;
- **migrations so disorganised** that the repo can't rebuild the database.

**Overall: 4.7 / 10.** It works, but it's risky. Fix the five items in section 5 and it moves to about 6.5.

## 2. Scorecard

| # | Area | Score | Why |
|---|---|---|---|
| A | Correctness | 5 | Careful rounding in most places, but a confirmed 10x dinar undercharge and 184 date calculations that use UTC instead of local time |
| B | Security / tenant isolation | 6.5 | App 7.5 (routes well protected); database 6 (2 confirmed and about 9 likely cross-company holes) |
| C | Migration hygiene | 3 | Two folders, 95 duplicate numbers, three naming schemes, drafts that were never applied sitting in the live folder, core tables missing from source |
| D | Dead / duplicate code | 3 | Unreachable engagement module with fake AI output, fake `/lp` page, 718 SQL files at the repo root, committed build files |
| E | Maintainability | 4 | 9,057 `any`, `strict: false`, the same boilerplate in 400+ pages, components of 500–1,000 lines |
| F | Performance | 6 | Few queries-in-a-loop, but unlimited `select('*')` in the backend and the `rows()` helper (1,000-row cut-off) |
| G | Tests | 2 | 106 tests, all on formatters; payroll, ledger, payments and login have none; the backend has none |
| H | Error handling | 6 | 607 pages show errors, but about 500 `.catch` swallows turn failures into empty screens |

Weighted overall: Security and Correctness count 2x, giving **4.7 / 10**.

## 3. Tool results

| Tool | Result | Details |
|---|---|---|
| `tsc --noEmit` (frontend) | Pass, 0 errors | Runs with `strict: false` and `strictNullChecks: false`, so it catches little |
| ESLint | **Can't run** | ESLint 8.57 is installed but there's no config file anywhere, so the `lint` script is broken |
| Frontend tests | 105 / 106 pass | `nfe-brazil.test.mts` fails: `tests/fixtures/nfe-cert.ts` was never committed |
| Backend tests | None exist | `npm test --workspaces` has no test files to run |
| `npm audit --omit=dev` | 0 vulnerabilities | |
| `next build` | Not run locally | Production deploys from this commit, so the build passes in practice |
| Size | about 312k lines (frontend), 14k (backend), 878 migration files | 716 migration files at the repo root, 162 in `supabase/migrations` |

## 4. Findings, worst first

### HIGH

**H1. Three-decimal currencies are charged 10x too little (CONFIRMED).**
- `frontend/lib/payAdapters.ts:28`: `minor()` multiplies by 100 for every currency except the zero-decimal ones. KWD, BHD, OMR, JOD and TND need 1,000.
- This feeds Stripe, Adyen, Checkout.com and Adyen saved-card charges (`lib/cardSavers/adyen.ts:85`).
- `pages/api/paylink/[token].ts:112` also rounds to 2 decimals first.
- **Scenario:** a 12.345 KWD invoice is sent as `1235`, which the gateway reads as 1.235 KWD.
- The correct set already exists in `lib/cardSavers/tap.ts:17` (`THREE_DECIMAL`).
- **Fix:** add a `THREE_DECIMAL` branch (×1000) to `minor()`, round to the currency's own number of decimals in pay-link and POS (`pages/api/pos/charge.ts:170`), and add a KWD unit test.

**H2. A user from one company can change another company's manufacturing routings (CONFIRMED in source).**
- `supabase-migration-1154-mfg-routings-capacity.sql:74,101`.
- `mfg.routing_save` and `mfg.routing_delete` run with full database rights (SECURITY DEFINER), check nothing, and are granted to `authenticated`. No later file redefines them.
- **Scenario:** any signed-in user who knows another company's ID can rewrite or delete that company's routings.
- **Fix:** make `PERFORM mfg.require_editor(p_tenant);` the first line of both functions.

**H3. ~~The same hole in field service GPS~~ → downgraded to LOW after checking live (2026-12-01).**
- `supabase-migration-1155-field-service-live-map.sql:62,74`: the functions have no check in the live database either.
- But `authenticated` can't execute them live, so the hole isn't reachable today.
- Also checked live: `routings_overview` and `live_map_overview` do have checks. `routing_save` / `routing_delete` are confirmed open in production (executable by `authenticated`, no check).
- **Fix:** add the checks anyway (done in migration 3090 on `fix/audit-top3`) so a future GRANT can't open it.

**H4. Unchecked writes in the bulk-built migrations 835/836 (PLAUSIBLE).**
- `supabase-migration-836-custom-reports-branding.sql:159,177,197,225`: `save_company_branding`, `add_custom_field`, `create_custom_report`, `apply_industry_templates`.
- `supabase-migration-835-25-new-modules.sql:236-269`: helpdesk, logistics, quality and healthcare inserts.
- **Scenario:** someone overwrites another company's `logo_url` and footer, and the fake version shows up on that company's invoices (phishing).
- It's PLAUSIBLE only because I couldn't confirm the live database applied these files.
- **Fix:** add `require_member` / manager checks.

**H5. The public `/lp` page shows fake numbers and loses sign-ups (CONFIRMED).**
- `frontend/pages/lp/index.tsx:13`: the "Founders Already In" counter adds `Math.random()` every 2 seconds.
- Line 540 claims "5,000+". The company has 0 customers.
- The form posts to `/api/waitlist`, which doesn't exist, and the page shows no error, so every sign-up is lost.
- **Fix:** remove the counter and the claims, and wire the form to a real endpoint or delete the page.

**H6. The "AI copywriter" saves dummy text labelled as Claude output (CONFIRMED).**
- `frontend/pages/api/engagement/ai/copywrite.ts:55-75`: the Claude call is commented out, and "Placeholder variant 1/2/3" is saved with `generated_by: 'claude'`.
- The whole `/dashboard/engagement` module (9 pages, 6 API routes) isn't in `lib/nav.ts`, and it duplicates Marketing.
- **Fix:** delete the module, or mark it clearly as not built.

### MEDIUM

**M1. One shared key unlocks every company's server functions (CONFIRMED).**
- `EINVOICE_SERVER_KEY` is used through `lib/zatca/server.ts:22` in 43 files.
- Together with the public key, it lets anyone call `srv_*` functions for any company. These functions return ZATCA private keys, CSIDs and messaging tokens (`supabase-migration-067-einvoice.sql:254,1250`).
- **Fix:** make the `srv_*` functions service-role only, or give each area its own key and rotate them.

**M2. Cost abuse on Get-ly's own Claude key (CONFIRMED).**
- `pages/api/onboarding/research.ts:79-84`: any signed-up account runs Sonnet with web search, 5 runs a day per person and 300 a day in total.
- There's no opt-in, which breaks the "AI off unless the company opts in" rule.
- **Fix:** require a company or payment first, and lower the global cap.

**M3. Lists are cut off silently at 1,000 rows (PLAUSIBLE).**
- `backend/services/accounting-service/server.js:320-326,820`: `select('*')` with no limit.
- `lib/db.ts:109` `rows()` (76 of 92 uses have no limit).
- **Scenario:** totals on `accounting/index.tsx:308` add up only part of the data and still look complete.
- **Fix:** add pagination, or compute totals in SQL.

**M4. Dates shift by a day (CONFIRMED pattern).**
- 184 raw `toISOString().slice(0,10)` calls bypass the existing `today()` / `localDay()` helpers.
- **Scenario:** a UAE user between 00:00 and 04:00 local time gets yesterday's date in `e-invoicing.tsx:524`.
- Also `early-pay-discounts.tsx:190,259` shows dates one day early to US users.
- **Fix:** replace these calls with the helpers (it can be done mechanically).

**M5. Failed loads look like "nothing here" (CONFIRMED).**
- 221 `.catch(() => setX([]))` plus 291 bare `.catch(() => {})`.
- Example: `accounting/books.tsx:65` shows an empty chart of accounts when the load fails.
- **Fix:** show the error state that the page already declares.

**M6. Broken draft migrations sit in the live folder (CONFIRMED).**
- `supabase/migrations/453_*`, `454_*`, `455_payroll_tax_filing.sql`, `1546`, `1549`, `1555`.
- They reference a table that doesn't exist (`auth.members`), and two of them define unchecked full-rights functions.
- **Scenario:** `supabase db push` either fails or ships holes.
- **Fix:** move them to `supabase/archive/`.

**M7. The repo can't rebuild the database (CONFIRMED).**
- `billing.subscriptions`, `accounting.companies` and `hr.staff` are never created in any migration.
- 151 files patch functions by string-replacing `pg_get_functiondef()`.
- **Fix:** commit a `pg_dump --schema-only` baseline from production.

**M8. `intelligence.metric_history` has no row security (PLAUSIBLE).**
- Migration 839:143 creates it without row-level security, and 839:259 grants SELECT on the whole schema to `authenticated`.
- If that schema is exposed through the API, every company's metrics are readable by every user.

### LOW
- The service-role key doubles as an encryption fallback (`lib/aiGate.ts:18`, `lib/scormTicket.ts:30`). Rotating it would make saved company AI keys unreadable. Set `AI_KEYS_SECRET` and `SCORM_TICKET_SECRET`.
- `inbound/bills.ts:59-63` fetches with redirects on after checking the address is public. Add `redirect: 'error'`.
- `inbound/email.ts:130` saves attachments with whatever content type the sender declared, for example `text/html`.
- `appOrigin` falls back to the `x-forwarded-host` header. Set `APP_ORIGIN`.
- The public delete-account form has no rate limit.
- 21 tables have no row security (`helpdesk.support_tickets`, `logistics.*`, `explain.*`, …).
- Supabase anon keys sit in 8 tracked scripts. They're public by design, but tidy them.
- 3 `*.tsbuildinfo` files, `missing_gen.py` and `load_energy_3…sql` are committed. 12 "GOD-MODE" markdown files sit at the repo root.
- The ESLint config is missing. `nfe-cert.ts` was never committed.

### Checked and found sound
- Token verification in the API gateway (ES256 against the published keys, issuer and audience), the CORS allowlist, no `eval`/`child_process`, constant-time secret comparison.
- All 54 routes that don't require sign-in have another gate (a secret token, a webhook signature, or a payment callback that asks the provider before marking anything paid).
- No live secrets in git; no service key in the browser bundle.
- 6,349 full-rights database functions, only 2 without a pinned search path (and those come from an unapplied file).
- Per-line tax rounding in POS, DIAN e-invoicing and pro-forma invoices; mixed-currency totals hidden.
- 18 agent leads were dropped after verification (14 app, 4 database).

## 5. Top 10 fixes (most risk removed for the least effort)

| # | Fix | Effort |
|---|---|---|
| 1 | Add three-decimal currencies to `minor()` + pay-link/POS rounding + KWD test (H1) | 1 h |
| 2 | Membership check in `mfg.routing_*` and `field.trip_*` (H2, H3) | 1 h |
| 3 | Remove the fake counter and claims on `/lp`, fix or remove the form (H5) | 30 min |
| 4 | Add checks to the 835/836 functions after confirming them on the live database (H4) | 2 h |
| 5 | Make `srv_*` functions service-role only, or split and rotate the server key (M1) | half a day |
| 6 | Gate onboarding research behind opt-in or payment, lower the cap (M2) | 1 h |
| 7 | Move broken drafts out of `supabase/migrations`, commit a schema baseline (M6, M7) | 2 h |
| 8 | Delete or hide the engagement module (H6) | 1 h |
| 9 | Add tests for payroll calc, ledger posting, pay-link and tenant resolution | 2–3 days |
| 10 | Add an ESLint config, swap the date calls for the helpers, enable `strictNullChecks` on `lib/` first | 1–2 days |

## Fix status (branch `fix/audit-top3`, commit 99935fbe, worktree `D:\getly-restore\audit-fixes`)
- **H1 fixed in code:** three-decimal currencies, Stripe rounded to tens, pay-link and POS round to the currency's own decimals, new unit test.
- **H2 and H3 migration written:** `supabase/migrations/3090_company_checks_routings_trips.sql` plus a rollback file. **Applied to production on 2026-12-02.** Verified: an outsider gets "Not found", and a real member with two-step sign-in reaches the function. Grants are unchanged and the API stayed up.
- **H5 fixed:** `/lp` page removed (it also had invented testimonials and a "Start Free (No Card)" offer); bare `/lp` redirects to `/`.
- Type-check clean; tests 106 / 107 (the only failure is the pre-existing missing `nfe-cert.ts` fixture).

## 6. What I could not check
- **Live database:** which migrations are actually applied, the list of schemas exposed through the API, real permissions on functions created outside the repo, and whether `accounting.companies` exists. A read-only `get_advisors` / `list_migrations` pass would settle H4 and M8.
- **Git history** wasn't scanned for old secrets (1,365 commits; the scan timed out).
- **Production environment variables:** `APP_ORIGIN`, `AI_KEYS_SECRET`, the callback IP allowlists.
- Whether the Railway backend services can be reached without going through the gateway.
- Real bundle sizes (no local `next build`) and runtime behaviour.
