-- 1673: allow tax rates above 100%.
-- Found by the country x trade flow test (2026-11-28): the Iraq pack has a 300% sales tax on alcohol/tobacco, the
-- 0-100 check on tax_jurisdiction_rates made install_country_pack fail for every new Iraqi company (left on USD/UTC,
-- no tax rates). Excise-style rates over 100% are real, so the cap moves to 1000%.
-- Additive (only widens two checks). Undo: supabase/rollback/1673_tax_rates_over_100_down.sql

ALTER TABLE accounting.tax_jurisdiction_rates DROP CONSTRAINT IF EXISTS tax_jurisdiction_rates_rate_check;
ALTER TABLE accounting.tax_jurisdiction_rates ADD CONSTRAINT tax_jurisdiction_rates_rate_check CHECK (rate >= 0 AND rate <= 1000);

ALTER TABLE accounting.tax_rates DROP CONSTRAINT IF EXISTS tax_rates_rate_check;
ALTER TABLE accounting.tax_rates ADD CONSTRAINT tax_rates_rate_check CHECK (rate >= 0 AND rate <= 1000);
