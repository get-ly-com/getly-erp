import Link from 'next/link';
import { useRouter } from 'next/router';
import PreparedNote from '@/components/PreparedNote';
import { usePrefill } from '@/lib/prefill';
import { FormEvent, useEffect, useState } from 'react';
import {
  Amount, BarChart, CreateMenu, DrawerActions, DrawerHero, DrawerSection, Facts, FilterPills, InsightCard, InsightsRow,
  NameWithAvatar, PageHead, RankedList, SortTh, StatusPill, isOverdue, rowOpener, shownStatus, styles, useSort
} from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell, { useAccount } from '@/components/AppShell';
import DuplicatePayStopper from '@/components/DuplicatePayStopper';
import ErrorNotice from '@/components/ErrorNotice';
import PoBillMatchCard from '@/components/PoBillMatchCard';
import CurrencyFields from '@/components/CurrencyFields';
import Drawer from '@/components/Drawer';
import Attachments from '@/components/Attachments';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import PaymentForm from '@/components/PaymentForm';
import ReceiptReader, { ReceiptFields } from '@/components/ReceiptReader';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { rpc } from '@/lib/db';
import SavedViews, { Filters } from '@/components/SavedViews';
import BulkBar, { BulkAction, BulkResult, useSelection } from '@/components/BulkBar';
import k from '@/styles/accounting.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';
import BillMatch from '@/components/BillMatch';
import EarlyDiscountTaker from '@/components/EarlyDiscountTaker';
import MissingMonthlyBills from '@/components/MissingMonthlyBills';

const blankLine = { description: '', account_id: '', amount: '', tax_rate_id: '', cost_center_id: '' };
const blankBill = { vendor_id: '', vendor_ref: '', bill_date: '', due_date: '', notes: '', currency: '', exchange_rate: '1', line_items: [blankLine] };

const billBalance = (bill: any) => Number(bill.amount) - Number(bill.amount_paid);

const payable = (bill: any) => bill.status === 'open' || bill.status === 'partial';

// Money going out for each of the last 6 months, oldest first, for the dashboard chart.
const monthlyExpenses = (bills: any[]) => {
  const months: { key: string; label: string }[] = [];
  const now = new Date();
  for (let i = 5; i >= 0; i--) {
    const d = new Date(now.getFullYear(), now.getMonth() - i, 1);
    months.push({ key: `${d.getFullYear()}-${d.getMonth()}`, label: d.toLocaleDateString('en', { month: 'short' }) });
  }
  const totals = new Map(months.map((m) => [m.key, 0]));
  bills.forEach((bill) => {
    if (bill.status === 'draft' || bill.status === 'void' || !bill.bill_date) return;
    const d = new Date(bill.bill_date);
    const key = `${d.getFullYear()}-${d.getMonth()}`;
    if (totals.has(key)) totals.set(key, (totals.get(key) as number) + Number(bill.amount));
  });
  return months.map((m) => ({ label: m.label, value: totals.get(m.key) as number }));
};

// Vendors you owe the most right now, from the bills already on the page
const topVendorsByBalance = (bills: any[]) => {
  const totals = new Map<string, number>();
  bills.filter(payable).forEach((bill) => {
    const name = bill.vendor?.name || 'Unknown vendor';
    totals.set(name, (totals.get(name) || 0) + billBalance(bill));
  });
  return Array.from(totals.entries())
    .map(([name, value]) => ({ name, value }))
    .sort((a, b) => b.value - a.value)
    .slice(0, 5);
};

const sharedCurrency = (rows: any[]) => {
  const codes = new Set(rows.map((row) => row.currency || ''));
  return codes.size === 1 ? Array.from(codes)[0] : null;
};

type Filter = 'all' | 'draft' | 'unpaid' | 'overdue' | 'paid';

const FILTERS: Record<Filter, (bill: any) => boolean> = {
  all: () => true,
  draft: (bill) => bill.status === 'draft',
  unpaid: (bill) => payable(bill),
  overdue: (bill) => isOverdue(bill),
  paid: (bill) => bill.status === 'paid'
};

const BILL_BULK: BulkAction[] = [
  { value: 'approve', label: 'Approve drafts', done: 'Approved' },
  { value: 'void', label: 'Void', danger: true, done: 'Voided', confirm: 'Void {count}? Their ledger entries will be reversed. Drafts and bills with payments are left as they are.' },
  { value: 'delete', label: 'Delete drafts', danger: true, done: 'Deleted', confirm: 'Delete {count}? Only drafts are deleted, and this can’t be undone.' }
];

export default function Bills() {
  return <AppShell><BillsApp /></AppShell>;
}

function BillsApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [bills, setBills] = useState<any[]>([]);
  const [vendors, setVendors] = useState<any[]>([]);
  const [accounts, setAccounts] = useState<any[]>([]);
  const [taxRates, setTaxRates] = useState<any[]>([]);
  const [costCenters, setCostCenters] = useState<any[]>([]);
  const [items, setItems] = useState<any[]>([]);
  const [crediting, setCrediting] = useState<any>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [form, setForm] = useState<any>(null);
  const [paying, setPaying] = useState<any>(null);
  const [openId, setOpenId] = useState('');
  const [filter, setFilter] = useState<Filter>('all');
  const [q, setQ] = useState('');
  const router = useRouter();

  const load = async () => {
    try {
      const [billRows, vendorRows, accountRows, rateRows, centerRows, itemRows] = await Promise.all([
        api.get('/api/accounting/bills'),
        api.get('/api/accounting/vendors'),
        api.get('/api/accounting/accounts'),
        api.get('/api/accounting/tax-rates'),
        api.get('/api/accounting/cost-centers'),
        api.get('/api/inventory/items').catch(() => [])
      ]);
      setBills(billRows);
      setVendors(vendorRows);
      setTaxRates(rateRows);
      setCostCenters(centerRows);
      setItems(itemRows);
      // Inventory only moves with a stock item, so it isn't offered as a plain account
      setAccounts(accountRows.filter((account: any) =>
        ['expense', 'asset'].includes(account.type) && account.is_active && !account.is_cash && !['1200', '1300', '1400', '1590'].includes(account.code)));
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const { busy, run: once } = useSubmit();
  // One action at a time, so a double click cannot repeat it
  const run = (action: () => Promise<unknown>, title?: string, detail?: string) => once(async () => {
    try {
      await action();
      await load();
      if (title) toast.success(title, { detail });
    } catch (err: any) {
      setError(err.message);
      toast.error('That did not work', { detail: err.message });
    }
  });

  const remove = async (bill: any) => {
    if ((await confirmDialog(`Delete ${bill.bill_number}? This can't be undone.`))) {
      setOpenId('');
      run(() => api.delete(`/api/accounting/bills/${bill.id}`), `${bill.bill_number} deleted`, 'The draft is gone for good.');
    }
  };

  const voidBill = async (bill: any) => {
    if ((await confirmDialog(`Void ${bill.bill_number}? Its ledger entry will be reversed.`))) {
      run(() => api.put(`/api/accounting/bills/${bill.id}`, { status: 'void' }), `${bill.bill_number} voided`, 'Its ledger entry was reversed. You no longer owe it.');
    }
  };

  const approve = (bill: any) =>
    run(() => api.put(`/api/accounting/bills/${bill.id}`, { status: 'open' }), `${bill.bill_number} approved`, `${money(bill.amount, bill.currency)} is now ready to pay.`);

  const voidPayment = async (payment: any) => {
    if ((await confirmDialog('Void this payment? Its ledger entry will be reversed.'))) {
      run(() => api.post(`/api/accounting/payments/${payment.id}/void`, {}), 'Payment voided', 'Its ledger entry was reversed and the bill is owed again.');
    }
  };

  const voidCredit = async (credit: any) => {
    if ((await confirmDialog(`Void ${credit.credit_number}? Its ledger entry will be reversed.`))) {
      run(() => api.post(`/api/accounting/vendor-credits/${credit.id}/void`, {}), `${credit.credit_number} voided`, 'Its ledger entry was reversed.');
    }
  };

  const newBill = () => setForm({ ...blankBill, bill_date: today() });
  // From the command palette: a filled-in bill to check, or a filter (?filter=unpaid)
  usePrefill('bill', !loading && canEdit, (fields) => setForm({ ...blankBill, bill_date: today(), ...fields, _prepared: true }));
  useEffect(() => {
    const wanted = router.query.filter;
    if (typeof wanted === 'string' && wanted in FILTERS) setFilter(wanted as Filter);
  }, [router.query.filter]);
  // Links from comments and the bell (?open=<bill id>) open that bill's panel
  useEffect(() => {
    const wanted = router.query.open;
    if (typeof wanted === 'string' && !loading && bills.some((bill) => bill.id === wanted)) setOpenId(wanted);
  }, [router.query.open, loading]);
  const editBill = (bill: any) => setForm({ ...bill, vendor_ref: bill.vendor_ref || '', due_date: bill.due_date || '', notes: bill.notes || '' });
  const fromDrawer = (open: () => void) => () => {
    setOpenId('');
    open();
  };

  const open = bills.find((bill) => bill.id === openId);
  const needle = q.trim().toLowerCase();
  const shown = bills.filter(FILTERS[filter]).filter((bill) => !needle || [bill.bill_number, bill.vendor_ref, bill.vendor?.name].some((v) => String(v || '').toLowerCase().includes(needle)));
  const counts = (Object.keys(FILTERS) as Filter[]).reduce((all, key) => ({ ...all, [key]: bills.filter(FILTERS[key]).length }), {} as Record<Filter, number>);
  const listCurrency = sharedCurrency(shown);
  const selection = useSelection(canEdit ? shown.map(({ id }) => id) : []);
  // A saved view keeps the search and the status pill
  const viewFilters: Filters = { search: q, status: filter };
  const applyView = (view: Filters) => {
    setQ(view.search || '');
    setFilter(view.status && view.status in FILTERS ? view.status as Filter : 'all');
  };
  const runBulk = (action: string) => rpc<BulkResult>('accounting', 'bulk_bills', { p_ids: selection.selected, p_action: action });
  const expenseTrend = monthlyExpenses(bills);
  const topVendors = topVendorsByBalance(bills);
  const payableCurrency = sharedCurrency(bills.filter(payable)) || undefined;
  const billSortValue = (bill: any, key: string): any => {
    if (key === 'bill_number') return bill.bill_number;
    if (key === 'vendor_name') return bill.vendor?.name || '';
    if (key === 'due_date') return bill.due_date || '';
    if (key === 'status') return shownStatus(bill);
    if (key === 'amount') return Number(bill.amount);
    if (key === 'balance') return billBalance(bill);
    return null;
  };
  const { sorted: shownSorted, sort: billSort, toggle: toggleBillSort } = useSort(shown, billSortValue);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Bills" line="What you owe your vendors, and when it is due.">
        <CreateMenu
          label="New bill"
          onClick={newBill}
          items={[
            { label: 'Bill', icon: 'accounting', onClick: newBill },
            { label: 'Purchase order', icon: 'quote', href: '/dashboard/accounting/purchase-orders?new=1' },
            { label: 'Expense', icon: 'money', href: '/dashboard/accounting?create=expense' },
            { label: 'Vendor', icon: 'contact', href: '/dashboard/accounting/vendors?new=1' }
          ]}
        />
      </PageHead>

      {error && <ErrorNotice message={error} onRetry={load} />}

      <DuplicatePayStopper />
      <EarlyDiscountTaker />
      <PoBillMatchCard />
      {account?.tenantId && <MissingMonthlyBills tenant={account.tenantId} />}

      {!loading && bills.length > 0 && (
        <InsightsRow>
          <InsightCard title="Money going out, last 6 months">
            <BarChart data={expenseTrend} tone="warn" format={(v) => money(v, payableCurrency)} />
          </InsightCard>
          <InsightCard title="Vendors you owe the most">
            {topVendors.length ? <RankedList items={topVendors.map((v) => ({ ...v, currency: payableCurrency }))} tone="warn" /> : <div className={k.insightEmpty}>You don't owe anyone right now.</div>}
          </InsightCard>
        </InsightsRow>
      )}

      {!loading && (counts.overdue > 0 || counts.draft > 0) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {counts.overdue > 0 && <li><b>{counts.overdue}</b> {counts.overdue === 1 ? 'bill is' : 'bills are'} overdue. <button type="button" className="link" onClick={() => setFilter('overdue')}>Show them</button></li>}
            {counts.draft > 0 && <li><b>{counts.draft}</b> draft {counts.draft === 1 ? 'bill is' : 'bills are'} waiting for approval and not yet in your books. <button type="button" className="link" onClick={() => setFilter('draft')}>Show drafts</button></li>}
          </ul>
        </div>
      )}

      {!loading && bills.length > 0 && (
        <div className={k.listToolbar}>
          {bills.length > 8 && (
            <label className={k.search}><span className="sr-only">Search bills</span>
              <input type="search" placeholder="Search bill number, vendor or their ref" value={q} onChange={(e) => setQ(e.target.value)} /></label>
          )}
          <SavedViews entity="bill" filters={viewFilters} onApply={applyView} />
        </div>
      )}

      {!loading && bills.length > 0 && (
        <FilterPills<Filter>
          label="Show bills"
          value={filter}
          onChange={setFilter}
          options={[
            { id: 'all', label: 'All', count: counts.all },
            { id: 'draft', label: 'Drafts', count: counts.draft },
            { id: 'unpaid', label: 'To pay', count: counts.unpaid },
            { id: 'overdue', label: 'Overdue', count: counts.overdue },
            { id: 'paid', label: 'Paid', count: counts.paid }
          ]}
        />
      )}

      <BulkBar entity="bill" nouns={['bill', 'bills']} selected={selection.selected} onClear={selection.clear} actions={BILL_BULK}
        run={runBulk} onDone={async (message) => { toast.success('Done', { detail: message }); await load(); }} />

      {loading ? <SkeletonTable rows={6} columns={6} /> : shown.length === 0 ? (
        <div className="card">
          {bills.length === 0 ? (
            <EmptyState
              icon="accounting"
              title="No bills yet"
              line={vendors.length === 0
                ? 'Bills need a vendor. Add one, then snap the bill and we fill in the date and amount.'
                : 'Add a bill when one arrives. Snap it and we fill in the date and amount.'}
              action={canEdit ? (vendors.length === 0 ? { label: 'Add a vendor', href: '/dashboard/accounting/vendors?new=1' } : { label: 'New bill', onClick: newBill }) : undefined}
            />
          ) : needle ? (
            <EmptyState icon="search" title="No bills match" line="Try another search or show all bills." action={{ label: 'Clear filters', onClick: () => { setQ(''); setFilter('all'); } }} />
          ) : filter === 'overdue' || filter === 'unpaid' ? (
            <EmptyState tone="done" icon="paid" title={filter === 'overdue' ? 'No overdue bills' : 'Nothing left to pay'} line="Your vendors are all paid up." secondary={{ label: 'See all bills', onClick: () => setFilter('all') }} />
          ) : (
            <EmptyState icon="accounting" title={filter === 'draft' ? 'No drafts' : 'No paid bills yet'} line={filter === 'draft' ? 'Every bill has been approved.' : 'Bills show up here once you pay them.'} secondary={{ label: 'See all bills', onClick: () => setFilter('all') }} />
          )}
        </div>
      ) : (
        <div className="card table-wrap" aria-live="polite">
          <table className={k.collapse}>
            <thead>
              <tr>
                {canEdit && <th className="pick"><input type="checkbox" aria-label="Select all shown" checked={selection.all} onChange={selection.toggleAll} /></th>}
                <SortTh sortKey="bill_number" sort={billSort} onSort={toggleBillSort}>Bill</SortTh>
                <SortTh sortKey="vendor_name" sort={billSort} onSort={toggleBillSort}>Vendor</SortTh>
                <SortTh sortKey="due_date" sort={billSort} onSort={toggleBillSort}>Due</SortTh>
                <SortTh sortKey="status" sort={billSort} onSort={toggleBillSort}>Status</SortTh>
                <SortTh sortKey="amount" sort={billSort} onSort={toggleBillSort} numeric className={k.lo}>Amount</SortTh>
                <SortTh sortKey="balance" sort={billSort} onSort={toggleBillSort} numeric>Balance</SortTh>
                <th />
              </tr>
            </thead>
            <tbody>
              {shownSorted.map((bill) => (
                <tr key={bill.id} {...rowOpener(() => setOpenId(bill.id))}>
                  {canEdit && <td className="pick"><input type="checkbox" aria-label={`Select ${bill.bill_number}`} checked={selection.has(bill.id)} onChange={() => selection.toggle(bill.id)} /></td>}
                  <td>
                    <button type="button" className={`${styles.rowTitle} always`} onClick={() => setOpenId(bill.id)}>{bill.bill_number}</button>
                    {bill.vendor_ref && <span className={styles.rowSub}>Their ref {bill.vendor_ref}</span>}
                  </td>
                  <td className="wrap">{bill.vendor?.name && <NameWithAvatar name={bill.vendor.name} />}</td>
                  <td>{formatDate(bill.due_date)}</td>
                  <td><StatusPill status={shownStatus(bill)} /></td>
                  <td className={`num ${k.lo}`}><Amount value={bill.amount} currency={bill.currency} /></td>
                  <td className="num">
                    {bill.status === 'void' || bill.status === 'draft'
                      ? null
                      : <Amount value={billBalance(bill)} currency={bill.currency} dim={billBalance(bill) <= 0} strong={isOverdue(bill)} />}
                  </td>
                  <td>
                    <div className="row-actions">
                      {bill.status === 'draft' && <button className="small" disabled={busy} onClick={() => approve(bill)}>Approve</button>}
                      {payable(bill) && <button className="small" onClick={() => setPaying(bill)}>Pay</button>}
                    </div>
                  </td>
                </tr>
              ))}
              {listCurrency !== null && shown.length > 1 && (
                <tr className={styles.totalRow}>
                  <td colSpan={canEdit ? 5 : 4}>Total of {shown.length} bills</td>
                  <td className={`num ${k.lo}`}><Amount value={shown.reduce((sum, bill) => sum + Number(bill.amount), 0)} currency={listCurrency || undefined} strong /></td>
                  <td className="num"><Amount value={shown.filter((bill) => bill.status !== 'void' && bill.status !== 'draft').reduce((sum, bill) => sum + billBalance(bill), 0)} currency={listCurrency || undefined} strong /></td>
                  <td />
                </tr>
              )}
            </tbody>
          </table>
        </div>
      )}

      <Drawer
        open={Boolean(open)}
        title={open?.bill_number}
        subtitle={open?.vendor?.name}
        onClose={() => setOpenId('')}
        footer={open && canEdit && (
          <>
            {open.status === 'draft' && <button className="primary" disabled={busy} onClick={() => approve(open)}>Approve bill</button>}
            {payable(open) && <button className="primary" onClick={fromDrawer(() => setPaying(open))}>Pay bill</button>}
          </>
        )}
      >
        {open && (
          <>
            <DrawerHero
              label={open.status === 'paid' ? 'Paid in full' : open.status === 'draft' ? 'Draft total' : 'Left to pay'}
              value={<Amount value={open.status === 'paid' || open.status === 'draft' ? open.amount : open.status === 'void' ? 0 : billBalance(open)} currency={open.currency} />}
              line={open.status === 'draft'
                ? 'Approve it to add it to what you owe.'
                : open.status === 'void' ? 'This bill was voided.'
                : `${money(open.amount_paid, open.currency)} of ${money(open.amount, open.currency)} paid`}
              pill={<StatusPill status={shownStatus(open)} />}
              paidShare={open.status === 'draft' || open.status === 'void' || !Number(open.amount) ? undefined : Number(open.amount_paid) / Number(open.amount)}
            />
            {open.status !== 'void' && <BillMatch billId={open.id} />}

            <Facts items={[
              ['Vendor', open.vendor?.name],
              ["Vendor's number", open.vendor_ref],
              ['Bill date', formatDate(open.bill_date)],
              ['Due', open.due_date ? formatDate(open.due_date) : <span className="muted">No due date</span>],
              ['Currency', Number(open.exchange_rate) !== 1 ? `${open.currency} at ${Number(open.exchange_rate)}` : null],
              ['Notes', open.notes ? <span style={{ whiteSpace: 'pre-wrap' }}>{open.notes}</span> : null]
            ]} />

            {(open.line_items || []).length > 0 && (
              <DrawerSection title="Lines">
                <table className={styles.mini}>
                  <tbody>
                    {open.line_items.map((line: any, index: number) => (
                      <tr key={index}>
                        <td className="wrap">{line.description || <span className="muted">No description</span>}{line.quantity ? <span className={styles.rowSub}>{Number(line.quantity)} units</span> : null}</td>
                        <td className="num"><Amount value={line.amount} currency={open.currency} /></td>
                      </tr>
                    ))}
                    <tr className="total"><td>Total</td><td className="num"><Amount value={open.amount} currency={open.currency} strong /></td></tr>
                  </tbody>
                </table>
              </DrawerSection>
            )}

            {open.payments.length + open.vendor_credits.length > 0 && (
              <DrawerSection title="Payments and credits">
                <table className={styles.mini}>
                  <tbody>
                    {open.payments.map((payment: any) => (
                      <tr key={payment.id}>
                        <td>
                          {formatDate(payment.payment_date)}
                          <span className={styles.rowSub}>{payment.account?.code} {payment.account?.name}{payment.reference ? ` · ${payment.reference}` : ''}</span>
                        </td>
                        <td className="num"><Amount value={payment.amount} currency={open.currency} dim={Boolean(payment.voided_at)} /></td>
                        <td className="num">
                          {payment.voided_at
                            ? <StatusPill status="void" />
                            : canEdit && <button className="small danger" disabled={busy} onClick={() => voidPayment(payment)}>Void</button>}
                        </td>
                      </tr>
                    ))}
                    {open.vendor_credits.map((credit: any) => (
                      <tr key={credit.id}>
                        <td className="wrap">
                          {formatDate(credit.credit_date)}
                          <span className={styles.rowSub}>{credit.credit_number}: {credit.reason}</span>
                        </td>
                        <td className="num"><Amount value={credit.amount} currency={open.currency} dim={Boolean(credit.voided_at)} /></td>
                        <td className="num">
                          {credit.voided_at
                            ? <StatusPill status="void" />
                            : canEdit && <button className="small danger" disabled={busy} onClick={() => voidCredit(credit)}>Void</button>}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </DrawerSection>
            )}

            <Attachments recordType="bill" recordId={open.id} />

            {canEdit && open.status !== 'void' && (
              <DrawerActions>
                {payable(open) && <button onClick={fromDrawer(() => setCrediting(open))}>Vendor credit</button>}
                <button onClick={fromDrawer(() => editBill(open))}>Edit</button>
                {open.status === 'draft' && <button className="danger" disabled={busy} onClick={() => remove(open)}>Delete draft</button>}
                {open.status === 'open' && <button className="danger" disabled={busy} onClick={() => voidBill(open)}>Void</button>}
              </DrawerActions>
            )}
          </>
        )}
      </Drawer>

      {form && <BillForm initial={form} vendors={vendors} accounts={accounts} items={items} taxRates={taxRates} costCenters={costCenters} onClose={() => setForm(null)} onSaved={load} />}
      {paying && (
        <PaymentForm
          target={{ bill_id: paying.id }}
          label={paying.bill_number}
          balance={billBalance(paying)}
          currency={paying.currency}
          onClose={() => setPaying(null)}
          onSaved={load}
        />
      )}
      {crediting && <VendorCreditForm bill={crediting} accounts={accounts} onClose={() => setCrediting(null)} onSaved={load} />}
    </div>
  );
}

function VendorCreditForm({ bill, accounts, onClose, onSaved }: { bill: any; accounts: any[]; onClose: () => void; onSaved: () => void }) {
  const balance = billBalance(bill);
  const [form, setForm] = useState({ amount: balance.toFixed(2), credit_date: today(), account_id: bill.line_items[0]?.account_id || '', reason: '' });
  const [error, setError] = useState('');
  const set = (field: string, value: string) => setForm({ ...form, [field]: value });

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await api.post('/api/accounting/vendor-credits', { bill_id: bill.id, ...form });
        toast.success('Vendor credit saved', { detail: `${money(form.amount, bill.currency)} taken off ${bill.bill_number}.` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Vendor credit for ${bill.bill_number}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">Balance {money(balance, bill.currency)}</p>
        <div className="form-grid">
          <label>Amount<input required type="number" min="0.01" step="0.01" max={balance} value={form.amount} onChange={(e) => set('amount', e.target.value)} /></label>
          <label>Date<input required type="date" value={form.credit_date} onChange={(e) => set('credit_date', e.target.value)} /></label>
          <label>Take off account
            <select required value={form.account_id} onChange={(e) => set('account_id', e.target.value)}>
              <option value="">Choose an account</option>
              {accounts.map((account) => <option key={account.id} value={account.id}>{account.code} {account.name}</option>)}
            </select>
          </label>
        </div>
        <label style={{ marginTop: 12 }}>Reason<textarea required rows={2} value={form.reason} onChange={(e) => set('reason', e.target.value)} /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button disabled={busy} className="primary">Save credit</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function BillForm({ initial, vendors, accounts, items, taxRates, costCenters, onClose, onSaved }: { initial: any; vendors: any[]; accounts: any[]; items: any[]; taxRates: any[]; costCenters: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState<any>(initial);
  const [error, setError] = useState('');
  const set = (field: string, value: unknown) => setForm({ ...form, [field]: value });
  const posted = form.id && form.status !== 'draft';

  const setLine = (index: number, field: string, value: string) =>
    set('line_items', form.line_items.map((line: any, i: number) => (i === index ? { ...line, [field]: value } : line)));

  // One choice covers both: a stock item (posted to Inventory) or an account
  const lineTarget = (line: any) => (line.item_id ? `item:${line.item_id}` : line.account_id);
  const setTarget = (index: number, value: string) =>
    set('line_items', form.line_items.map((line: any, i: number) => {
      if (i !== index) return line;
      if (value.startsWith('item:')) {
        const item = items.find(({ id }) => id === value.slice(5));
        return { ...line, item_id: value.slice(5), account_id: '', quantity: line.quantity || '1', description: line.description || item?.name || '' };
      }
      return { ...line, item_id: '', quantity: '', account_id: value };
    }));

  // A read receipt fills the date, a vendor with the same name, and a single empty line before tax
  const fromReceipt = (read: ReceiptFields) =>
    setForm((current: any) => {
      const name = (read.vendor || '').toLowerCase();
      const vendor = name && vendors.find((row) => row.is_active && row.name.length >= 3 && (row.name.toLowerCase().includes(name) || name.includes(row.name.toLowerCase())));
      const [line, ...rest] = current.line_items;
      const net = read.total !== null ? Math.max(0, Math.round((read.total - (read.tax || 0)) * 100) / 100) : null;
      return {
        ...current,
        bill_date: read.date || current.bill_date,
        vendor_id: current.vendor_id || vendor?.id || '',
        line_items: !rest.length && !line.amount && net ? [{ ...line, amount: String(net), description: line.description || read.vendor || '' }] : current.line_items
      };
    });

  const subtotal = form.line_items.reduce((sum: number, line: any) => sum + Number(line.amount || 0), 0);
  const tax = form.line_items.reduce((sum: number, line: any) => {
    const rate = taxRates.find(({ id }) => id === line.tax_rate_id);
    return sum + Math.round(Number(line.amount || 0) * Number(rate?.rate || 0)) / 100;
  }, 0);

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      const { vendor_id, vendor_ref, bill_date, due_date, notes, line_items, currency, exchange_rate } = form;
      const body = { vendor_id, vendor_ref, bill_date, due_date, notes, line_items, currency, exchange_rate };
      try {
        if (form.id) await api.put(`/api/accounting/bills/${form.id}`, body);
        else await api.post('/api/accounting/bills', body);
        const vendor = vendors.find(({ id }) => id === vendor_id)?.name;
        if (form.id) toast.success('Bill saved', { detail: `${form.bill_number} is up to date.` });
        else toast.success('Draft bill added', { detail: `${money(subtotal + tax, currency || undefined)} from ${vendor || 'your vendor'}. Approve it when you are ready to pay.` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={form.id ? `Edit ${form.bill_number}` : 'New bill'} onClose={onClose}>
      <form onSubmit={submit}>
        <PreparedNote show={Boolean(form._prepared)} note={form._notes?.join(' ')} />
        {!form.id && <ReceiptReader onRead={fromReceipt} />}
        <div className="form-grid">
          <label>Vendor
            <select required disabled={posted} value={form.vendor_id} onChange={(e) => set('vendor_id', e.target.value)}>
              <option value="">Choose a vendor</option>
              {vendors.filter((vendor) => vendor.is_active || vendor.id === form.vendor_id).map((vendor) => (
                <option key={vendor.id} value={vendor.id}>{vendor.name}</option>
              ))}
            </select>
          </label>
          <label>Vendor's bill number<input value={form.vendor_ref} onChange={(e) => set('vendor_ref', e.target.value)} /></label>
          <label>Bill date<input required type="date" value={form.bill_date} onChange={(e) => set('bill_date', e.target.value)} /></label>
          <label>Due date<input type="date" value={form.due_date} onChange={(e) => set('due_date', e.target.value)} /></label>
          <CurrencyFields
            currency={form.currency}
            rate={form.exchange_rate}
            locked={Boolean(form.id) && Number(form.amount_paid) > 0}
            onChange={(currency, exchange_rate) => setForm((current: any) => ({ ...current, currency, exchange_rate }))}
          />
        </div>
        <div className="lines">
          {form.line_items.map((line: any, index: number) => (
            <div className="bill-line" key={index}>
              <input aria-label="Description" placeholder="Description" value={line.description || ''} onChange={(e) => setLine(index, 'description', e.target.value)} />
              <select required aria-label="Account or stock item" value={lineTarget(line)} onChange={(e) => setTarget(index, e.target.value)}>
                <option value="">Choose an account or item</option>
                {items.length > 0 && (
                  <optgroup label="Stock items (to Inventory)">
                    {items.map((item) => <option key={item.id} value={`item:${item.id}`}>{item.sku} {item.name}</option>)}
                  </optgroup>
                )}
                <optgroup label="Accounts">
                  {accounts.map((account) => <option key={account.id} value={account.id}>{account.code} {account.name}</option>)}
                </optgroup>
              </select>
              {line.item_id
                ? <input required aria-label="Quantity" placeholder="Qty" type="number" min="1" step="1" value={line.quantity} onChange={(e) => setLine(index, 'quantity', e.target.value)} />
                : <span />}
              <input required aria-label="Amount" placeholder="Amount" type="number" min="0.01" step="0.01" value={line.amount} onChange={(e) => setLine(index, 'amount', e.target.value)} />
              <select aria-label="Tax" value={line.tax_rate_id || ''} onChange={(e) => setLine(index, 'tax_rate_id', e.target.value)}>
                <option value="">No tax</option>
                {taxRates.filter((rate) => rate.is_active || rate.id === line.tax_rate_id).map((rate) => (
                  <option key={rate.id} value={rate.id}>{rate.name}</option>
                ))}
              </select>
              <select aria-label="Cost center" value={line.cost_center_id || ''} onChange={(e) => setLine(index, 'cost_center_id', e.target.value)}>
                <option value="">No center</option>
                {costCenters.filter((center) => center.is_active || center.id === line.cost_center_id).map((center) => (
                  <option key={center.id} value={center.id}>{center.code}</option>
                ))}
              </select>
              <button type="button" aria-label="Remove line" disabled={form.line_items.length === 1} onClick={() => set('line_items', form.line_items.filter((_: any, i: number) => i !== index))}>×</button>
            </div>
          ))}
        </div>
        <button type="button" onClick={() => set('line_items', [...form.line_items, blankLine])}>Add line</button>
        <div className="document-totals" style={{ margin: '12px 0 12px auto' }}>
          <div><span className="muted">Subtotal</span><Amount value={subtotal} currency={form.currency || undefined} /></div>
          <div><span className="muted">Tax</span><Amount value={tax} currency={form.currency || undefined} /></div>
          <div className="due"><span>Total</span><Amount value={subtotal + tax} currency={form.currency || undefined} strong /></div>
        </div>
        <label>Notes<textarea rows={2} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button disabled={busy} className="primary">Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
