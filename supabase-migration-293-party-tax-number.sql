-- Tax registration number (UAE TRN, Saudi VAT number, UK VAT number, GSTIN...) for customers and vendors.
-- UAE tax invoices to a VAT-registered buyer must show the buyer's TRN.
ALTER TABLE accounting.customers ADD COLUMN IF NOT EXISTS tax_number TEXT
  CHECK (tax_number IS NULL OR length(trim(tax_number)) BETWEEN 1 AND 40);
ALTER TABLE accounting.vendors ADD COLUMN IF NOT EXISTS tax_number TEXT
  CHECK (tax_number IS NULL OR length(trim(tax_number)) BETWEEN 1 AND 40);
