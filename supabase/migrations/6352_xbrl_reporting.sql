-- XBRL reporting (gap register: Financial Reporting, HIGH, public companies) - accounting-service.
--
-- Full XBRL is enormous: the real IFRS and US-GAAP taxonomies each hold thousands of elements, and
-- a compliant filing also needs a full linkbase (presentation/calculation/definition/label), a real
-- filer LEI, and a validator run against the taxonomy's own schema. None of that is built here.
--
-- What this migration gives a tenant instead: a small, curated set of the most common IFRS/US-GAAP
-- concepts (accounting.xbrl_taxonomy_elements, seeded below - about two dozen concepts per framework,
-- covering the standard revenue/COGS/opex/net-income and total-assets/liabilities/equity lines), a
-- place to map each of the tenant's own chart-of-accounts accounts onto one of those concepts
-- (accounting.xbrl_account_mappings), and (in the accounting service's xbrl.js / xbrl-calc.js) a
-- generator that reuses the existing accounting.balance_sheet() / accounting.profit_and_loss()
-- functions as the only source of figures and tags the mapped totals into a minimal, well-formed
-- XBRL instance document. This is a starting point for a company's own XBRL preparation workflow,
-- not a compliance guarantee - see xbrl-calc.js's header for the same caveat in the code.
--
-- NOT APPLIED. Live database apply needs the founder's yes.
--
-- Note: the live database already has two unrelated, undocumented tables - accounting.ixbrl_entity
-- and accounting.ixbrl_tag_map (one row each, no migration file ever created them; likely a prior
-- draft applied by hand). This migration does not touch, rename or reuse them: it adds new tables
-- under the names the gap-register task specified, so the two sets can be reconciled or dropped
-- later without colliding with this feature.

CREATE TABLE IF NOT EXISTS accounting.xbrl_taxonomy_elements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  concept_key TEXT NOT NULL CHECK (concept_key ~ '^[a-z][a-z0-9_]{0,59}$'),
  taxonomy TEXT NOT NULL CHECK (taxonomy IN ('ifrs-full', 'us-gaap')),
  qname TEXT NOT NULL CHECK (char_length(qname) BETWEEN 1 AND 120),
  label TEXT NOT NULL CHECK (char_length(label) BETWEEN 1 AND 200),
  statement TEXT NOT NULL CHECK (statement IN ('balance_sheet', 'income_statement')),
  period_type TEXT NOT NULL CHECK (period_type IN ('instant', 'duration')),
  balance TEXT NOT NULL CHECK (balance IN ('debit', 'credit')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (concept_key, taxonomy),
  UNIQUE (taxonomy, qname)
);

CREATE INDEX IF NOT EXISTS xbrl_taxonomy_elements_concept_idx ON accounting.xbrl_taxonomy_elements (concept_key);

-- One concept per account: a company tags each account it cares about with the single taxonomy
-- concept its balance rolls into (e.g. "Cash" and "M-Pesa paybill" might both map to
-- cash_and_equivalents). concept_key is validated against xbrl_taxonomy_elements by the accounting
-- service before every write, not by a foreign key here, because a concept_key names one concept
-- across both frameworks (two taxonomy rows) and a plain FK could only point at one taxonomy row.
CREATE TABLE IF NOT EXISTS accounting.xbrl_account_mappings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  account_id UUID NOT NULL REFERENCES accounting.accounts(id) ON DELETE CASCADE,
  concept_key TEXT NOT NULL CHECK (concept_key ~ '^[a-z][a-z0-9_]{0,59}$'),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, account_id)
);

CREATE INDEX IF NOT EXISTS xbrl_account_mappings_tenant_idx ON accounting.xbrl_account_mappings (tenant_id, concept_key);

-- Reference data: every tenant member reads the same curated list; nobody writes to it at runtime.
ALTER TABLE accounting.xbrl_taxonomy_elements ENABLE ROW LEVEL SECURITY;
CREATE POLICY xbrl_taxonomy_elements_view ON accounting.xbrl_taxonomy_elements FOR SELECT
  USING (EXISTS (SELECT 1 FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));

GRANT SELECT ON accounting.xbrl_taxonomy_elements TO authenticated;

-- Mappings are tenant-owned settings: viewers read, owner/admin/accountant maintain. No delete policy
-- beyond accountant - unmapping an account is routine cleanup, not something that needs owner sign-off.
ALTER TABLE accounting.xbrl_account_mappings ENABLE ROW LEVEL SECURITY;
CREATE POLICY xbrl_account_mappings_view ON accounting.xbrl_account_mappings FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY xbrl_account_mappings_insert ON accounting.xbrl_account_mappings FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY xbrl_account_mappings_update ON accounting.xbrl_account_mappings FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY xbrl_account_mappings_delete ON accounting.xbrl_account_mappings FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));

GRANT SELECT, INSERT, UPDATE, DELETE ON accounting.xbrl_account_mappings TO authenticated;

-- Seed: ~24 of the most common concepts, each with its IFRS (ifrs-full) and US-GAAP (us-gaap) tag.
-- Curated, not exhaustive - see the migration header. decimals/precision handling is left to the
-- generator (xbrl-calc.js); this table only names the concept, its tag per framework and its shape.
INSERT INTO accounting.xbrl_taxonomy_elements (concept_key, taxonomy, qname, label, statement, period_type, balance) VALUES
  ('cash_and_equivalents',          'ifrs-full', 'ifrs-full:CashAndCashEquivalents',                  'Cash and cash equivalents',            'balance_sheet',    'instant',  'debit'),
  ('cash_and_equivalents',          'us-gaap',   'us-gaap:CashAndCashEquivalentsAtCarryingValue',      'Cash and cash equivalents',            'balance_sheet',    'instant',  'debit'),
  ('trade_receivables',             'ifrs-full', 'ifrs-full:TradeAndOtherCurrentReceivables',          'Trade and other receivables',          'balance_sheet',    'instant',  'debit'),
  ('trade_receivables',             'us-gaap',   'us-gaap:AccountsReceivableNetCurrent',               'Accounts receivable, net',             'balance_sheet',    'instant',  'debit'),
  ('inventories',                   'ifrs-full', 'ifrs-full:Inventories',                              'Inventories',                           'balance_sheet',    'instant',  'debit'),
  ('inventories',                   'us-gaap',   'us-gaap:InventoryNet',                                'Inventory, net',                       'balance_sheet',    'instant',  'debit'),
  ('property_plant_equipment',      'ifrs-full', 'ifrs-full:PropertyPlantAndEquipment',                 'Property, plant and equipment',        'balance_sheet',    'instant',  'debit'),
  ('property_plant_equipment',      'us-gaap',   'us-gaap:PropertyPlantAndEquipmentNet',                'Property, plant and equipment, net',   'balance_sheet',    'instant',  'debit'),
  ('total_current_assets',          'ifrs-full', 'ifrs-full:CurrentAssets',                             'Total current assets',                 'balance_sheet',    'instant',  'debit'),
  ('total_current_assets',          'us-gaap',   'us-gaap:AssetsCurrent',                               'Total current assets',                 'balance_sheet',    'instant',  'debit'),
  ('total_assets',                  'ifrs-full', 'ifrs-full:Assets',                                    'Total assets',                         'balance_sheet',    'instant',  'debit'),
  ('total_assets',                  'us-gaap',   'us-gaap:Assets',                                      'Total assets',                         'balance_sheet',    'instant',  'debit'),
  ('trade_payables',                'ifrs-full', 'ifrs-full:TradeAndOtherCurrentPayables',              'Trade and other payables',             'balance_sheet',    'instant',  'credit'),
  ('trade_payables',                'us-gaap',   'us-gaap:AccountsPayableCurrent',                      'Accounts payable',                     'balance_sheet',    'instant',  'credit'),
  ('total_current_liabilities',     'ifrs-full', 'ifrs-full:CurrentLiabilities',                        'Total current liabilities',            'balance_sheet',    'instant',  'credit'),
  ('total_current_liabilities',     'us-gaap',   'us-gaap:LiabilitiesCurrent',                          'Total current liabilities',            'balance_sheet',    'instant',  'credit'),
  ('total_liabilities',             'ifrs-full', 'ifrs-full:Liabilities',                               'Total liabilities',                    'balance_sheet',    'instant',  'credit'),
  ('total_liabilities',             'us-gaap',   'us-gaap:Liabilities',                                 'Total liabilities',                    'balance_sheet',    'instant',  'credit'),
  ('share_capital',                 'ifrs-full', 'ifrs-full:IssuedCapital',                             'Issued capital',                       'balance_sheet',    'instant',  'credit'),
  ('share_capital',                 'us-gaap',   'us-gaap:CommonStockValue',                            'Common stock value',                   'balance_sheet',    'instant',  'credit'),
  ('retained_earnings',             'ifrs-full', 'ifrs-full:RetainedEarnings',                          'Retained earnings',                    'balance_sheet',    'instant',  'credit'),
  ('retained_earnings',             'us-gaap',   'us-gaap:RetainedEarningsAccumulatedDeficit',          'Retained earnings (accumulated deficit)','balance_sheet',   'instant',  'credit'),
  ('total_equity',                  'ifrs-full', 'ifrs-full:Equity',                                    'Total equity',                         'balance_sheet',    'instant',  'credit'),
  ('total_equity',                  'us-gaap',   'us-gaap:StockholdersEquity',                          'Total stockholders'' equity',          'balance_sheet',    'instant',  'credit'),
  ('revenue',                       'ifrs-full', 'ifrs-full:Revenue',                                   'Revenue',                               'income_statement', 'duration', 'credit'),
  ('revenue',                       'us-gaap',   'us-gaap:Revenues',                                    'Revenues',                              'income_statement', 'duration', 'credit'),
  ('cost_of_sales',                 'ifrs-full', 'ifrs-full:CostOfSales',                               'Cost of sales',                        'income_statement', 'duration', 'debit'),
  ('cost_of_sales',                 'us-gaap',   'us-gaap:CostOfGoodsAndServicesSold',                  'Cost of goods and services sold',      'income_statement', 'duration', 'debit'),
  ('gross_profit',                  'ifrs-full', 'ifrs-full:GrossProfit',                               'Gross profit',                         'income_statement', 'duration', 'credit'),
  ('gross_profit',                  'us-gaap',   'us-gaap:GrossProfit',                                 'Gross profit',                         'income_statement', 'duration', 'credit'),
  ('selling_general_admin_expense', 'ifrs-full', 'ifrs-full:SellingGeneralAndAdministrativeExpense',    'Selling, general and administrative expense', 'income_statement', 'duration', 'debit'),
  ('selling_general_admin_expense', 'us-gaap',   'us-gaap:SellingGeneralAndAdministrativeExpense',      'Selling, general and administrative expense', 'income_statement', 'duration', 'debit'),
  ('employee_benefits_expense',     'ifrs-full', 'ifrs-full:EmployeeBenefitsExpense',                   'Employee benefits expense',            'income_statement', 'duration', 'debit'),
  ('employee_benefits_expense',     'us-gaap',   'us-gaap:LaborAndRelatedExpense',                      'Labor and related expense',            'income_statement', 'duration', 'debit'),
  ('depreciation_amortization_expense', 'ifrs-full', 'ifrs-full:DepreciationAmortisationExpense',       'Depreciation and amortisation expense', 'income_statement', 'duration', 'debit'),
  ('depreciation_amortization_expense', 'us-gaap',   'us-gaap:DepreciationDepletionAndAmortization',    'Depreciation, depletion and amortization', 'income_statement', 'duration', 'debit'),
  ('finance_costs',                 'ifrs-full', 'ifrs-full:FinanceCosts',                              'Finance costs',                        'income_statement', 'duration', 'debit'),
  ('finance_costs',                 'us-gaap',   'us-gaap:InterestExpense',                             'Interest expense',                     'income_statement', 'duration', 'debit'),
  ('other_expenses',                'ifrs-full', 'ifrs-full:OtherExpenseByNature',                      'Other expenses, by nature',            'income_statement', 'duration', 'debit'),
  ('other_expenses',                'us-gaap',   'us-gaap:OtherExpenses',                               'Other expenses',                       'income_statement', 'duration', 'debit'),
  ('total_expenses',                'ifrs-full', 'ifrs-full:Expenses',                                  'Total expenses',                       'income_statement', 'duration', 'debit'),
  ('total_expenses',                'us-gaap',   'us-gaap:CostsAndExpenses',                            'Total costs and expenses',             'income_statement', 'duration', 'debit'),
  ('income_tax_expense',            'ifrs-full', 'ifrs-full:IncomeTaxExpenseContinuingOperations',      'Income tax expense',                   'income_statement', 'duration', 'debit'),
  ('income_tax_expense',            'us-gaap',   'us-gaap:IncomeTaxExpenseBenefit',                     'Income tax expense (benefit)',         'income_statement', 'duration', 'debit'),
  ('net_income',                    'ifrs-full', 'ifrs-full:ProfitLoss',                                'Profit (loss)',                        'income_statement', 'duration', 'credit'),
  ('net_income',                    'us-gaap',   'us-gaap:NetIncomeLoss',                               'Net income (loss)',                    'income_statement', 'duration', 'credit')
ON CONFLICT (concept_key, taxonomy) DO NOTHING;
