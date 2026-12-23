import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { currentTenantId } from '@/lib/db';
import { useIndustry, wordsOf } from '@/lib/industry';

export const GROUPS: { name: string; only?: string; sections: { name: string; path: string; only?: string }[] }[] = [
  {
    name: 'Sales',
    sections: [
      { name: 'Invoices and expenses', path: '/dashboard/accounting' },
      { name: 'Customers', path: '/dashboard/accounting/customers' },
      { name: 'Follow-ups', path: '/dashboard/accounting/follow-ups' },
      { name: 'Collections', path: '/dashboard/accounting/collections' },
      { name: 'Customer credit scores', path: '/dashboard/accounting/credit-scores' },
      { name: 'Cash and sales forecast', path: '/dashboard/accounting/cash-forecast' },
      { name: 'Automatic reminders', path: '/dashboard/accounting/reminders' },
      { name: 'Auto-chase', path: '/dashboard/accounting/auto-chase' },
      { name: 'Receive payment', path: '/dashboard/accounting/receive-payment' },
      { name: 'Disputes', path: '/dashboard/accounting/disputes' },
      { name: 'Proforma invoices', path: '/dashboard/accounting/proforma' },
      { name: 'Statements', path: '/dashboard/accounting/statements' },
      { name: 'Recurring invoices', path: '/dashboard/accounting/recurring' },
      { name: 'Recurring bills', path: '/dashboard/accounting/recurring-bills' },
      { name: 'Recurring journals', path: '/dashboard/accounting/recurring-journals' },
      { name: 'Instalment plans', path: '/dashboard/accounting/instalments', only: 'property' },
      { name: 'Revenue schedules', path: '/dashboard/accounting/revenue' },
      { name: 'Monthly earning plans', path: '/dashboard/accounting/revenue-schedules-plan' },
      { name: 'Usage billing', path: '/dashboard/accounting/usage-billing' }
    ]
  },
  {
    name: 'Purchases',
    sections: [
      { name: 'Bills', path: '/dashboard/accounting/bills' },
      { name: 'Bill inbox', path: '/dashboard/accounting/bill-inbox' },
      { name: 'Bill approvals', path: '/dashboard/accounting/bill-approvals' },
      { name: 'Bill fraud checks', path: '/dashboard/accounting/bill-fraud-checks' },
      { name: 'Payment runs', path: '/dashboard/accounting/payment-runs' },
      { name: 'Purchase orders', path: '/dashboard/accounting/purchase-orders' },
      { name: 'Rebates', path: '/dashboard/accounting/rebates' },
      { name: 'Vendors', path: '/dashboard/accounting/vendors' }
    ]
  },
  {
    name: 'Banking and tax',
    sections: [
      { name: 'Banking', path: '/dashboard/accounting/banking' },
      { name: 'Bank feeds', path: '/dashboard/accounting/bank-feeds' },
      { name: 'Tax', path: '/dashboard/accounting/taxes' },
      { name: 'Tax returns', path: '/dashboard/accounting/tax-returns' },
      { name: 'Tax deadlines', path: '/dashboard/accounting/tax-deadlines' },
      { name: 'Zakat', path: '/dashboard/accounting/zakat' },
      { name: 'Tax engine', path: '/dashboard/accounting/tax-engine' },
      { name: 'Tax rate updates', path: '/dashboard/accounting/tax-rate-updates' },
      { name: 'Tax authorities', path: '/dashboard/accounting/tax-authorities' },
      { name: 'Tax audit trail', path: '/dashboard/accounting/tax-audit-trail' },
      { name: 'Transfer pricing', path: '/dashboard/accounting/transfer-pricing' },
      { name: 'Customs duties', path: '/dashboard/accounting/customs-duties' },
      { name: 'Withholding and 1099', path: '/dashboard/accounting/withholding' },
      { name: 'E-invoicing', path: '/dashboard/accounting/e-invoicing' },
      { name: 'E-invoicing gateway', path: '/dashboard/accounting/einvoice-gateway' },
      { name: 'Egypt and Kenya e-invoicing', path: '/dashboard/accounting/einvoice-eg-ke' },
      { name: 'KSeF (Poland)', path: '/dashboard/accounting/ksef' },
      { name: 'MyInvois (Malaysia)', path: '/dashboard/accounting/myinvois' },
      { name: 'FBR Pakistan', path: '/dashboard/accounting/fbr' },
      { name: 'GST e-invoice (India)', path: '/dashboard/accounting/gst-einvoice' },
      { name: 'VERI*FACTU (Spain)', path: '/dashboard/accounting/verifactu' },
      { name: 'myDATA (Greece)', path: '/dashboard/accounting/mydata' },
      { name: 'DIAN (Colombia)', path: '/dashboard/accounting/dian' },
      { name: 'Currencies', path: '/dashboard/accounting/currencies' },
      { name: 'Sales accounts', path: '/dashboard/accounting/sales-accounts' }
    ]
  },
  {
    name: 'Assets and planning',
    sections: [
      { name: 'Fixed assets', path: '/dashboard/accounting/assets' },
      { name: 'Intangibles', path: '/dashboard/accounting/intangibles' },
      { name: 'Leases', path: '/dashboard/accounting/leases' },
      { name: 'Impairment', path: '/dashboard/accounting/impairment' },
      { name: 'Provisions', path: '/dashboard/accounting/provisions' },
      { name: 'Prepayments and accruals', path: '/dashboard/accounting/prepayments' },
      { name: 'Budgets', path: '/dashboard/accounting/budgets' },
      { name: 'Rolling forecast', path: '/dashboard/accounting/budget-forecast' },
      { name: 'Budget check-up', path: '/dashboard/accounting/budget-insights' },
      { name: 'Budget requests', path: '/dashboard/accounting/budget-requests' },
      { name: 'Board pack', path: '/dashboard/accounting/board-pack' },
      { name: 'Lender pack', path: '/dashboard/accounting/lender-pack' },
      { name: 'Planning', path: '/dashboard/accounting/planning' },
      { name: 'Allocations', path: '/dashboard/accounting/allocations' },
      { name: 'Cost by activity', path: '/dashboard/accounting/abc-costing' },
      { name: 'Quality checks', path: '/dashboard/accounting/quality-inspection' },
      { name: 'Cost centers', path: '/dashboard/accounting/cost-centers' },
      { name: 'Cost center profit', path: '/dashboard/accounting/cost-center-profit' },
      { name: 'Cost variance and forecast', path: '/dashboard/accounting/cost-variance' },
      { name: 'Target costing', path: '/dashboard/accounting/target-costing' },
      { name: 'Funds', path: '/dashboard/accounting/funds' },
      { name: 'Donors', path: '/dashboard/accounting/donors' },
      { name: 'Grants', path: '/dashboard/accounting/grants' },
      { name: 'Appropriations', path: '/dashboard/accounting/appropriations' },
      { name: 'Permits and licences', path: '/dashboard/accounting/permits' },
      { name: 'Grants we award', path: '/dashboard/accounting/grants-awarded' },
      { name: 'Inspections and online permits', path: '/dashboard/accounting/inspections' },
      { name: 'Multi-year budgets and transfers', path: '/dashboard/accounting/budget-planning' },
      { name: 'Statutory statements', path: '/dashboard/accounting/public-statements' },
      { name: 'Property rates', path: '/dashboard/accounting/property-rates' },
      { name: 'Tenders', path: '/dashboard/accounting/tenders' }
    ]
  },
  {
    name: 'Ledger',
    sections: [
      { name: 'Chart of accounts', path: '/dashboard/accounting/accounts' },
      { name: 'Journal', path: '/dashboard/accounting/journal' },
      { name: 'General ledger', path: '/dashboard/accounting/ledger' },
      { name: 'Trial balance', path: '/dashboard/accounting/trial-balance' },
      { name: 'Parallel ledgers', path: '/dashboard/accounting/parallel-ledgers' },
      { name: 'Account matching', path: '/dashboard/accounting/account-matching' },
      { name: 'Cost center ledger', path: '/dashboard/accounting/cost-center-ledger' },
      { name: 'Books', path: '/dashboard/accounting/books' }
    ]
  },
  {
    name: 'IFRS reporting',
    sections: [
      { name: 'Income tax', path: '/dashboard/accounting/income-tax' },
      { name: 'Equity and OCI', path: '/dashboard/accounting/equity' },
      { name: 'Employee benefits', path: '/dashboard/accounting/employee-benefits' },
      { name: 'Hedges', path: '/dashboard/accounting/hedges' },
      { name: 'Cash flow', path: '/dashboard/accounting/cash-flow' },
      { name: 'Consolidation', path: '/dashboard/accounting/consolidation' },
      { name: 'Group reporting and EPS', path: '/dashboard/accounting/group-reporting' },
      { name: 'Cash pooling', path: '/dashboard/accounting/cash-pooling' },
      { name: 'Operating segments', path: '/dashboard/accounting/segments' },
      { name: 'Profit margins', path: '/dashboard/accounting/margins' },
      { name: 'Internal orders', path: '/dashboard/accounting/internal-orders' },
      { name: 'Related parties', path: '/dashboard/accounting/related-parties' },
      { name: 'Disclosure notes', path: '/dashboard/accounting/disclosures' },
      { name: 'iXBRL filing', path: '/dashboard/accounting/ixbrl' },
      { name: 'Report templates', path: '/dashboard/accounting/report-templates' },
      { name: 'Ask for a report', path: '/dashboard/accounting/ask-reports' }
    ]
  },
  {
    name: 'Property and lending',
    only: 'property',
    sections: [
      { name: 'Rent roll', path: '/dashboard/accounting/rent-roll' },
      { name: 'Unit availability', path: '/dashboard/accounting/unit-board' },
      { name: 'Loans', path: '/dashboard/accounting/loans' },
      { name: 'Portfolio at risk', path: '/dashboard/accounting/portfolio-at-risk' }
    ]
  },
  {
    name: 'Banking and insurance',
    only: 'finance',
    sections: [
      { name: 'Deposits', path: '/dashboard/accounting/deposits' },
      { name: 'Teller', path: '/dashboard/accounting/teller' },
      { name: 'Loan provisions', path: '/dashboard/accounting/loan-provisions' },
      { name: 'Insurance', path: '/dashboard/accounting/insurance' },
      { name: 'Claims', path: '/dashboard/accounting/claims' },
      { name: 'Credit risk and capital', path: '/dashboard/accounting/bank-risk' },
      { name: 'Cheque clearing', path: '/dashboard/accounting/cheques' },
      { name: 'Petty cash', path: '/dashboard/accounting/petty-cash' },
      { name: 'Compliance and payments', path: '/dashboard/accounting/bank-compliance' },
      { name: 'Rating and quotes', path: '/dashboard/accounting/insurance-quotes' },
      { name: 'Policy changes and renewals', path: '/dashboard/accounting/insurance-policies' },
      { name: 'IFRS 17 and solvency', path: '/dashboard/accounting/ifrs17' },
      { name: 'Reinsurance and commissions', path: '/dashboard/accounting/reinsurance' }
    ]
  },
  {
    name: 'Reports and controls',
    sections: [
      { name: 'Reports', path: '/dashboard/accounting/reports' },
      { name: 'Report builder', path: '/dashboard/accounting/report-builder' },
      { name: 'Month-end close', path: '/dashboard/accounting/close' },
      { name: 'Period end', path: '/dashboard/accounting/period-end' },
      { name: 'Company group', path: '/dashboard/accounting/group' },
      { name: 'Intercompany invoices', path: '/dashboard/accounting/intercompany-invoices' },
      { name: 'Practice (all clients)', path: '/dashboard/accounting/practice' },
      { name: 'Controls', path: '/dashboard/accounting/controls' },
      { name: 'Segregation of duties', path: '/dashboard/accounting/sod' },
      { name: 'Control checks', path: '/dashboard/accounting/sox-controls' },
      { name: 'Anomalies', path: '/dashboard/accounting/anomalies' }
    ]
  }
];

// Areas only some industries need. A company with no industry chosen still sees everything.
const FOR: Record<string, string[]> = {
  property: ['real_estate_dev', 'property_mgmt', 'microfinance', 'bank_coop', 'car_dealer', 'education', 'school', 'training_institute'],
  finance: ['bank_coop', 'microfinance', 'insurer', 'insurance_agency']
};

export default function AccountingNav() {
  const { pathname } = useRouter();
  const [tenant, setTenant] = useState('');
  useEffect(() => { currentTenantId().then(setTenant, () => undefined); }, []);
  const industry = useIndustry(tenant);
  const code = industry?.code || null;
  const words = wordsOf(industry);
  const fits = (item: { only?: string; path?: string; sections?: { path: string }[] }) =>
    !item.only || !code || FOR[item.only]?.includes(code)
    || item.path === pathname || Boolean(item.sections?.some(({ path }) => path === pathname));
  const groups = GROUPS.filter(fits).map((g) => ({ ...g, sections: g.sections.filter(fits) }));
  const current = groups.find(({ sections }) => sections.some(({ path }) => path === pathname)) || groups[0];
  const label = (name: string, path: string) => (path === '/dashboard/accounting/customers' ? words.customers : name);

  return (
    <div>
      <nav className="subnav groups" aria-label="Accounting areas">
        {groups.map((group) => (
          <Link key={group.name} href={group.sections[0].path} className={group === current ? 'active' : ''}>{group.name}</Link>
        ))}
      </nav>
      <nav className="subnav" aria-label={current.name}>
        {current.sections.map(({ name, path }) => (
          <Link key={path} href={path} className={pathname === path ? 'active' : ''}>{label(name, path)}</Link>
        ))}
      </nav>
    </div>
  );
}
