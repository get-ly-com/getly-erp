-- Getly palette: default email button colour is ink (#16140f), not indigo (#5145e5).
-- Rewrites every marketing function that still hard-codes the old colour. Applied 2026-11-10.
do $$
declare f oid;
begin
  for f in select p.oid from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'marketing' and p.prokind = 'f' and p.prosrc ilike '%#5145e5%'
  loop
    execute replace(pg_get_functiondef(f), '#5145e5', '#16140f');
  end loop;
end $$;
