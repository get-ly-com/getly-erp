import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { currentTenantId } from '@/lib/db';
import { useIndustry } from '@/lib/industry';

export const GROUPS: { name: string; only?: string; sections: { name: string; path: string; only?: string }[] }[] = [
  {
    name: 'Sales',
    sections: [
      { name: 'Invoices and expenses', path: '/saas/accounting' },
      { name: 'Customers', path: '/saas/accounting/customers' },
      { name: 'Follow-ups', path: '/saas/accounting/follow-ups' },
      { name: 'Automatic reminders', path: '/saas/accounting/reminders' },
      { name: 'Receive payment', path: '/saas/accounting/receive-payment' },
      { name: 'Disputes', path: '/saas/accounting/disputes' },
      { name: 'Proforma invoices', path: '/saas/accounting/proforma' },
      { name: 'Statements', path: '/saas/accounting/statements' },
      { name: 'Recurring invoices', path: '/saas/accounting/recurring' },
      { name: 'Recurring bills', path: '/saas/accounting/recurring-bills' },
      { name: 'Recurring journals', path: '/saas/accounting/recurring-journals' },
      { name: 'Instalment plans', path: '/saas/accounting/instalments', only: 'property' },
      { name: 'Revenue schedules', path: '/saas/accounting/revenue' }
    ]
  },
  {
    name: 'Purchases',
    sections: [
      { name: 'Bills', path: '/saas/accounting/bills' },
      { name: 'Bill inbox', path: '/saas/accounting/bill-inbox' },
      { name: 'Bill approvals', path: '/saas/accounting/bill-approvals' },
      { name: 'Payment runs', path: '/saas/accounting/payment-runs' },
      { name: 'Purchase orders', path: '/saas/accounting/purchase-orders' },
      { name: 'Rebates', path: '/saas/accounting/rebates' },
      { name: 'Vendors', path: '/saas/accounting/vendors' }
    ]
  },
  {
    name: 'Banking and tax',
    sections: [
      { name: 'Banking', path: '/saas/accounting/banking' },
      { name: 'Bank feeds', path: '/saas/accounting/bank-feeds' },
      { name: 'Tax', path: '/saas/accounting/taxes' },
      { name: 'Tax returns', path: '/saas/accounting/tax-returns' },
      { name: 'Zakat', path: '/saas/accounting/zakat' },
      { name: 'Tax engine', path: '/saas/accounting/tax-engine' },
      { name: 'Withholding and 1099', path: '/saas/accounting/withholding' },
      { name: 'E-invoicing', path: '/saas/accounting/e-invoicing' },
      { name: 'E-invoicing gateway', path: '/saas/accounting/einvoice-gateway' },
      { name: 'Egypt and Kenya e-invoicing', path: '/saas/accounting/einvoice-eg-ke' },
      { name: 'KSeF (Poland)', path: '/saas/accounting/ksef' },
      { name: 'MyInvois (Malaysia)', path: '/saas/accounting/myinvois' },
      { name: 'FBR Pakistan', path: '/saas/accounting/fbr' },
      { name: 'GST e-invoice (India)', path: '/saas/accounting/gst-einvoice' },
      { name: 'VERI*FACTU (Spain)', path: '/saas/accounting/verifactu' },
      { name: 'myDATA (Greece)', path: '/saas/accounting/mydata' },
      { name: 'DIAN (Colombia)', path: '/saas/accounting/dian' },
      { name: 'Currencies', path: '/saas/accounting/currencies' }
    ]
  },
  {
    name: 'Assets and planning',
    sections: [
      { name: 'Fixed assets', path: '/saas/accounting/assets' },
      { name: 'Intangibles', path: '/saas/accounting/intangibles' },
      { name: 'Leases', path: '/saas/accounting/leases' },
      { name: 'Impairment', path: '/saas/accounting/impairment' },
      { name: 'Provisions', path: '/saas/accounting/provisions' },
      { name: 'Prepayments and accruals', path: '/saas/accounting/prepayments' },
      { name: 'Budgets', path: '/saas/accounting/budgets' },
      { name: 'Board pack', path: '/saas/accounting/board-pack' },
      { name: 'Planning', path: '/saas/accounting/planning' },
      { name: 'Allocations', path: '/saas/accounting/allocations' },
      { name: 'Cost centers', path: '/saas/accounting/cost-centers' },
      { name: 'Funds', path: '/saas/accounting/funds' },
      { name: 'Donors', path: '/saas/accounting/donors' },
      { name: 'Grants', path: '/saas/accounting/grants' },
      { name: 'Appropriations', path: '/saas/accounting/appropriations' },
      { name: 'Permits and licences', path: '/saas/accounting/permits' },
      { name: 'Grants we award', path: '/saas/accounting/grants-awarded' },
      { name: 'Inspections and online permits', path: '/saas/accounting/inspections' },
      { name: 'Multi-year budgets and transfers', path: '/saas/accounting/budget-planning' },
      { name: 'Statutory statements', path: '/saas/accounting/public-statements' },
      { name: 'Property rates', path: '/saas/accounting/property-rates' },
      { name: 'Tenders', path: '/saas/accounting/tenders' }
    ]
  },
  {
    name: 'Ledger',
    sections: [
      { name: 'Chart of accounts', path: '/saas/accounting/accounts' },
      { name: 'Journal', path: '/saas/accounting/journal' },
      { name: 'General ledger', path: '/saas/accounting/ledger' },
      { name: 'Trial balance', path: '/saas/accounting/trial-balance' },
      { name: 'Books', path: '/saas/accounting/books' }
    ]
  },
  {
    name: 'IFRS reporting',
    sections: [
      { name: 'Income tax', path: '/saas/accounting/income-tax' },
      { name: 'Equity and OCI', path: '/saas/accounting/equity' },
      { name: 'Employee benefits', path: '/saas/accounting/employee-benefits' },
      { name: 'Hedges', path: '/saas/accounting/hedges' },
      { name: 'Cash flow', path: '/saas/accounting/cash-flow' },
      { name: 'Consolidation', path: '/saas/accounting/consolidation' },
      { name: 'Group reporting and EPS', path: '/saas/accounting/group-reporting' },
      { name: 'Operating segments', path: '/saas/accounting/segments' },
      { name: 'Related parties', path: '/saas/accounting/related-parties' },
      { name: 'Disclosure notes', path: '/saas/accounting/disclosures' },
      { name: 'iXBRL filing', path: '/saas/accounting/ixbrl' }
    ]
  },
  {
    name: 'Property and lending',
    only: 'property',
    sections: [
      { name: 'Rent roll', path: '/saas/accounting/rent-roll' },
      { name: 'Unit availability', path: '/saas/accounting/unit-board' },
      { name: 'Loans', path: '/saas/accounting/loans' },
      { name: 'Portfolio at risk', path: '/saas/accounting/portfolio-at-risk' }
    ]
  },
  {
    name: 'Banking and insurance',
    only: 'finance',
    sections: [
      { name: 'Deposits', path: '/saas/accounting/deposits' },
      { name: 'Teller', path: '/saas/accounting/teller' },
      { name: 'Loan provisions', path: '/saas/accounting/loan-provisions' },
      { name: 'Insurance', path: '/saas/accounting/insurance' },
      { name: 'Claims', path: '/saas/accounting/claims' },
      { name: 'Credit risk and capital', path: '/saas/accounting/bank-risk' },
      { name: 'Cheque clearing', path: '/saas/accounting/cheques' },
      { name: 'Petty cash', path: '/saas/accounting/petty-cash' },
      { name: 'Compliance and payments', path: '/saas/accounting/bank-compliance' },
      { name: 'Rating and quotes', path: '/saas/accounting/insurance-quotes' },
      { name: 'Policy changes and renewals', path: '/saas/accounting/insurance-policies' },
      { name: 'IFRS 17 and solvency', path: '/saas/accounting/ifrs17' },
      { name: 'Reinsurance and commissions', path: '/saas/accounting/reinsurance' }
    ]
  },
  {
    name: 'Reports and controls',
    sections: [
      { name: 'Reports', path: '/saas/accounting/reports' },
      { name: 'Month-end close', path: '/saas/accounting/close' },
      { name: 'Period end', path: '/saas/accounting/period-end' },
      { name: 'Company group', path: '/saas/accounting/group' },
      { name: 'Intercompany invoices', path: '/saas/accounting/intercompany-invoices' },
      { name: 'Practice (all clients)', path: '/saas/accounting/practice' },
      { name: 'Controls', path: '/saas/accounting/controls' },
      { name: 'Segregation of duties', path: '/saas/accounting/sod' },
      { name: 'Anomalies', path: '/saas/accounting/anomalies' }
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
  const code = useIndustry(tenant)?.code || null;
  const fits = (item: { only?: string; path?: string; sections?: { path: string }[] }) =>
    !item.only || !code || FOR[item.only]?.includes(code)
    || item.path === pathname || Boolean(item.sections?.some(({ path }) => path === pathname));
  const groups = GROUPS.filter(fits).map((g) => ({ ...g, sections: g.sections.filter(fits) }));
  const current = groups.find(({ sections }) => sections.some(({ path }) => path === pathname)) || groups[0];

  return (
    <div>
      <nav className="subnav groups" aria-label="Accounting areas">
        {groups.map((group) => (
          <Link key={group.name} href={group.sections[0].path} className={group === current ? 'active' : ''}>{group.name}</Link>
        ))}
      </nav>
      <nav className="subnav" aria-label={current.name}>
        {current.sections.map(({ name, path }) => (
          <Link key={path} href={path} className={pathname === path ? 'active' : ''}>{name}</Link>
        ))}
      </nav>
    </div>
  );
}
