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
