-- 104: Indexes for unindexed foreign keys (accounting / inventory / treasury, incl. 087-102 tables),
-- and a per-tenant advisory lock on accounting.run_amortisation so two runs cannot post the same month twice
-- (same pattern as run_leases / run_ecl in 103).

CREATE INDEX IF NOT EXISTS idx_accrual_templates_expense_account_id ON accounting.accrual_templates (expense_account_id);
CREATE INDEX IF NOT EXISTS idx_accruals_entry_id ON accounting.accruals (entry_id);
CREATE INDEX IF NOT EXISTS idx_accruals_expense_account_id ON accounting.accruals (expense_account_id);
CREATE INDEX IF NOT EXISTS idx_accruals_reversal_entry_id ON accounting.accruals (reversal_entry_id);
CREATE INDEX IF NOT EXISTS idx_ap_approval_log_bill_id ON accounting.ap_approval_log (bill_id);
CREATE INDEX IF NOT EXISTS idx_ap_approval_rules_vendor_id ON accounting.ap_approval_rules (vendor_id);
CREATE INDEX IF NOT EXISTS idx_ap_bill_approvals_rule_id ON accounting.ap_bill_approvals (rule_id);
CREATE INDEX IF NOT EXISTS idx_ap_payment_run_lines_credit_id ON accounting.ap_payment_run_lines (credit_id);
CREATE INDEX IF NOT EXISTS idx_ap_payment_run_lines_payment_id ON accounting.ap_payment_run_lines (payment_id);
CREATE INDEX IF NOT EXISTS idx_ap_payment_run_lines_tenant_id ON accounting.ap_payment_run_lines (tenant_id);
CREATE INDEX IF NOT EXISTS idx_ap_payment_runs_bank_account_id ON accounting.ap_payment_runs (bank_account_id);
CREATE INDEX IF NOT EXISTS idx_bank_suggestions_account_id ON accounting.bank_suggestions (account_id);
CREATE INDEX IF NOT EXISTS idx_bank_suggestions_bill_id ON accounting.bank_suggestions (bill_id);
CREATE INDEX IF NOT EXISTS idx_bank_suggestions_invoice_id ON accounting.bank_suggestions (invoice_id);
CREATE INDEX IF NOT EXISTS idx_benefit_plans_opening_entry_id ON accounting.benefit_plans (opening_entry_id);
CREATE INDEX IF NOT EXISTS idx_benefit_valuations_cash_account_id ON accounting.benefit_valuations (cash_account_id);
CREATE INDEX IF NOT EXISTS idx_benefit_valuations_entry_id ON accounting.benefit_valuations (entry_id);
CREATE INDEX IF NOT EXISTS idx_benefit_valuations_reversal_entry_id ON accounting.benefit_valuations (reversal_entry_id);
CREATE INDEX IF NOT EXISTS idx_benefit_valuations_tenant_id ON accounting.benefit_valuations (tenant_id);
CREATE INDEX IF NOT EXISTS idx_close_flux_notes_tenant_id ON accounting.close_flux_notes (tenant_id);
CREATE INDEX IF NOT EXISTS idx_close_recs_tenant_id ON accounting.close_recs (tenant_id);
CREATE INDEX IF NOT EXISTS idx_close_tasks_tenant_id ON accounting.close_tasks (tenant_id);
CREATE INDEX IF NOT EXISTS idx_company_groups_created_by ON accounting.company_groups (created_by);
CREATE INDEX IF NOT EXISTS idx_consolidation_acquisitions_subsidiary_id ON accounting.consolidation_acquisitions (subsidiary_id);
CREATE INDEX IF NOT EXISTS idx_consolidation_impairments_tenant_id ON accounting.consolidation_impairments (tenant_id);
CREATE INDEX IF NOT EXISTS idx_deferred_tax_runs_entry_id ON accounting.deferred_tax_runs (entry_id);
CREATE INDEX IF NOT EXISTS idx_hedge_events_entry_id ON accounting.hedge_events (entry_id);
CREATE INDEX IF NOT EXISTS idx_hedge_events_pl_account_id ON accounting.hedge_events (pl_account_id);
CREATE INDEX IF NOT EXISTS idx_hedge_events_tenant_id ON accounting.hedge_events (tenant_id);
CREATE INDEX IF NOT EXISTS idx_hedge_relationships_hedged_item_account_id ON accounting.hedge_relationships (hedged_item_account_id);
CREATE INDEX IF NOT EXISTS idx_intangible_amortisation_entry_id ON accounting.intangible_amortisation (entry_id);
CREATE INDEX IF NOT EXISTS idx_intangible_amortisation_tenant_id ON accounting.intangible_amortisation (tenant_id);
CREATE INDEX IF NOT EXISTS idx_intangible_impairments_entry_id ON accounting.intangible_impairments (entry_id);
CREATE INDEX IF NOT EXISTS idx_intangible_impairments_intangible_id ON accounting.intangible_impairments (intangible_id);
CREATE INDEX IF NOT EXISTS idx_intangible_impairments_tenant_id ON accounting.intangible_impairments (tenant_id);
CREATE INDEX IF NOT EXISTS idx_intangibles_credit_account_id ON accounting.intangibles (credit_account_id);
CREATE INDEX IF NOT EXISTS idx_intercompany_entries_created_by ON accounting.intercompany_entries (created_by);
CREATE INDEX IF NOT EXISTS idx_intercompany_entries_from_entry ON accounting.intercompany_entries (from_entry);
CREATE INDEX IF NOT EXISTS idx_intercompany_entries_to_entry ON accounting.intercompany_entries (to_entry);
CREATE INDEX IF NOT EXISTS idx_plan_asset_movements_cash_account_id ON accounting.plan_asset_movements (cash_account_id);
CREATE INDEX IF NOT EXISTS idx_plan_asset_movements_entry_id ON accounting.plan_asset_movements (entry_id);
CREATE INDEX IF NOT EXISTS idx_plan_asset_movements_reversal_entry_id ON accounting.plan_asset_movements (reversal_entry_id);
CREATE INDEX IF NOT EXISTS idx_plan_asset_movements_tenant_id ON accounting.plan_asset_movements (tenant_id);
CREATE INDEX IF NOT EXISTS idx_prepayment_periods_entry_id ON accounting.prepayment_periods (entry_id);
CREATE INDEX IF NOT EXISTS idx_prepayments_bill_id ON accounting.prepayments (bill_id);
CREATE INDEX IF NOT EXISTS idx_prepayments_cash_account_id ON accounting.prepayments (cash_account_id);
CREATE INDEX IF NOT EXISTS idx_prepayments_expense_account_id ON accounting.prepayments (expense_account_id);
CREATE INDEX IF NOT EXISTS idx_reminder_log_customer_id ON accounting.reminder_log (customer_id);
CREATE INDEX IF NOT EXISTS idx_settings_online_payment_account_id ON accounting.settings (online_payment_account_id);
CREATE INDEX IF NOT EXISTS idx_tax_loss_dta_runs_entry_id ON accounting.tax_loss_dta_runs (entry_id);
CREATE INDEX IF NOT EXISTS idx_tax_loss_utilisations_tenant_id ON accounting.tax_loss_utilisations (tenant_id);
CREATE INDEX IF NOT EXISTS idx_tax_payments_cash_account_id ON accounting.tax_payments (cash_account_id);
CREATE INDEX IF NOT EXISTS idx_tax_payments_entry_id ON accounting.tax_payments (entry_id);
CREATE INDEX IF NOT EXISTS idx_temporary_differences_asset_id ON accounting.temporary_differences (asset_id);
CREATE INDEX IF NOT EXISTS idx_counts_category_id ON inventory.counts (category_id);
CREATE INDEX IF NOT EXISTS idx_counts_location_id ON inventory.counts (location_id);
CREATE INDEX IF NOT EXISTS idx_transfers_from_location ON inventory.transfers (from_location);
CREATE INDEX IF NOT EXISTS idx_transfers_to_location ON inventory.transfers (to_location);
CREATE INDEX IF NOT EXISTS idx_risk_acks_acked_by ON treasury.risk_acks (acked_by);
CREATE INDEX IF NOT EXISTS idx_risk_limits_updated_by ON treasury.risk_limits (updated_by);

-- Same signature and body as before, plus the per-tenant lock.
CREATE OR REPLACE FUNCTION accounting.run_amortisation(p_tenant uuid, p_through date)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  r RECORD;
  n INTEGER := 0;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_through IS NULL OR p_through > current_date THEN
    RAISE EXCEPTION 'Choose a date up to today';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 33));
  PERFORM accounting.intangible_accounts(p_tenant);
  FOR r IN SELECT id FROM accounting.intangibles WHERE tenant_id = p_tenant AND status = 'active' AND life_months IS NOT NULL
      ORDER BY start_date LOOP
    n := n + accounting.amortise_intangible(p_tenant, r.id, p_through);
  END LOOP;
  RETURN n;
END;
$function$;
