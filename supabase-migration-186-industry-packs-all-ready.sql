-- After the round-2 industry builders (180-185) every pack is fully ready. Applied as 186_industry_packs_all_ready.
UPDATE accounting.industry_packs SET pack = pack || '{"coming":[],"readiness":"ready"}'::jsonb WHERE jsonb_array_length(coalesce(pack->'coming','[]'))>0;
