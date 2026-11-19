-- Run after supabase-migration-114.
-- Covering indexes for foreign keys in accounting / inventory / treasury.
-- At authoring time (after 106-114) a catalog scan found every one of the 395 foreign keys in these
-- schemas already has an index whose leading column is the FK's first column, so this is a guard:
-- it creates CREATE INDEX IF NOT EXISTS for any FK that lacks one (none today), keeping the rule enforced
-- if this file is replayed on an environment that drifted.

DO $do$
DECLARE r RECORD;
BEGIN
  FOR r IN
    SELECT n.nspname AS sch, c.relname AS tbl,
      left('idx_' || c.relname || '_' || string_agg(a.attname, '_' ORDER BY k.ord), 63) AS idx,
      string_agg(quote_ident(a.attname), ', ' ORDER BY k.ord) AS cols
    FROM pg_constraint co
    JOIN pg_class c ON c.oid = co.conrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    CROSS JOIN LATERAL unnest(co.conkey) WITH ORDINALITY k(attnum, ord)
    JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = k.attnum
    WHERE co.contype = 'f' AND n.nspname IN ('accounting', 'inventory', 'treasury')
      AND NOT EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = co.conrelid AND i.indkey[0] = co.conkey[1])
    GROUP BY co.oid, n.nspname, c.relname
  LOOP
    EXECUTE format('CREATE INDEX IF NOT EXISTS %I ON %I.%I (%s)', r.idx, r.sch, r.tbl, r.cols);
  END LOOP;
END $do$;
