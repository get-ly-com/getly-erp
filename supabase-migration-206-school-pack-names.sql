-- 206: Two industry packs were both called "School" in Quick start. Applied live 2026-11-13.
UPDATE accounting.industry_packs SET name = 'School: fees and parents', updated_at = now() WHERE code = 'education';
UPDATE accounting.industry_packs SET name = 'School: classes and exams', updated_at = now() WHERE code = 'school';
