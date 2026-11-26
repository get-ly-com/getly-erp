-- 471: RLS policies evaluated auth.uid()/auth.jwt() once per row (177 policies, Supabase advisor auth_rls_initplan).
-- Wrapping the call as (SELECT auth.uid()) lets Postgres evaluate it once per query. Same rules, faster lists.
DO $$
DECLARE p record; pat text := '(?<!SELECT )auth\.(uid|jwt|role|email)\(\)'; rep text := '( SELECT auth.\1() AS \1)'; s text;
BEGIN
  FOR p IN SELECT schemaname, tablename, policyname, qual, with_check FROM pg_policies
           WHERE coalesce(qual,'') ~ pat OR coalesce(with_check,'') ~ pat LOOP
    s := format('ALTER POLICY %I ON %I.%I', p.policyname, p.schemaname, p.tablename);
    IF p.qual IS NOT NULL THEN s := s || ' USING (' || regexp_replace(p.qual, pat, rep, 'g') || ')'; END IF;
    IF p.with_check IS NOT NULL THEN s := s || ' WITH CHECK (' || regexp_replace(p.with_check, pat, rep, 'g') || ')'; END IF;
    EXECUTE s;
  END LOOP;
END $$;
