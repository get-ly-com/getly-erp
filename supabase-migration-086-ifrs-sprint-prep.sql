-- Run after supabase-migration-085.
-- Shared prep for the IFRS sprint (migrations 087-094): every new ledger source type is registered
-- here once, so the parallel migrations never rewrite this constraint and drop each other's types.
ALTER TABLE accounting.journal_entries DROP CONSTRAINT journal_entries_source_type_check;
ALTER TABLE accounting.journal_entries ADD CONSTRAINT journal_entries_source_type_check CHECK (source_type IN (
  'amortisation', 'asset', 'bank', 'bill', 'closing', 'credit_note', 'deferred_tax', 'depreciation', 'dividend',
  'ecl', 'employee_benefit', 'equity', 'expense', 'fx_revaluation', 'hedge', 'hr_expense', 'hr_expense_payment',
  'impairment', 'income_tax', 'intangible', 'intercompany', 'invoice', 'invoice_cost', 'invoice_payment', 'lease',
  'lease_modification', 'lease_period', 'manual', 'nci', 'nrv_reversal', 'nrv_writedown', 'oci', 'payment',
  'payroll', 'payroll_payment', 'payroll_tax', 'provision', 'revenue', 'spend_advance', 'spend_advance_return',
  'spend_card_payment', 'spend_card_txn', 'stock_adjustment', 'vendor_credit'
));
NOTIFY pgrst, 'reload schema';
