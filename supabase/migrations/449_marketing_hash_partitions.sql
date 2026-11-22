-- marketing.email_templates and marketing.profile_scores are PARTITION BY HASH (tenant) but had no
-- partitions, so every insert failed with "no partition of relation found for row" (Email builder
-- could never save). Both were empty. Four hash partitions each. Applied to production 2026-11-17.
DO $$
DECLARE t text; i int;
BEGIN
  FOREACH t IN ARRAY ARRAY['email_templates', 'profile_scores'] LOOP
    FOR i IN 0..3 LOOP
      EXECUTE format('CREATE TABLE IF NOT EXISTS marketing.%I PARTITION OF marketing.%I FOR VALUES WITH (MODULUS 4, REMAINDER %s)',
                     t || '_p' || i, t, i);
      EXECUTE format('ALTER TABLE marketing.%I ENABLE ROW LEVEL SECURITY', t || '_p' || i);
      EXECUTE format('REVOKE ALL ON marketing.%I FROM anon, authenticated', t || '_p' || i);
    END LOOP;
  END LOOP;
END $$;
