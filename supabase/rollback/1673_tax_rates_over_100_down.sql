-- Undo 1673: back to the 0-100 cap. Fails if any rate above 100 was saved since; deactivate or delete those rows first:
--   SELECT * FROM accounting.tax_jurisdiction_rates WHERE rate > 100;  SELECT * FROM accounting.tax_rates WHERE rate > 100;

ALTER TABLE accounting.tax_jurisdiction_rates DROP CONSTRAINT IF EXISTS tax_jurisdiction_rates_rate_check;
ALTER TABLE accounting.tax_jurisdiction_rates ADD CONSTRAINT tax_jurisdiction_rates_rate_check CHECK (rate >= 0 AND rate <= 100);

ALTER TABLE accounting.tax_rates DROP CONSTRAINT IF EXISTS tax_rates_rate_check;
ALTER TABLE accounting.tax_rates ADD CONSTRAINT tax_rates_rate_check CHECK (rate >= 0 AND rate <= 100);
