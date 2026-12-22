import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, ListFilter, Pill, Stat, Tabs, day, hasText, money, todayIso } from '@/components/GovKit';
import DepositTracker from '@/components/DepositTracker';
import CustomerOverpayments from '@/components/CustomerOverpayments';
import Modal from '@/components/Modal';
import UnappliedCash from '@/components/UnappliedCash';
import UnusedCreditNotes from '@/components/UnusedCreditNotes';
import { SkeletonStats, SkeletonTable, SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';
import LateInterestGaps from '@/components/LateInterestGaps';

// Receive one customer payment across many invoices, keep what is left as credit on account,
// spend that credit later, and charge late fees on overdue invoices (migration 871).

export default function ReceivePayment() {
  return <AppShell><ReceivePaymentApp /></AppShell>;
}

type Customer = { id: string; name: string; open: number; overdue: number; invoices: number; credit: number };
type Option = { id: string; code: string; name: string };
type FeedLine = { id: string; date: string; amount: number; description: string; counterparty: string | null; reference: string | null; account: string };
type ReceiptInvoice = { payment_id: string; invoice_id: string; number: string; amount: number; voided: boolean };
type Receipt = {
  id: string; number: string; kind: 'receipt' | 'credit' | 'refund'; date: string; amount: number; tax_amount: number;
  customer_id: string; customer: string; reference: string | null; reason: string | null; account: string | null;
  voided: boolean; from_bank_feed: boolean; applied: number; invoices: ReceiptInvoice[]; credit_left: number;
};
type Settings = {
  fee_enabled: boolean; fee_fixed: number; fee_annual_rate: number; fee_grace_days: number; fee_cap: number | null; fee_min_balance: number;
  fee_mode: 'suggest' | 'auto'; fee_method: 'invoice' | 'add_line'; fee_due_days: number; fee_last_run: string | null; fee_last_error: string | null;
};
type Charge = {
  id: string; invoice_id: string; number: string; customer: string; period: string; as_of: string; days_overdue: number; balance: number;
  currency: string; fixed_part: number; interest_part: number; amount: number; interest_from: string | null; interest_to: string | null;
  status: 'suggested' | 'charged' | 'dismissed'; note: string | null; fee_method: string | null; fee_invoice_id: string | null;
  fee_number: string | null; fee_voided: boolean | null;
};
type Preview = {
  invoice_id: string; number: string; customer: string; currency: string; due: string; days_overdue: number; balance: number;
  fixed_part: number; interest_part: number; amount: number; interest_from: string | null; interest_to: string | null; charged_before: number; done_this_month: boolean;
};
type Data = {
  currency: string; can_manage: boolean; credit_account: { code: string; name: string } | null;
  customers: Customer[]; cash_accounts: Option[]; receipts: Receipt[]; feed_lines: FeedLine[]; settings: Settings | null; charges: Charge[];
  stats: { open: number; overdue: number; received_30d: number; fees_suggested: number; fees_charged_12m: number };
};
type OpenInvoice = { id: string; number: string; date: string; due: string; total: number; balance: number; days_overdue: number; on_hold: boolean; is_fee: boolean };
type CustomerDetail = {
  credit: number; invoices: OpenInvoice[]; other_currency: number; paid_invoices: { id: string; number: string; total: number }[];
  applications: { payment_id: string; invoice_id: string; number: string; date: string; amount: number; receipt: string | null }[];
};
type Tab = 'receive' | 'credit' | 'receipts' | 'fees';

const TITLE = 'Receive payment';
const LINE = 'Record one payment from a customer across several invoices. It pays the oldest first unless you split it by hand, and anything left over is kept as credit on account for later invoices.';
const r2 = (n: number) => Math.round(n * 100) / 100;
const KIND: Record<Receipt['kind'], string> = { receipt: 'Payment', credit: 'Credit note on account', refund: 'Refund of credit' };

// Oldest first over invoices that are not on hold, the same rule the server uses
function autoAllocate(invoices: OpenInvoice[], amount: number) {
  let left = r2(amount);
  const out: Record<string, string> = {};
  for (const inv of invoices) {
    if (left <= 0) break;
    if (inv.on_hold) continue;
    const take = r2(Math.min(left, Number(inv.balance)));
    if (take > 0) { out[inv.id] = String(take); left = r2(left - take); }
  }
  return out;
}

function ReceivePaymentApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('receive');
  const [version, setVersion] = useState(0);

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('accounting', 'ar_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  const reload = () => { load(); setVersion((v) => v + 1); };

  useEffect(() => {
    const t = router.query.tab;
    if (t === 'credit' || t === 'receipts' || t === 'fees' || t === 'receive') setTab(t);
  }, [router.query.tab]);

  // ?customer=<id> (from an invoice page) picks that customer in Receive and Credit
  const preset = typeof router.query.customer === 'string' && data?.customers.some((c) => c.id === router.query.customer) ? router.query.customer : '';

  const head = <PageHead title={TITLE} line={LINE} />;
  if (error && !data) return <div className="stack"><AccountingNav />{head}<ErrorNotice title="Receivables didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><AccountingNav />{head}<div role="status" aria-label="Loading receivables" className="stack"><SkeletonStats count={4} /><SkeletonTable rows={5} columns={5} /></div></div>;

  const cur = data.currency;
  const creditTotal = data.customers.reduce((a, c) => a + Number(c.credit), 0);
  const withCredit = data.customers.filter((c) => Number(c.credit) > 0).length;
  const toReview = data.charges.filter((c) => c.status === 'suggested').length;

  return (
    <div className="stack">
      <AccountingNav />
      {head}

      <div className="stats">
        <Stat label="Owed by customers" value={money(data.stats.open, cur)} note={`${money(data.stats.received_30d, cur)} received here in the last 30 days`} />
        <Stat label="Overdue" value={money(data.stats.overdue, cur)} tone={Number(data.stats.overdue) > 0 ? 'warn' : undefined} note="Past the due date" />
        <Stat label="Credit on account" value={money(creditTotal, cur)} note={withCredit ? `${withCredit} ${withCredit === 1 ? 'customer has' : 'customers have'} credit to use` : 'No unused credit'} />
        <Stat label="Late charges to review" value={money(data.stats.fees_suggested, cur)} tone={toReview ? 'warn' : undefined}
          note={data.settings?.fee_enabled ? `${toReview} suggested, ${money(data.stats.fees_charged_12m, cur)} charged in 12 months` : 'Late fees are off'} />
      </div>

      {account?.isManager && account.tenantId && <DepositTracker tenant={account.tenantId} />}
      {account?.tenantId && <UnappliedCash key={`u-${version}`} tenant={account.tenantId} />}
      {account?.tenantId && <UnusedCreditNotes key={`ucn-${version}`} tenant={account.tenantId} />}
      {account?.tenantId && <LateInterestGaps tenant={account.tenantId} />}

      <Tabs<Tab> value={tab} onChange={setTab} options={[
        { id: 'receive', label: 'Receive a payment' },
        { id: 'credit', label: `Credit on account${withCredit ? ` (${withCredit})` : ''}` },
        { id: 'receipts', label: 'History' },
        { id: 'fees', label: `Late fees${toReview ? ` (${toReview})` : ''}` }
      ]} />

      {tab === 'receive' && <ReceiveTab key={`r-${version}-${preset}`} data={data} canEdit={canEdit} onDone={reload} preset={preset} />}
      {tab === 'credit' && account?.tenantId && <CustomerOverpayments key={`o-${version}`} tenant={account.tenantId} />}
      {tab === 'credit' && <CreditTab key={`c-${version}-${preset}`} data={data} canEdit={canEdit} onDone={reload} preset={preset} />}
      {tab === 'receipts' && <ReceiptsTab data={data} canEdit={canEdit} onDone={reload} />}
      {tab === 'fees' && <FeesTab key={`f-${version}`} data={data} onDone={reload} />}
    </div>
  );
}

function useCustomer(customerId: string, version = 0) {
  const [detail, setDetail] = useState<CustomerDetail | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    setDetail(null);
    setError('');
    if (!customerId) return;
    let live = true;
    rpc<CustomerDetail>('accounting', 'ar_customer', { p_customer: customerId })
      .then((d) => live && setDetail(d))
      .catch((err: any) => live && setError(err.message));
    return () => { live = false; };
  }, [customerId, version]);
  return { detail, error };
}

function customerLabel(c: Customer, cur: string) {
  const parts = [c.name];
  if (Number(c.open) > 0) parts.push(`${money(c.open, cur)} owed`);
  if (Number(c.credit) > 0) parts.push(`${money(c.credit, cur)} credit`);
  return parts.join(', ');
}

// The invoice list with an amount box per invoice
function AllocationTable({ invoices, values, onChange, currency, disabled }: {
  invoices: OpenInvoice[]; values: Record<string, string>; onChange: (id: string, v: string) => void; currency: string; disabled?: boolean;
}) {
  return (
    <div className="table-wrap">
      <table>
        <thead><tr><th>Invoice</th><th>Due</th><th className="num">Owed</th><th className="num">Pay</th></tr></thead>
        <tbody>
          {invoices.map((inv) => (
            <tr key={inv.id}>
              <td className="wrap">
                <Link href={`/dashboard/accounting/invoice/${inv.id}`}>{inv.number}</Link>
                {inv.on_hold && <div><Pill tone="warn">On hold, in dispute</Pill></div>}
                {inv.is_fee && <div className="muted small">Late charges</div>}
              </td>
              <td>{day(inv.due)}{inv.days_overdue > 0 && <div className={`small ${g.bad}`}>{inv.days_overdue} days late</div>}</td>
              <td className="num">{money(inv.balance, currency)}</td>
              <td className="num">
                <input type="number" min="0" step="0.01" max={inv.balance} inputMode="decimal" aria-label={`Amount for ${inv.number}`}
                  style={{ maxWidth: 120 }} disabled={disabled} value={values[inv.id] || ''} placeholder="0.00"
                  onChange={(e) => onChange(inv.id, e.target.value)} />
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function ReceiveTab({ data, canEdit, onDone, preset = '' }: { data: Data; canEdit: boolean; onDone: () => void; preset?: string }) {
  const cur = data.currency;
  const [form, setForm] = useState({ feed: '', customer_id: preset, account_id: data.cash_accounts[0]?.id || '', date: todayIso(), amount: '', reference: '' });
  const [mode, setMode] = useState<'auto' | 'manual'>('auto');
  const [values, setValues] = useState<Record<string, string>>({});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const { detail, error: loadError } = useCustomer(form.customer_id);
  const feed = data.feed_lines.find((f) => f.id === form.feed) || null;
  const amount = feed ? Number(feed.amount) : Number(form.amount || 0);
  const invoices = detail?.invoices || [];

  // Oldest first keeps the boxes in step with the amount
  useEffect(() => { if (mode === 'auto') setValues(autoAllocate(invoices, amount)); }, [mode, amount, detail]); // eslint-disable-line react-hooks/exhaustive-deps

  const allocated = r2(Object.values(values).reduce((a, v) => a + Number(v || 0), 0));
  const leftOver = r2(amount - allocated);
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const pickFeed = (id: string) => {
    const line = data.feed_lines.find((f) => f.id === id);
    setForm((now) => ({ ...now, feed: id, amount: line ? String(line.amount) : now.amount, date: line ? line.date : now.date,
      reference: line ? (line.reference || line.description) : now.reference }));
  };

  if (!canEdit) return <Card title="Receive a payment"><p className="muted">Your role can view receivables but not record payments.</p></Card>;
  if (data.customers.length === 0) return <Card title="Receive a payment"><EmptyState icon="inbox" title="No customers yet" line="Add a customer and send them an invoice first." /></Card>;
  if (data.cash_accounts.length === 0 && !feed) return <Card title="Receive a payment"><EmptyState icon="inbox" title="No bank or cash account" line="Mark an account as cash or bank under Accounting, Chart of accounts first." /></Card>;

  const submit = (e: FormEvent) => {
    e.preventDefault();
    setError('');
    if (!form.customer_id) { setError('Choose a customer'); return; }
    if (!(amount > 0)) { setError('Enter the amount received'); return; }
    if (leftOver < 0) { setError(`The invoices add up to ${money(allocated, cur)}, more than the ${money(amount, cur)} received`); return; }
    const allocations = mode === 'manual'
      ? Object.entries(values).filter(([, v]) => Number(v) > 0).map(([invoice_id, v]) => ({ invoice_id, amount: Number(v) }))
      : null;
    run(async () => {
      try {
        const res = feed
          ? await rpc<Receipt>('accounting', 'ar_match_feed_line', { p_txn: feed.id, p_data: { customer_id: form.customer_id, allocations } })
          : await rpc<Receipt>('accounting', 'ar_receive_payment', { p_data: { ...form, amount, allocations } });
        const kept = r2(Number(res.amount) - Number(res.applied));
        toast.success(`${res.number} recorded`, {
          detail: `${money(res.applied, cur)} paid on ${res.invoices.length} ${res.invoices.length === 1 ? 'invoice' : 'invoices'}${kept > 0 ? `, ${money(kept, cur)} kept as credit on account` : ''}.`
        });
        setForm((now) => ({ ...now, feed: '', amount: '', reference: '' }));
        setValues({});
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Card title="Receive a payment">
      <form onSubmit={submit} className={g.fields}>
        {data.feed_lines.length > 0 && (
          <label>From a bank feed line (optional)
            <select value={form.feed} onChange={(e) => pickFeed(e.target.value)}>
              <option value="">Entered by hand</option>
              {data.feed_lines.map((f) => <option key={f.id} value={f.id}>{day(f.date)}, {money(f.amount, cur)}, {f.counterparty || f.description} ({f.account})</option>)}
            </select>
            <span className="muted small">The bank line is matched to this payment, even when it pays several invoices.</span>
          </label>
        )}
        <div className="form-grid">
          <label>Customer
            <select required value={form.customer_id} onChange={(e) => { set('customer_id', e.target.value); setValues({}); }}>
              <option value="">Choose a customer</option>
              {data.customers.map((c) => <option key={c.id} value={c.id}>{customerLabel(c, cur)}</option>)}
            </select>
          </label>
          <label>Amount received ({cur})
            <input required type="number" min="0.01" step="0.01" inputMode="decimal" disabled={!!feed} value={feed ? String(feed.amount) : form.amount} onChange={(e) => set('amount', e.target.value)} />
          </label>
          <label>Date<input required type="date" disabled={!!feed} max={todayIso()} value={form.date} onChange={(e) => set('date', e.target.value)} /></label>
          <label>Paid into
            {feed ? <input disabled value={feed.account} /> : (
              <select required value={form.account_id} onChange={(e) => set('account_id', e.target.value)}>
                {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
              </select>
            )}
          </label>
        </div>
        {!feed && <label>Reference<input maxLength={200} value={form.reference} onChange={(e) => set('reference', e.target.value)} placeholder="Bank transfer ref, cheque number" /></label>}

        {form.customer_id && (loadError ? <ErrorNotice message={loadError} /> : !detail ? <div role="status" aria-label="Loading invoices"><SkeletonText lines={3} /></div> : (
          <div className={g.section}>
            <h4>
              <span>Invoices</span>
              <span className="row-actions">
                <button type="button" className={`small ${mode === 'auto' ? 'primary' : ''}`} onClick={() => setMode('auto')}>Oldest first</button>
                <button type="button" className={`small ${mode === 'manual' ? 'primary' : ''}`} onClick={() => setMode('manual')}>Split by hand</button>
              </span>
            </h4>
            {invoices.length === 0
              ? <p className="muted">No open invoices for this customer. The whole amount will be kept as credit on account.</p>
              : <AllocationTable invoices={invoices} values={values} currency={cur} disabled={mode === 'auto'}
                  onChange={(id, v) => setValues((now) => ({ ...now, [id]: v }))} />}
            {detail.other_currency > 0 && <p className="muted small">{detail.other_currency} open {detail.other_currency === 1 ? 'invoice is' : 'invoices are'} in another currency. Record those on the invoice itself.</p>}
            {Number(detail.credit) > 0 && <p className="notice">This customer already has {money(detail.credit, cur)} on account. Use the Credit on account tab to apply it.</p>}
            <dl className={g.kv}>
              <div><dt>Received</dt><dd>{money(amount, cur)}</dd></div>
              <div><dt>Paid on invoices</dt><dd>{money(allocated, cur)}</dd></div>
              <div><dt>{leftOver < 0 ? 'Over by' : 'Kept as credit on account'}</dt><dd className={leftOver < 0 ? g.bad : ''}>{money(Math.abs(leftOver), cur)}</dd></div>
            </dl>
          </div>
        ))}

        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button className="primary" disabled={busy || !form.customer_id}>{feed ? 'Match bank line' : 'Record payment'}</button></div>
      </form>
    </Card>
  );
}

function CreditTab({ data, canEdit, onDone, preset = '' }: { data: Data; canEdit: boolean; onDone: () => void; preset?: string }) {
  const cur = data.currency;
  const first = data.customers.find((c) => Number(c.credit) > 0);
  const [customerId, setCustomerId] = useState(preset || first?.id || '');
  const [version, setVersion] = useState(0);
  const { detail, error } = useCustomer(customerId, version);
  const [values, setValues] = useState<Record<string, string>>({});
  const [mode, setMode] = useState<'auto' | 'manual'>('auto');
  const [modal, setModal] = useState<'credit' | 'refund' | null>(null);
  const { busy, run } = useSubmit();
  const credit = Number(detail?.credit || 0);
  const invoices = detail?.invoices || [];
  useEffect(() => { if (mode === 'auto') setValues(autoAllocate(invoices, credit)); }, [mode, detail]); // eslint-disable-line react-hooks/exhaustive-deps
  const allocated = r2(Object.values(values).reduce((a, v) => a + Number(v || 0), 0));
  const changed = () => { setVersion((v) => v + 1); onDone(); };
  const customer = data.customers.find((c) => c.id === customerId);

  const apply = () => run(async () => {
    try {
      const allocations = mode === 'manual' ? Object.entries(values).filter(([, v]) => Number(v) > 0).map(([invoice_id, v]) => ({ invoice_id, amount: Number(v) })) : null;
      const res = await rpc<{ applied: number; invoices: number; credit_left: number }>('accounting', 'ar_apply_credit', { p_data: { customer_id: customerId, allocations } });
      toast.success(`${money(res.applied, cur)} of credit applied`, { detail: `${res.invoices} ${res.invoices === 1 ? 'invoice' : 'invoices'}, ${money(res.credit_left, cur)} still on account.` });
      changed();
    } catch (err: any) { toast.error('Couldn’t apply the credit', { detail: err.message }); }
  });
  const undo = async (paymentId: string, number: string) => {
    if (typeof window !== 'undefined' && !(await confirmDialog(`Take the credit back off ${number}? The invoice is owed again and the amount returns to credit on account.`))) return;
    run(async () => {
      try { await rpc('accounting', 'ar_unapply', { p_payment: paymentId }); toast.success('Credit returned to account'); changed(); }
      catch (err: any) { toast.error('Couldn’t undo it', { detail: err.message }); }
    });
  };

  return (
    <Card title="Credit on account" aside={data.credit_account ? <span className="muted small">Held in {data.credit_account.code} {data.credit_account.name}</span> : undefined}>
      <div className={g.fields}>
        <label>Customer
          <select value={customerId} onChange={(e) => { setCustomerId(e.target.value); setValues({}); }}>
            <option value="">Choose a customer</option>
            {data.customers.map((c) => <option key={c.id} value={c.id}>{customerLabel(c, cur)}</option>)}
          </select>
        </label>
        {customerId && (error ? <ErrorNotice message={error} /> : !detail ? <div role="status" aria-label="Loading credit"><SkeletonText lines={3} /></div> : (
          <>
            <dl className={g.kv}><div><dt>Credit available</dt><dd>{money(credit, cur)}</dd></div></dl>
            {canEdit && (
              <div className="row-actions">
                <button type="button" onClick={() => setModal('credit')}>Credit note on account</button>
                <button type="button" disabled={credit <= 0 || data.cash_accounts.length === 0} onClick={() => setModal('refund')}>Refund credit</button>
              </div>
            )}
            {credit > 0 && (
              <div className={g.section}>
                <h4>
                  <span>Apply to invoices</span>
                  <span className="row-actions">
                    <button type="button" className={`small ${mode === 'auto' ? 'primary' : ''}`} onClick={() => setMode('auto')}>Oldest first</button>
                    <button type="button" className={`small ${mode === 'manual' ? 'primary' : ''}`} onClick={() => setMode('manual')}>Choose amounts</button>
                  </span>
                </h4>
                {invoices.length === 0 ? <p className="muted">No open invoices. The credit stays on account until the next one.</p> : (
                  <>
                    <AllocationTable invoices={invoices} values={values} currency={cur} disabled={mode === 'auto'} onChange={(id, v) => setValues((now) => ({ ...now, [id]: v }))} />
                    <p className={`small ${allocated > credit ? g.bad : 'muted'}`}>{money(allocated, cur)} of {money(credit, cur)} chosen.</p>
                    {canEdit && <div><button className="primary" disabled={busy || allocated <= 0 || allocated > credit} onClick={apply}>Apply credit</button></div>}
                  </>
                )}
              </div>
            )}
            {detail.applications.length > 0 && (
              <div className={g.section}>
                <h4>Credit applied to invoices</h4>
                <ul className={g.list}>
                  {detail.applications.slice(0, 30).map((a) => (
                    <li key={a.payment_id}>
                      <span className={g.grow}><Link href={`/dashboard/accounting/invoice/${a.invoice_id}`}>{a.number}</Link>
                        <span className="muted small">{day(a.date)}{a.receipt ? `, from ${a.receipt}` : ''}</span></span>
                      <span>{money(a.amount, cur)}</span>
                      {canEdit && <button className="small" disabled={busy} onClick={() => undo(a.payment_id, a.number)}>Undo</button>}
                    </li>
                  ))}
                </ul>
              </div>
            )}
          </>
        ))}
      </div>
      {modal === 'credit' && customer && detail && <CreditNoteForm customer={customer} detail={detail} currency={cur} onClose={() => setModal(null)} onDone={() => { setModal(null); changed(); }} />}
      {modal === 'refund' && customer && <RefundForm customer={customer} credit={credit} accounts={data.cash_accounts} currency={cur} onClose={() => setModal(null)} onDone={() => { setModal(null); changed(); }} />}
    </Card>
  );
}

function CreditNoteForm({ customer, detail, currency, onClose, onDone }: { customer: Customer; detail: CustomerDetail; currency: string; onClose: () => void; onDone: () => void }) {
  const [form, setForm] = useState({ amount: '', date: todayIso(), reason: '', invoice_id: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const res = await rpc<Receipt>('accounting', 'ar_credit_note', { p_data: form });
        toast.success(`Credit note ${res.number} raised`, { detail: `${customer.name} now has ${money(res.credit_left, currency)} on account.` });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Credit note on account for ${customer.name}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <p className="muted">The credit is not tied to one invoice's balance. It sits on account and can be applied to any open or later invoice. To reduce one invoice, raise the credit note on the invoice instead.</p>
        <div className="form-grid">
          <label>Amount ({currency})<input required type="number" min="0.01" step="0.01" value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} /></label>
          <label>Date<input required type="date" value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} /></label>
        </div>
        <label>For invoice (optional)
          <select value={form.invoice_id} onChange={(e) => setForm({ ...form, invoice_id: e.target.value })}>
            <option value="">Not for a particular invoice</option>
            {detail.paid_invoices.map((i) => <option key={i.id} value={i.id}>{i.number}, {money(i.total, currency)}</option>)}
          </select>
          <span className="muted small">When the invoice carried tax, the same share of tax is credited.</span>
        </label>
        <label>Reason<textarea required maxLength={1000} value={form.reason} onChange={(e) => setForm({ ...form, reason: e.target.value })} placeholder="Two cases returned after the invoice was paid" /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Raise credit note</button></div>
      </form>
    </Modal>
  );
}

function RefundForm({ customer, credit, accounts, currency, onClose, onDone }: { customer: Customer; credit: number; accounts: Option[]; currency: string; onClose: () => void; onDone: () => void }) {
  const [form, setForm] = useState({ amount: String(credit), date: todayIso(), account_id: accounts[0]?.id || '', reference: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const res = await rpc<Receipt>('accounting', 'ar_refund_credit', { p_data: { ...form, customer_id: customer.id } });
        toast.success(`Refund ${res.number} recorded`, { detail: `${money(res.credit_left, currency)} left on account.` });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Refund credit to ${customer.name}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <p className="muted">Records money paid back to the customer out of their credit on account. {money(credit, currency)} is available.</p>
        <div className="form-grid">
          <label>Amount ({currency})<input required type="number" min="0.01" max={credit} step="0.01" value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} /></label>
          <label>Date<input required type="date" value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} /></label>
          <label>Paid from
            <select required value={form.account_id} onChange={(e) => setForm({ ...form, account_id: e.target.value })}>
              {accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
            </select>
          </label>
          <label>Reference<input maxLength={200} value={form.reference} onChange={(e) => setForm({ ...form, reference: e.target.value })} /></label>
        </div>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Record refund</button></div>
      </form>
    </Modal>
  );
}

function ReceiptsTab({ data, canEdit, onDone }: { data: Data; canEdit: boolean; onDone: () => void }) {
  const cur = data.currency;
  const [q, setQ] = useState('');
  const [view, setView] = useState<'live' | 'voided' | 'all'>('live');
  const [openId, setOpenId] = useState<string | null>(null);
  const { busy, run } = useSubmit();
  const matching = data.receipts.filter((r) => hasText(q, r.number, r.customer, r.reference, r.reason, r.account, ...r.invoices.map((i) => i.number)));
  const inView = (r: Receipt, v: typeof view) => v === 'all' || (v === 'voided' ? r.voided : !r.voided);
  const shown = matching.filter((r) => inView(r, view));
  const count = (v: typeof view) => matching.filter((r) => inView(r, v)).length;

  const voidIt = async (r: Receipt) => {
    if (typeof window !== 'undefined' && !(await confirmDialog(`Void ${r.number}? Its journal entries are reversed${r.kind === 'receipt' ? ' and the invoices it paid are owed again' : ''}. The record stays in the history.`))) return;
    run(async () => {
      try { await rpc('accounting', 'ar_void', { p_id: r.id }); toast.success(`${r.number} voided`); onDone(); }
      catch (err: any) { toast.error('Couldn’t void it', { detail: err.message }); }
    });
  };

  if (data.receipts.length === 0) return <div className="card"><EmptyState icon="inbox" title="Nothing recorded yet" line="Payments, credit notes on account and refunds recorded on this page show here." /></div>;
  return (
    <div className="card table-wrap">
      <ListFilter<'live' | 'voided' | 'all'> q={q} onQ={setQ} placeholder="Search payments" value={view} onChange={setView} shown={shown.length} noun="records"
        options={[{ value: 'live', label: `Current (${count('live')})` }, { value: 'voided', label: `Voided (${count('voided')})` }, { value: 'all', label: `All (${count('all')})` }]} />
      {shown.length === 0 ? <EmptyState compact icon="inbox" title="Nothing matches" line="Try another search or filter." /> : (
        <table>
          <thead><tr><th>Number</th><th>Customer</th><th>Date</th><th className="num">Amount</th><th className="num">On invoices</th><th>Status</th><th /></tr></thead>
          <tbody>
            {shown.map((r) => (
              <FragmentRow key={r.id} r={r} cur={cur} open={openId === r.id} onToggle={() => setOpenId(openId === r.id ? null : r.id)}
                action={canEdit && !r.voided ? <button className="small" disabled={busy} onClick={() => voidIt(r)}>Void</button> : null} />
            ))}
          </tbody>
        </table>
      )}
    </div>
  );
}

function FragmentRow({ r, cur, open, onToggle, action }: { r: Receipt; cur: string; open: boolean; onToggle: () => void; action: ReactNode }) {
  const live = r.invoices.filter((i) => !i.voided);
  return (
    <>
      <tr>
        <td className="wrap">
          <button type="button" className="link" aria-expanded={open} onClick={onToggle}><strong>{r.number}</strong></button>
          <div className="muted small">{KIND[r.kind]}{r.from_bank_feed ? ', from the bank feed' : ''}</div>
        </td>
        <td className="wrap">{r.customer}</td>
        <td>{day(r.date)}</td>
        <td className="num">{r.kind === 'refund' ? '-' : ''}{money(r.amount, cur)}</td>
        <td className="num">{r.kind === 'receipt' ? money(r.applied, cur) : '-'}</td>
        <td>{r.voided ? <Pill tone="muted">Voided</Pill> : r.kind === 'receipt' && Number(r.applied) < Number(r.amount) ? <Pill tone="info">Part on account</Pill> : <Pill tone="good">Recorded</Pill>}</td>
        <td><div className="row-actions">{r.kind === 'credit' && <Link className="button small" href={`/dashboard/accounting/credit-note/${r.id}`}>Print</Link>}{action}</div></td>
      </tr>
      {open && (
        <tr>
          <td colSpan={7}>
            <div className={g.fields}>
              {r.reference && <span className="muted small">Reference: {r.reference}</span>}
              {r.reason && <span className="muted small">Reason: {r.reason}</span>}
              {r.account && <span className="muted small">{r.kind === 'refund' ? 'Paid from' : 'Paid into'} {r.account}</span>}
              {r.tax_amount > 0 && <span className="muted small">Includes {money(r.tax_amount, cur)} tax</span>}
              {live.length > 0 ? (
                <ul className={g.list}>
                  {live.map((i) => <li key={i.payment_id}><Link href={`/dashboard/accounting/invoice/${i.invoice_id}`}>{i.number}</Link><span>{money(i.amount, cur)}</span></li>)}
                </ul>
              ) : r.kind === 'receipt' ? <span className="muted small">Not applied to any invoice. It is held as credit on account.</span> : null}
            </div>
          </td>
        </tr>
      )}
    </>
  );
}

function FeesTab({ data, onDone }: { data: Data; onDone: () => void }) {
  const cur = data.currency;
  const s = data.settings;
  const [form, setForm] = useState({
    fee_enabled: s?.fee_enabled || false, fee_fixed: String(s?.fee_fixed ?? ''), fee_annual_rate: String(s?.fee_annual_rate ?? ''),
    fee_grace_days: String(s?.fee_grace_days ?? 7), fee_cap: s?.fee_cap ? String(s.fee_cap) : '', fee_min_balance: String(s?.fee_min_balance ?? ''),
    fee_mode: s?.fee_mode || 'suggest', fee_method: s?.fee_method || 'invoice', fee_due_days: String(s?.fee_due_days ?? 14)
  });
  const [asOf, setAsOf] = useState(todayIso());
  const [preview, setPreview] = useState<Preview[] | null>(null);
  const [previewError, setPreviewError] = useState('');
  const [error, setError] = useState('');
  const [view, setView] = useState<'suggested' | 'charged' | 'all'>('suggested');
  const [cq, setCq] = useState('');
  const { busy, run } = useSubmit();
  const can = data.can_manage;
  const set = (k: keyof typeof form, v: any) => setForm((now) => ({ ...now, [k]: v }));

  useEffect(() => {
    let live = true;
    setPreview(null);
    rpc<Preview[]>('accounting', 'late_fee_preview', { p_as_of: asOf })
      .then((p) => live && setPreview(p || []))
      .catch((err: any) => live && setPreviewError(err.message));
    return () => { live = false; };
  }, [asOf, s]);

  const save = (e: FormEvent) => {
    e.preventDefault();
    setError('');
    run(async () => {
      try { await rpc('accounting', 'late_fee_save_settings', { p_data: form }); toast.success('Late fee settings saved'); onDone(); }
      catch (err: any) { setError(err.message); }
    });
  };
  const record = () => run(async () => {
    try {
      const res = await rpc<{ created: number; charged: number; failed: number; enabled: boolean }>('accounting', 'late_fee_run', { p_as_of: asOf });
      if (!res.enabled) toast.error('Late fees are off', { detail: 'Switch them on and save first.' });
      else toast.success(`${res.created} ${res.created === 1 ? 'charge' : 'charges'} recorded`, {
        detail: form.fee_mode === 'auto' ? `${res.charged} invoiced${res.failed ? `, ${res.failed} could not be raised` : ''}.` : 'Review them below, then charge or waive each one.'
      });
      onDone();
    } catch (err: any) { toast.error('Couldn’t record the charges', { detail: err.message }); }
  });
  const act = (c: Charge, what: 'charge' | 'dismiss' | 'delete') => run(async () => {
    try {
      if (what === 'charge') {
        const res = await rpc<{ number: string; method: string }>('accounting', 'late_fee_charge', { p_id: c.id });
        toast.success(res.method === 'add_line' ? `Added to draft ${res.number}` : `Invoice ${res.number} raised`, { detail: `${money(c.amount, c.currency)} for ${c.number}.` });
      } else if (what === 'dismiss') {
        await rpc('accounting', 'late_fee_dismiss', { p_id: c.id, p_note: null });
        toast.success('Charge waived');
      } else {
        if (typeof window !== 'undefined' && !(await confirmDialog(`Delete this charge on ${c.number}? It can be suggested again on the next run.`))) return;
        await rpc('accounting', 'late_fee_delete', { p_id: c.id });
        toast.success('Charge deleted');
      }
      onDone();
    } catch (err: any) { toast.error('Couldn’t do that', { detail: err.message }); }
  });

  const charges = data.charges.filter((c) => (view === 'all' || c.status === view) && hasText(cq, c.number, c.customer, c.fee_number));
  const fresh = (preview || []).filter((p) => !p.done_this_month);

  return (
    <div className="stack">
      <Card title="Late payment fees and interest">
        <form onSubmit={save} className={g.fields}>
          <p className="muted">A fixed fee is charged once per invoice. Interest is simple interest on the open balance from the due date, charged once a month for the days since the last charge. Nothing is charged until the grace period has passed, invoices on hold for a dispute are skipped, and the fee invoices themselves never attract fees.</p>
          <label className={g.check}><input type="checkbox" disabled={!can} checked={form.fee_enabled} onChange={(e) => set('fee_enabled', e.target.checked)} /> Charge late fees on overdue invoices</label>
          <div className="form-grid">
            <label>Fixed fee per invoice<input type="number" min="0" step="0.01" disabled={!can} value={form.fee_fixed} onChange={(e) => set('fee_fixed', e.target.value)} placeholder="0.00" />
              <span className="muted small">In the invoice's currency.</span></label>
            <label>Interest, % a year<input type="number" min="0" max="100" step="0.001" disabled={!can} value={form.fee_annual_rate} onChange={(e) => set('fee_annual_rate', e.target.value)} placeholder="0" />
              <span className="muted small">Check the legal maximum where your customers are.</span></label>
            <label>Grace period (days)<input type="number" min="0" max="365" step="1" disabled={!can} value={form.fee_grace_days} onChange={(e) => set('fee_grace_days', e.target.value)} /></label>
            <label>Cap per invoice<input type="number" min="0" step="0.01" disabled={!can} value={form.fee_cap} onChange={(e) => set('fee_cap', e.target.value)} placeholder="No cap" />
              <span className="muted small">Total of all charges on one invoice.</span></label>
            <label>Only when at least<input type="number" min="0" step="0.01" disabled={!can} value={form.fee_min_balance} onChange={(e) => set('fee_min_balance', e.target.value)} placeholder="0.00" />
              <span className="muted small">Skip small balances.</span></label>
            <label>Fee invoice due in (days)<input type="number" min="0" max="120" step="1" disabled={!can} value={form.fee_due_days} onChange={(e) => set('fee_due_days', e.target.value)} /></label>
            <label>Each month
              <select disabled={!can} value={form.fee_mode} onChange={(e) => set('fee_mode', e.target.value)}>
                <option value="suggest">Suggest charges for me to review</option>
                <option value="auto">Charge them automatically</option>
              </select>
            </label>
            <label>Charge them as
              <select disabled={!can} value={form.fee_method} onChange={(e) => set('fee_method', e.target.value)}>
                <option value="invoice">A separate small invoice</option>
                <option value="add_line">A line on the customer's open draft invoice</option>
              </select>
              <span className="muted small">With no open draft, a separate invoice is raised.</span>
            </label>
          </div>
          <p className="muted small">Charges are recorded on the 1st of each month. Overdue reminder emails mention the charge, or your terms when nothing has been charged yet. In a follow-up message you can place it with {'{late_fees}'}.
            {s?.fee_last_run ? ` Last run ${day(s.fee_last_run)}.` : ''}</p>
          {s?.fee_last_error && <ErrorNotice title="The last monthly run failed" message={s.fee_last_error} />}
          {error && <ErrorNotice message={error} />}
          {can ? <div className="form-actions"><button className="primary" disabled={busy}>Save settings</button></div>
            : <p className="muted small">Only owners and admins can change these settings.</p>}
        </form>
      </Card>

      <Card title="What would be charged" aside={<input type="date" aria-label="As of" max={todayIso()} value={asOf} onChange={(e) => setAsOf(e.target.value)} />}>
        {previewError ? <ErrorNotice message={previewError} /> : !preview ? <SkeletonText lines={3} /> : !s ? (
          <p className="muted">Set up late fees above to see what overdue invoices would be charged.</p>
        ) : preview.length === 0 ? <p className="muted">No overdue invoice would be charged as of {day(asOf)}.</p> : (
          <>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Invoice</th><th>Late</th><th className="num">Owed</th><th className="num">Fee</th><th className="num">Interest</th><th className="num">Charge</th></tr></thead>
                <tbody>
                  {preview.map((p) => (
                    <tr key={p.invoice_id}>
                      <td className="wrap"><Link href={`/dashboard/accounting/invoice/${p.invoice_id}`}>{p.number}</Link><div className="muted small">{p.customer}{p.done_this_month ? ', already recorded this month' : ''}</div></td>
                      <td>{p.days_overdue} days</td>
                      <td className="num">{money(p.balance, p.currency)}</td>
                      <td className="num">{money(p.fixed_part, p.currency)}</td>
                      <td className="num">{money(p.interest_part, p.currency)}{p.interest_from && <div className="muted small">{day(p.interest_from)} to {day(p.interest_to)}</div>}</td>
                      <td className="num"><strong>{money(p.amount, p.currency)}</strong></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            {can && s.fee_enabled && <div className="form-actions"><button className="primary" disabled={busy || fresh.length === 0} onClick={record}>{form.fee_mode === 'auto' ? `Charge ${fresh.length} now` : `Suggest ${fresh.length} now`}</button></div>}
          </>
        )}
      </Card>

      <div className="card table-wrap">
        <ListFilter<'suggested' | 'charged' | 'all'> q={cq} onQ={setCq} placeholder="Search charges" value={view} onChange={setView} shown={charges.length} noun="charges"
          options={[{ value: 'suggested', label: `To review (${data.charges.filter((c) => c.status === 'suggested').length})` },
            { value: 'charged', label: `Charged (${data.charges.filter((c) => c.status === 'charged').length})` }, { value: 'all', label: `All (${data.charges.length})` }]} />
        {charges.length === 0 ? <EmptyState compact icon="inbox" title="No charges here" line="Recorded charges show here, one per overdue invoice per month." /> : (
          <table>
            <thead><tr><th>Invoice</th><th>Month</th><th className="num">Charge</th><th>Status</th><th /></tr></thead>
            <tbody>
              {charges.map((c) => (
                <tr key={c.id}>
                  <td className="wrap"><Link href={`/dashboard/accounting/invoice/${c.invoice_id}`}>{c.number}</Link><div className="muted small">{c.customer}, {c.days_overdue} days late</div>
                    {c.note && <div className="muted small">{c.note}</div>}</td>
                  <td>{new Date(`${c.period}T00:00:00`).toLocaleDateString('en-US', { month: 'short', year: 'numeric' })}</td>
                  <td className="num">{money(c.amount, c.currency)}<div className="muted small">{Number(c.fixed_part) > 0 ? `Fee ${money(c.fixed_part, c.currency)}` : ''}{Number(c.fixed_part) > 0 && Number(c.interest_part) > 0 ? ', ' : ''}{Number(c.interest_part) > 0 ? `interest ${money(c.interest_part, c.currency)}` : ''}</div></td>
                  <td>
                    {c.status === 'suggested' ? <Pill tone="warn">To review</Pill> : c.status === 'dismissed' ? <Pill tone="muted">Waived</Pill>
                      : <Pill tone={c.fee_voided ? 'muted' : 'good'}>{c.fee_voided ? 'Invoice voided' : 'Charged'}</Pill>}
                    {c.fee_invoice_id && <div className="small"><Link href={`/dashboard/accounting/invoice/${c.fee_invoice_id}`}>{c.fee_number}</Link>{c.fee_method === 'add_line' ? ' (added line)' : ''}</div>}
                  </td>
                  <td>
                    {can && c.status === 'suggested' && (
                      <span className="row-actions">
                        <button className="small primary" disabled={busy} onClick={() => act(c, 'charge')}>Charge</button>
                        <button className="small" disabled={busy} onClick={() => act(c, 'dismiss')}>Waive</button>
                      </span>
                    )}
                    {can && c.status === 'dismissed' && <button className="small" disabled={busy} onClick={() => act(c, 'delete')}>Delete</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
