-- 466: QA + search fixes before the ad launch (applied live 2026-11-19).
-- 1) core.qa_industry_e2e(offset, limit): runs every industry through the customer API path
--    (classify, install template, Today checklist and practices, every work screen saved with all
--    fields, signed and listed). Service role only. ALWAYS call inside BEGIN ... ROLLBACK:
--    BEGIN; CREATE TEMP TABLE r AS SELECT core.qa_industry_e2e(0, 150) j; SELECT j - 'all_fails', j->'all_fails' FROM r; ROLLBACK;
--    Result 2026-11-19: 1,486 industries, ~9,400 records saved, 0 failures.
-- 2) Templates for 11 sub-industries added after 458 (scripts/industry-templates/out/27-additions.json).
-- 3) Search synonyms so ad-style queries land on the right business:
UPDATE core.industry_taxonomy x SET words = coalesce(x.words,'') || ' ' || v.w FROM (VALUES
 ('wholesale_7.retail_trade.pharmacies','pharmacy chemist drugstore drug store medical store'),
 ('education_14.primary_secondary_education.private_schools','school schools academy k-12'),
 ('professional_15.accounting_tax.accounting_firms','accountant accountants cpa chartered accountant accounting practice'),
 ('information_9.software_services.custom_software_development','software agency software house software company app development developers dev shop'),
 ('wholesale_7.retail_trade.grocery_stores','kiryana kirana kiryana store general store grocery shop mini mart'),
 ('hospitality_18.food_beverage_services.bakeries','bakery bake shop cake shop patisserie'),
 ('hospitality_18.food_beverage_services.coffee_shops','coffee shop cafe espresso bar')
) v(code, w) WHERE x.code = v.code AND position(v.w in coalesce(x.words,'')) = 0;
