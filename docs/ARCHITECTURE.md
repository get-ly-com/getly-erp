# Get-ly ERP architecture

Snapshot taken 2026-11-11 from commit 8e58c54 and the live Supabase project `tgnlwebvbuppafytztym`.
"Confirmed" means I read it in code or queried it live. "Not confirmed" means it is inferred and worth checking.

## 1. Big picture

```
Browser (Next.js, Vercel project multi-saas-frontend)
  |-- rpc(schema, fn) ---------> Supabase PostgREST --> SECURITY DEFINER functions (most newer modules)
  |-- api.get/post('/api/..') -> api-gateway (Railway, api.get-ly.com) --> internal Railway services --> Supabase
Supabase pg_cron (33 jobs) + pg_net --> email, webhooks, AI calls; worker service for jobs that need the internet
```

Two data paths run side by side. Older modules (invoices, bills, quotes, payroll, leave, expenses, banking) go through the gateway to a Node service. Newer modules (field, docs, mfg, iot, workforce, month-end close, AP approvals, receiving with lots) call database functions directly with `rpc`. Many pages use both.

## 2. Frontend (`frontend/`)

- Next.js **pages router**, 332 `.tsx` page files. Product pages are in `frontend/pages/saas/<module>/...`.
- Every product page is wrapped in `AppShell` (`frontend/components/AppShell.tsx`). On load it calls `GET /api/me` and, when needed, `GET /api/accounting/currencies`.
- `frontend/lib/db.ts`:
  - `rpc(schema, fn, params)` adds `p_tenant` (the open company, from the saved company id or `/api/me`), calls `supabase.schema(schema).rpc(fn)`, turns Postgres error codes into friendly messages (42501 access, P0001 business rule, 23505 duplicate, 23503 in use, PGRST202 not switched on), then runs `applyFieldRules`.
  - Access refusals ("does not include crm.delete") are reported fire-and-forget to `public.access_log_denied`.
  - `rows(schema, table)` reads tables directly under RLS, filtered by `tenant_id`.
- `frontend/lib/api.ts`: fetch wrapper for the gateway. I found no request cache or de-duplication (no SWR or react-query). Each page fetches on mount and fetches again after every action.
- Navigation: `frontend/lib/nav.ts` builds the sidebar, breadcrumb, command palette (`CommandPalette.tsx`) and the "g x" shortcuts from each module's own `*Nav.tsx` (26 of them, e.g. `AccountingNav`, `CrmNav`, `HrNav`, `InventoryNav`, `FinanceNav`, `GovernanceNav`).
- Shared UI: `Modal`, `Drawer`, `EmptyState`, `Skeleton`, `toast`, `useSubmit`, `BulkBar`, CSS modules in `frontend/styles/*.module.css`, and the global classes `card stack page-head stats badge form-grid table-wrap`.
- Module folders under `pages/saas/`: accounting (56 pages), analytics, api, brain, chat, compensation, crm, discovery, discuss, docs, field, finance (treasury and markets), governance, hr, integrations, inventory, iot, manufacturing, marketing, partners, projects, revenue, scheduler, setup, shop, social, spend, subscriptions, travel, video, workforce. Top-level pages: today, assistant, access, security, team, import, countries, mobile.

## 3. Backend services (`backend/services/`, deployed on Railway)

The gateway routing table below is confirmed in `api-gateway/server.js`. In production each service is reached at `http://<service>.railway.internal:<port>` over a keep-alive agent (50 sockets). `requireUser` and `requireTenant` run first, and the gateway sets `x-tenant-id`. The body limit is 2 MB.

| Service | Gateway path | Port | What it serves |
|---|---|---|---|
| api-gateway | `/api/*` | public | Auth check, tenant lookup, `/api/me`, tenants, invites, team, public forms, public booking, public chat widget, WhatsApp/Stripe/e-invoice webhooks, pay links, public REST API `/api/v1/:resource` with API keys and spend limits, inbound hooks |
| accounting-service | `/api/accounting` | 3001 | Invoices, bills, payments, credit notes, banking and reconciliation, bank feeds, bill capture (OCR), migration import, Stripe, e-invoice sending |
| crm-service | `/api/crm` | 3002 | Contacts, companies, deals, quotes (accepting a quote creates a draft invoice) |
| inventory-service | `/api/inventory` | 3003 | Items, locations, receiving against POs |
| chatbot-service | `/api/chatbot` | 3004 | Website chat bot |
| video-service | `/api/video` | 3005 | Video calls |
| scheduler-service | `/api/scheduler` | 3006 | Booking, calendars, ICS, busy sync |
| hr-service | `/api/hr`, and `/api/projects` (mapped to its `/projects` routes) | 3007 | Employees, leave, payroll, expenses, holidays, projects |
| social-media-service | `/api/social-media` | 3008 | Social posts |
| analytics-service | `/api/analytics` | 3010 | Reports, assistant, business metrics |
| integration-service | `/api/integration` | 3011 | Integrations, API billing |
| brain-service | `/api/brain` | 3013 (or `BRAIN_SERVICE_URL`) | Business Brain |
| discovery-service | not in the gateway table | ? | Discovery research. Not confirmed how it is reached (probably via pg_net from `discovery.research_kick`) |
| websocket-service | not in the gateway table | ? | Realtime. Not confirmed whether it is deployed |
| worker | none | - | Every 15 minutes asks the scheduler to sync busy times; starts the daily Brain run |

Not confirmed: which of these are deployed as Railway services today and how big they are. I did not query Railway in this mission.

## 4. Supabase

### Schemas and table counts (live; "RLS" = tables with row level security on)

| Schema | Tables | RLS on | Functions (SECURITY DEFINER) |
|---|---|---|---|
| accounting | 149 | 149 | 459 (413) |
| grc | 55 | **36** | 82 (76) |
| hr | 38 | 38 | 182 (165) |
| marketing | 37 | 37 | 159 (136) |
| revenue | 30 | 30 | 103 (94) |
| crm | 25 | 25 | 87 (66) |
| procure | 23 | 23 | 71 (67) |
| commerce | 21 | 21 | 81 (73) |
| chat | 20 | 20 | 105 (86) |
| comp | 19 | 19 | 40 (36) |
| mfg | 19 | 19 | 45 (39) |
| access | 17 | 17 | 24 (17) |
| market | 17 | 17 | 58 (55) |
| spend | 17 | 17 | 39 (37) |
| docs | 16 | 16 | 67 (63) |
| billing | 14 | 14 | 66 (63) |
| scheduler | 14 | 14 | 77 (65) |
| planning | 13 | 13 | 72 (69) |
| treasury | 13 | 13 | 33 (32) |
| einvoice | 12 | 12 | 47 (45) |
| learning | 12 | 12 | 36 (35) |
| workforce | 12 | 12 | 49 (46) |
| discovery | 11 | 11 | 49 (45) |
| integrations | 11 | 11 | 69 (61) |
| inventory | 11 | 11 | 33 (30) |
| social | 11 | 11 | 64 (59) |
| field | 10 | 10 | 68 (61) |
| projects | 10 | 10 | 70 (66) |
| iot | 9 | 9 | 49 (41) |
| analytics | 7 | 7 | 46 (35) |
| brain | 7 | 7 | 29 (29) |
| discuss | 6 | 6 | 60 (47) |
| core | 6 | 6 | 16 (16) |
| pos | 5 | **1** | 1 (1) |
| public | 4 | 4 | 81 (81) |
| demo | 2 | **0** | 11 (8) |
| finance, platform, talent, wms, shop_test | 0 | - | talent 5, platform 3 |

That is about 840 application tables and about 2,900 application functions. Every SECURITY DEFINER function outside the system schemas sets a `search_path` (0 found without one).

To review: 19 `grc` tables and 4 `pos` tables have RLS off, and `demo` has none (demo data only). Some may be reference tables, but each should be checked.

### Key tables by module
- **public**: `tenants`, `tenant_members` (tenant, user, role), `tenant_invites`, `getly_waitlist`.
- **accounting**: accounts, journal entries and lines, invoices, bills, payments, credit notes, bank lines, rules and feeds, tax rates, cost centers, close periods and tasks, AP approval rules, consolidation, IFRS modules (leases, provisions, hedges and others).
- **crm**: contacts, companies, deals, quotes, leads, sequences, automations.
- **inventory**: items, locations, stock levels, receipts, lots, bins.
- **hr**: employees, leave, pay runs and pay lines, expenses, attendance.
- The other schemas are named after their module (procure, mfg, field, docs and so on).

### Security pattern (confirmed)
- RLS is on for every tenant table, scoped by `tenant_id` and membership in `public.tenant_members`.
- Writes go through SECURITY DEFINER functions with `SET search_path = ''`. They check membership or role (`accounting.require_member(p_tenant)`, `hr.is_manager(p_tenant)`), then `REVOKE ALL ... FROM PUBLIC, anon; GRANT EXECUTE ... TO authenticated`. Migrations end with `NOTIFY pgrst, 'reload schema'`.
- **Vault**: secrets (8 live) are stored in `vault.secrets`. Tables keep only a `secret_id`, and functions read `vault.decrypted_secrets` when they need the value (for example webhook signing in migration 033 and calendar feeds in 051).
- **Server-key pattern**: `einvoice.require_server` (and `require_viewer`) guard functions that only the backend service may call with the service key, so a signed-in browser user cannot call them directly.

## 5. Auth and roles
- Users sign in with Supabase Auth. Company membership is in `public.tenant_members` with the roles `owner`, `admin`, `member`, `viewer`. Live there are 4 members, all owners (test and demo companies).
- `access.*` is the fine-grained permission layer on top of roles: `gate`, `check`, `decide`, `effective`, `grants`, `base_grants`, `policy_block`, `readable_tenants`, `visible_owners`, `log`, `deny_message` and more. Module functions call the gate with keys like `crm.delete`. A refusal raises 42501 "Your access does not include ...", which the frontend logs. Another session is extending this layer; it was not changed here.
- Segregation of duties (`accounting/sod.tsx`, migration 113) and AP approval rules sit on top.

## 6. Scheduled jobs (`cron.job`, 33 live, all active)
- Every minute: `integrations.process_queue`, `iot.run_jobs`, `marketing.queue_due_campaigns`, `marketing.push_dispatch`, `marketing.wa_kick`, `marketing.growth_cron`, `marketing.sms_kick`.
- Every 2 to 15 minutes: `marketing.send_queue` (2), `chat.helpdesk_tick`, `demo.iot_tick`, `accounting.send_reminders`, `einvoice.kick_queue`, `analytics.schedules_kick`, `social.publish_kick` (all 5), `crm.run_sequence_steps`, `market.expire_lead_offers`, `social.sync_kick` (all 15), `discovery.research_kick` (every 15 minutes from 01:00 to 04:59).
- Hourly: `crm.run_scheduled`, `social.send_due_alerts`, `demo.reset`, `accounting.queue_reminders`.
- Daily: `integrations.cleanup`, `hr.send_date_reminders`, `analytics.take_snapshots`, `chat.cleanup`, `comp.apply_due_job`, `marketing.engagement_cleanup`, `planning.run_agents_scheduled`, `learning.daily`, `revenue.daily_contracts`, `grc.send_alerts`, `hr.offboarding_daily`.
- Measured: `accounting.send_reminders` has run 1,169 times, mean 58 ms, max 2.3 s (pg_stat_statements).

## 7. Integrations
Stripe (payments, API billing, card issuing), bank feeds, OCR bill capture, the e-invoicing gateway (ZATCA and others, with provider webhooks), WhatsApp, SMS, email, social networks, calendars (ICS and busy sync), Zapier (`integrations/zapier`), outbound webhooks through `integrations.process_queue` and pg_net, and the public REST API with keys. Provider credentials live in Vault.

## 8. Deployment
- Frontend: Vercel project `multi-saas-frontend`, deployed directly with `vercel deploy --prod` (no Git integration).
- Backend: Railway, `railway up` from the repo root. `railway.json` only sets the restart policy (ON_FAILURE, 5 retries). The gateway is at `api.get-ly.com`.
- Database: `supabase-migration-NNN-*.sql` files at the repo root, applied with Supabase `apply_migration`. Numbers collide (three files numbered 116; two each for 115, 127, 130 to 136).
- **No CI**: there is no `.github` folder, and nothing runs tests or type checks before a deploy.

## 9. Not confirmed in this mission
- Which Railway services are live, their sizes, and how discovery and websocket are reached.
- Real p50/p95 latency. pg_stat_statements shows almost no real user traffic (only test companies), so there is no meaningful baseline yet.
