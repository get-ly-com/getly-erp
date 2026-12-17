-- Gap register: "Carryover automation" (Leave Management, MEDIUM). Migration 6425.
--
-- Findings before writing a single line here (see the build report for the full detail):
--   - hr.leave_accrual_rules and hr.leave_accrual_postings already exist live, both with RLS turned
--     on and zero policies (confirmed via pg_policies: no rows for either table), so every one of the
--     mandatory three parts of this gap is already built:
--       1. Rule CRUD: hr.leave_accrual_rule_save (upsert, validates method/days-per-month/tenure
--          bands/etc, SECURITY DEFINER behind hr.require_leave_admin) and
--          hr.leave_accrual_rule_delete (soft-deactivates a rule that already has postings instead of
--          deleting its history).
--       2. The posting mechanism: hr.leave_accrual_post posts a month's due accruals per rule per
--          employee into hr.leave_accrual_postings and, for any days actually credited, into
--          hr.leave_adjustments (kind = 'adjustment') -- the same table hr.leave_balance_rows already
--          reads to build an employee's real balance, so a posted accrual already moves the real
--          balance, not a parallel invented one. hr.leave_accrual_run wraps it with an advisory lock
--          and a "not in the future" guard for on-demand use; hr.leave_accrual_run_all is already on
--          pg_cron as "leave-accrual-monthly" (15 2 1 * *, active), matching the cron-plus-on-demand-
--          sweep shape asked for here (the same shape as compliance.sox_control_overdue /
--          sox_control_alerts_run, migration 6393) without this migration adding a second cron job.
--       3. Carryover enforcement: hr.leave_balance_rows already caps `carried_over` at
--          `least(t.max_carry_over, ...)` when it builds a balance for a new leave year -- the amount
--          above max_carry_over is excluded from the balance (forfeited), not silently kept, and the
--          same function reports it back as part of the balance breakdown rather than hiding it.
--   - The one real gap, now confirmed by reading pg_policies rather than assumed: the tables have no
--     RLS policies, so a request that reaches them directly (not through a SECURITY DEFINER RPC) sees
--     nothing. The RPCs above don't need a policy to work (SECURITY DEFINER runs as the function
--     owner and checks hr.require_leave_admin itself), but there was no way for an employee, manager,
--     accountant or viewer to read a posting's history as a plain row, and no HTTP route exposed any
--     of this from hr-service (confirmed: no reference to leave_accrual anywhere under
--     backend/services). The route side is wired up in this branch's hr-service/server.js
--     (GET/POST/PUT/DELETE /leave-accrual/*); this migration is only the missing RLS.
--
-- Access, mirroring hr.leave_requests' own split exactly (migration history for that table): owners
-- and admins manage rules (hr.my_manager_tenant_ids, same as leave_types' manager_writes); owners,
-- admins, accountants and viewers get the tenant's normal reporting read (access.readable_tenants
-- ('hr.view'), same as leave_types' access_view and leave_requests' access_view); everyone else sees
-- only postings for employees they can already see through hr.my_visible_employees (themselves, or
-- their direct reports) -- the same condition leave_requests' own tenant_rows policy uses. No INSERT/
-- UPDATE/DELETE policy is added for either table: every write already goes through the SECURITY
-- DEFINER RPCs above, which bypass table RLS by design, and a table-level write policy would only
-- open a second, unvalidated path to the same data. No role outside {owner, admin, accountant,
-- viewer} is referenced anywhere in this migration, and no existing table, function or cron job is
-- touched.

DROP POLICY IF EXISTS access_view ON hr.leave_accrual_rules;
CREATE POLICY access_view ON hr.leave_accrual_rules FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('hr.view')));

DROP POLICY IF EXISTS manager_writes ON hr.leave_accrual_rules;
CREATE POLICY manager_writes ON hr.leave_accrual_rules FOR ALL TO authenticated
  USING (tenant_id IN (SELECT hr.my_manager_tenant_ids()))
  WITH CHECK (tenant_id IN (SELECT hr.my_manager_tenant_ids()));

DROP POLICY IF EXISTS access_view ON hr.leave_accrual_postings;
CREATE POLICY access_view ON hr.leave_accrual_postings FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT access.readable_tenants('hr.view')));

DROP POLICY IF EXISTS tenant_rows ON hr.leave_accrual_postings;
CREATE POLICY tenant_rows ON hr.leave_accrual_postings FOR SELECT TO authenticated
  USING (
    tenant_id IN (SELECT hr.my_manager_tenant_ids())
    OR (tenant_id, employee_id) IN (SELECT v.tenant_id, v.id FROM hr.my_visible_employees() v(tenant_id, id))
  );

-- NOT APPLIED. Live database apply needs the founder's yes.
