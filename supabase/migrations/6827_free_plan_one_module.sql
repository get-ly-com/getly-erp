-- 6827: the free plan includes 1 business module (Odoo's "One App Free"); the base modules stay free (6825)
-- and a 15-day trial lifts the cap (6826). Apply together with the screens that pick one module at sign-up.
-- Rollback: supabase/rollback/6827_free_plan_one_module_down.sql
update sysadmin.plan_limits set max_modules = 1 where plan = 'free';
