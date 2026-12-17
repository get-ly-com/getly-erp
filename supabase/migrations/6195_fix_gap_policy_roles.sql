-- Migration 6195: fix role names in gap-module RLS policies (6100-6190).
-- Live public.tenant_members roles are owner, admin, accountant, viewer.
-- The gap migrations granted 'manager' and 'auditor', which no member has,
-- so admins and viewers were locked out. Map manager -> admin, auditor -> viewer.
-- Only policies in the gap schemas that reference public.tenant_members are touched.

DO $$
DECLARE
  p record;
  new_qual text;
  new_check text;
  stmt text;
BEGIN
  FOR p IN
    SELECT schemaname, tablename, policyname, qual, with_check
    FROM pg_policies
    WHERE schemaname IN ('billing','compliance','costing','crm','hr','inventory','quality','revenue','warehouse')
      AND (coalesce(qual,'') || coalesce(with_check,'')) LIKE '%tenant_members%'
      AND (coalesce(qual,'') || coalesce(with_check,'')) ~ '''(manager|auditor)''::text'
  LOOP
    new_qual  := replace(replace(p.qual,       '''manager''::text', '''admin''::text'), '''auditor''::text', '''viewer''::text');
    new_check := replace(replace(p.with_check, '''manager''::text', '''admin''::text'), '''auditor''::text', '''viewer''::text');
    stmt := format('ALTER POLICY %I ON %I.%I', p.policyname, p.schemaname, p.tablename);
    IF new_qual IS NOT NULL THEN
      stmt := stmt || format(' USING (%s)', new_qual);
    END IF;
    IF new_check IS NOT NULL THEN
      stmt := stmt || format(' WITH CHECK (%s)', new_check);
    END IF;
    EXECUTE stmt;
  END LOOP;
END $$;
