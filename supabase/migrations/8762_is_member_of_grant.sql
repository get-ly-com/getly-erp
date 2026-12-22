-- 8762: Let signed-in users run accounting.is_member_of, so the 24 core_automation read rules that call it work.
--
-- Found 2026-12-22: accounting.is_member_of never had EXECUTE for authenticated. Every direct read of the 24
-- core_automation tables (approval_rules, order_decisions, exception_queue, ...) failed for every user with
-- "permission denied for function is_member_of" (4670 already had to work around this for the Agents page).
-- The app's order-checks screen was unaffected only because it reads through definer functions.
--
-- Safe to grant: it answers only "is the person asking a member of this company?" and, since 8760, also applies
-- the company's sign-in rules. Dry run: admin with two-step code sees own company's 3 rules, without code 0,
-- another company's admin 0.

grant execute on function accounting.is_member_of(uuid) to authenticated;
