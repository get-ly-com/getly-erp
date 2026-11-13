-- Run after supabase-migration-104.
-- Shared prep for the ERP-gaps sprint (106-114): registers new ledger source types once.
ALTER TABLE accounting.journal_entries DROP CONSTRAINT journal_entries_source_type_check;
ALTER TABLE accounting.journal_entries ADD CONSTRAINT journal_entries_source_type_check CHECK (source_type IN (
  'accrual', 'accrual_reversal', 'allocation', 'amortisation', 'asset', 'bank', 'bank_feed', 'bill', 'closing', 'consolidation', 'credit_note',
  'cta', 'deferred_tax', 'depreciation', 'dividend', 'ecl', 'employee_benefit', 'equity', 'expense', 'fx_revaluation',
  'hedge', 'hr_expense', 'hr_expense_payment', 'impairment', 'income_tax', 'intangible', 'intercompany', 'invoice',
  'invoice_cost', 'invoice_payment', 'lease', 'lease_modification', 'lease_period', 'manual', 'nci', 'nrv_reversal',
  'nrv_writedown', 'oci', 'payment', 'payment_run', 'payroll', 'payroll_payment', 'payroll_tax', 'plan_assets',
  'prepayment', 'prepayment_release', 'provision', 'revenue', 'spend_advance', 'spend_advance_return',
  'spend_card_payment', 'spend_card_txn', 'stock_adjustment', 'tax_loss', 'vendor_credit', 'withholding_tax'
));
NOTIFY pgrst, 'reload schema';
