# Five company-wide registers (2026-11-20)

Build inside the one ERP (multi-saas-production, Next.js pages router + Supabase project tgnlwebvbuppafytztym).
Never a separate app. Copy the patterns of the closest existing page exactly:

- Governance pages: frontend/pages/saas/governance/policies.tsx and privacy.tsx (GovKit: GovPage, Stat, Pill,
  ListFilter, useRpc -> rpc('grc', name, params), Drawer, Modal, EmptyState, toast, useSubmit, governance.module.css).
  DB side: grc schema, see supabase-migration-068-grc.sql (grc.policies, grc.save_policy, grc.delete_record, the tenant
  and member/manager gates used there). Follow the same SECURITY DEFINER + SET search_path = '' + gate style.
- HR pages: frontend/pages/saas/hr/attendance.tsx, leave.tsx, components/HrNav.tsx and the hr schema migrations.
- Permissions (Access Brain): write gates call access.check/access.gate via the module gate functions. After adding
  tables run `SELECT access.apply_view_policies(); SELECT access.apply_own_policies();`. Keep RLS on every new table.
- Plain sentence-case copy, no em dashes, the same tone as policies.tsx. Mobile friendly like other pages.

Each builder:
1. Writes ONE migration file supabase-migration-<its number>-<slug>.sql at the repo root (tables, RLS, RPCs, a
   delete path, and for the list RPC a people list like grc.policies returns).
2. Applies it to production with the Supabase apply_migration tool (project tgnlwebvbuppafytztym), then runs the
   access policy refresh above.
3. Tests every RPC as the QA tenant admin inside a DO block that ends with RAISE EXCEPTION 'RESULT ...' so it rolls back:
   tenant 36690c5e-9297-452e-af53-3d8031901a92, user c2d785cc-b4aa-4804-ad75-ee14432bd73b (set request.jwt.claims and
   request.jwt.claim.sub with set_config(..., true)). Never touch demo@get-ly.com or real tenants. Leave no rows behind.
4. Writes its page(s) under frontend/pages/saas/... Do NOT edit any *Nav.tsx file, lib/nav.ts or other builders' files;
   report the nav entry (group, name, path) to add instead.
5. Type-checks only its own files: `cd frontend && npx tsc --noEmit -p . 2>&1 | grep -E "<your file names>"` and fixes
   every error in them. Do not run next build, do not commit, do not deploy.
Report: migration file, tables, RPCs, test results, page paths, nav entries.

## Round 2 (2026-11-20): four more screens
Migration numbers: other sessions also use the 80x range, so use ONLY your assigned number (811-814). Before writing,
run `ls supabase-migration-<n>-*` to make sure it is still free; if it is taken, use the next free number above 814 and say so.
- 811 risk register: grc.risks, grc.risk_controls and grc.risk_actions ALREADY EXIST (no RPCs, no page). Inspect them
  (columns, constraints, existing rows) and extend them with ALTER TABLE only; keep every existing column, because
  migration 203 (agents) reads grc.risks (status, owner_id, next_review_on). Page: /saas/governance/risks.
- 812 incident log: grc.incidents and grc.incident_events ALREADY EXIST (incidents.risk_id links to grc.risks). Same rule.
  Page: /saas/governance/incidents. Do not touch hr.sg_incidents (guarding).
- 813 grievance and disciplinary cases: new hr tables. Private: only HR managers/admins and the case's investigator see a
  case; the employee sees only their own grievances. Page: /saas/hr/cases.
- 814 room and desk booking: new tables (rooms/desks, bookings with no double booking via an exclusion constraint or a
  check in the save RPC). Every member can book; managers set up spaces. Page: /saas/hr/spaces (HR nav, "Rooms and desks").

## Round 3 (2026-11-20): five workplace screens
Same rules as above. Assigned numbers 815-819; check `ls supabase-migration-<n>-*` first; if taken use the next free number
above 829 and say so. Each builder creates only its own files (its own CSS module if it needs one). Clean up every test row.
- 815 visitor sign-in: /saas/hr/visitors (HR nav "Visitors").
- 816 equipment issued to staff: /saas/hr/equipment (HR nav "Equipment").
- 817 internal IT and facilities requests: /saas/hr/requests (HR nav "Staff requests").
- 818 training matrix: /saas/hr/learning/matrix (HR nav "Training matrix"); reuse the existing learning tables.
- 819 records retention schedule: /saas/governance/retention (Governance nav, group with Privacy requests).

## Round 4 (2026-11-20): five more
Same rules. Assigned numbers 820-824 (check free first; else use the next free number above 834 and say so).
- 820 processing register + DPIAs: /saas/governance/processing (Governance nav, next to Privacy requests).
- 821 staff documents + right to work: /saas/hr/documents (HR nav "Staff documents").
- 822 staff surveys: /saas/hr/surveys (HR nav "Staff surveys"); look at marketing.surveys first and reuse if it fits.
- 823 overtime requests: /saas/hr/overtime (HR nav "Overtime"); do NOT edit attendance.tsx or payroll pages, report how
  approved hours should reach payroll and expose an RPC payroll can call.
- 824 safety risk assessments: /saas/governance/safety (Governance nav, group Risk and ethics).

## Round 5 (2026-11-20): ten more (queued after round 4)
Same rules. Assigned numbers 840-849 in the order below (check free first; else the next free above 860 and say so). Before building,
confirm the feature is not already partly built somewhere (search pages, components and DB); if it is, extend that
instead and report it.
- 825 proforma invoices (convert to invoice): accounting, page /saas/accounting/proforma.
- 826 customer invoice disputes (pause reminders, reason, resolution): /saas/accounting/disputes.
- 827 team calendar (leave, public holidays, birthdays, company events): /saas/hr/calendar.
- 828 staff loans register (instalments via payroll, balance): /saas/hr/loans; expose an RPC payroll can call, do not
  edit payroll pages.
- 829 job descriptions and role profiles: /saas/hr/roles.
- 830 1:1 check-ins: /saas/hr/one-to-ones.
- 831 exit interviews: /saas/hr/exit-interviews.
- 832 blanket purchase orders and call-offs: /saas/inventory/blanket-orders.
- 833 drop shipping (sale order -> supplier PO, ship direct, no stock movement): /saas/inventory/drop-ship.
- 834 zakat calculation (Saudi ZATCA / Pakistan): /saas/accounting/zakat; conservative, "check with your adviser" note.

## Round 6 (2026-11-20): ten more (queued after round 5)
Same rules. Assigned numbers 850-859 in the order below (check free first; else the next free above 870 and say so).
Before building, confirm the feature is not already partly built (search pages, components and DB); extend instead.
- 850 customer health score + NPS (usage, tickets, late payments, NPS survey): /saas/crm/health.
- 851 events and webinars (pages, registrations, tickets, reminders, check-in, follow-up): /saas/marketing/events.
- 852 route planning for field jobs and deliveries (order by area and time window per driver/tech): /saas/field/routes.
- 853 customer onboarding plans (post-sale handover checklist, owners, go-live, customer-visible progress): /saas/crm/onboarding.
- 854 rebates (supplier volume rebates + customer rebate deals, tiers, monthly accrual, claims): /saas/accounting/rebates.
- 855 click and collect (order online, pick up in store, ready message, pickup code, uncollected alerts): /saas/shop/click-collect.
- 856 sales territories (areas/account lists per rep, lead routing, targets by territory): /saas/crm/territories.
- 857 key account plans (goals, decision makers, opportunities, quarterly review): /saas/crm/account-plans.
- 858 warehouse put-away suggestions (bin by product, size, velocity): /saas/inventory/putaway.
- 859 ABC stock classification (by value/velocity, drives count frequency and reorder): /saas/inventory/abc.

## Gotcha (2026-11-20)
The live API runs with pg_safeupdate: any DELETE (even on a temp table) or UPDATE without a WHERE clause fails with
"DELETE requires a WHERE clause" when called from the app, but passes in execute_sql tests. Always write WHERE (use
WHERE true for temp tables). Zakat hit this (fixed in 849d).
