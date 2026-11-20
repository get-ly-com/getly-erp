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
