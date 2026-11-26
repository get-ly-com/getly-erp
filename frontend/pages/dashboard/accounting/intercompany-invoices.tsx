import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import k from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function IntercompanyInvoices() {
  return <AppShell><IntercompanyApp /></AppShell>;
}

type Account = { id: string; code: string; name: string };
type Company = { id: string; name: string; currency: string; accounts: Account[] };
type Options = { currency: string; can_create: boolean; companies: Company[] };
type Item = { id: string; number: string; date: string; memo: string; seller: string; buyer: string; currency: string; amount: number;
  seller_paid: number; buyer_paid: number; buyer_amount: number; buyer_currency: string; invoice_status: string; bill_status: string };
type Line = { description: string; quantity: string; unit_price: string; expense_account: string };

const num = (v: number) => Number(v || 0).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const blankLine = (): Line => ({ description: '', quantity: '1', unit_price: '', expense_account: '' });

function IntercompanyApp() {
  const [options, setOptions] = useState<Options | null>(null);
  const [items, setItems] = useState<Item[] | null>(null);
  const [error, setError] = useState('');
  const [noGroup, setNoGroup] = useState(false);
  const [q, setQ] = useState('');
  const [form, setForm] = useState({ to: '', date: today(), due: '', rate: '', memo: '' });
  const [lines, setLines] = useState<Line[]>([blankLine()]);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [o, l] = await Promise.all([
        rpc<Options>('accounting', 'intercompany_invoice_options'),
        rpc<Item[]>('accounting', 'intercompany_invoice_list'),
      ]);
      setOptions(o);
      setItems(l);
      setError('');
    } catch (e: any) {
      if (/not in a group/i.test(e?.message || '')) { setNoGroup(true); setError(''); return; }
      setError(e.message || 'Could not load intercompany invoices');
    }
  };
  useEffect(() => { load(); }, []);

  const buyer = options?.companies.find((c) => c.id === form.to);
  const needsRate = !!buyer && buyer.currency !== options?.currency;
  const total = lines.reduce((s, l) => s + (Number(l.quantity) || 0) * (Number(l.unit_price) || 0), 0);
  const setLine = (i: number, patch: Partial<Line>) => setLines(lines.map((l, n) => (n === i ? { ...l, ...patch } : l)));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      await rpc('accounting', 'create_intercompany_invoice', {
        p_to: form.to, p_date: form.date, p_due: form.due || null,
        p_lines: lines.map((l) => ({ description: l.description, quantity: Number(l.quantity), unit_price: Number(l.unit_price), expense_account: l.expense_account })),
        p_rate: needsRate ? Number(form.rate) : 1, p_memo: form.memo,
      });
      toast.success('Invoice sent', { detail: `${buyer?.name} now has the matching bill.` });
      setForm({ to: '', date: today(), due: '', rate: '', memo: '' });
      setLines([blankLine()]);
      await load();
    }).catch((err: any) => setError(err?.message || 'Could not create the invoice'));
  };

  return (
    <>
      <AccountingNav />
      <PageHead title="Intercompany invoices"
        line="Invoice another company in your group. Get-ly books the matching bill in their books and removes both from the consolidated accounts." />
      {noGroup && <EmptyState icon="invoice" title="This company isn’t in a group yet" line="Intercompany invoices work between companies in the same group. Set up a group first, then invoice the other companies from here." action={{ label: 'Set up a group', href: '/dashboard/accounting/group' }} />}
      {error && <ErrorNotice title={!options || !items ? 'Intercompany invoices didn’t load' : undefined} message={error} onRetry={load} />}
      {noGroup ? null : !options || !items ? (error ? null : <SkeletonTable />) : (
        <>
          {options.can_create && options.companies.length > 0 && (
            <section className="card">
              <h2>New intercompany invoice</h2>
              <form onSubmit={submit} className="form-grid">
                <label>Bill to
                  <select required value={form.to} onChange={(e) => { setForm({ ...form, to: e.target.value }); setLines(lines.map((l) => ({ ...l, expense_account: '' }))); }}>
                    <option value="">Choose a company</option>
                    {options.companies.map((c) => <option key={c.id} value={c.id}>{c.name} ({c.currency})</option>)}
                  </select>
                </label>
                <label>Date<input type="date" required value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} /></label>
                <label>Due<input type="date" value={form.due} onChange={(e) => setForm({ ...form, due: e.target.value })} /></label>
                {needsRate && (
                  <label>1 {options.currency} = ? {buyer?.currency}
                    <input type="number" step="any" min="0" required value={form.rate} onChange={(e) => setForm({ ...form, rate: e.target.value })} />
                  </label>
                )}
                <label className="wide">Description<input required value={form.memo} onChange={(e) => setForm({ ...form, memo: e.target.value })} /></label>
                <table className="wide">
                  <thead><tr><th>Line</th><th>Qty</th><th>Price ({options.currency})</th><th>Their expense account</th><th /></tr></thead>
                  <tbody>
                    {lines.map((l, i) => (
                      <tr key={i}>
                        <td><input aria-label={`Line ${i + 1} description`} value={l.description} onChange={(e) => setLine(i, { description: e.target.value })} /></td>
                        <td><input type="number" aria-label={`Line ${i + 1} quantity`} step="any" min="0" required value={l.quantity} onChange={(e) => setLine(i, { quantity: e.target.value })} /></td>
                        <td><input type="number" aria-label={`Line ${i + 1} price`} step="any" min="0" required value={l.unit_price} onChange={(e) => setLine(i, { unit_price: e.target.value })} /></td>
                        <td>
                          <select aria-label={`Line ${i + 1} their expense account`} required value={l.expense_account} onChange={(e) => setLine(i, { expense_account: e.target.value })} disabled={!buyer}>
                            <option value="">Choose</option>
                            {buyer?.accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
                          </select>
                        </td>
                        <td>{lines.length > 1 && <button type="button" className="link" aria-label={`Remove line ${i + 1}`} onClick={() => setLines(lines.filter((_, n) => n !== i))}>Remove</button>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
                <div className="wide">
                  <button type="button" className="secondary" onClick={() => setLines([...lines, blankLine()])}>Add line</button>
                  <span style={{ marginLeft: 16 }}>Total {options.currency} {num(total)}
                    {needsRate && Number(form.rate) > 0 && <> · {buyer?.currency} {num(total * Number(form.rate))} in their books</>}</span>
                </div>
                <button type="submit" className="primary" disabled={busy}>{busy ? 'Sending…' : 'Send invoice and create their bill'}</button>
              </form>
            </section>
          )}
          {!options.can_create && (
            <p className="muted">You need accounting manage permission in every company of the group to raise intercompany invoices.</p>
          )}
          <section className="card">
            <h2>Invoices between group companies</h2>
            {items.length > 8 && (
              <div className={k.listBar}>
                <label className={k.search}><span className="sr-only">Search intercompany invoices</span>
                  <input type="search" placeholder="Search number, company or description" value={q} onChange={(e) => setQ(e.target.value)} /></label>
              </div>
            )}
            {(() => {
              const needle = q.trim().toLowerCase();
              const shown = items.filter((x) => !needle || [x.number, x.seller, x.buyer, x.memo].some((v) => String(v || '').toLowerCase().includes(needle)));
              if (items.length === 0) return <EmptyState compact icon="invoice" title="No intercompany invoices yet" line="Invoices you raise to another group company show here with their matching bill." />;
              if (shown.length === 0) return <EmptyState compact icon="search" title="No invoices match" line="Try another search." action={{ label: 'Clear filters', onClick: () => setQ('') }} />;
              return (
                <div className="table-wrap">
                  <table className={k.collapse}>
                    <thead><tr><th>Number</th><th className={k.lo}>Date</th><th>From</th><th>To</th><th className={k.lo}>Description</th><th className="num">Invoice</th><th className={`num ${k.lo}`}>Bill</th><th>Status</th></tr></thead>
                    <tbody>
                      {shown.map((x) => (
                        <tr key={x.id}>
                          <td>{x.number}</td><td className={k.lo}>{formatDate(x.date)}</td><td>{x.seller}</td><td>{x.buyer}</td><td className={k.lo}>{x.memo}</td>
                          <td className="num">{x.currency} {num(x.amount)}</td>
                          <td className={`num ${k.lo}`}>{x.buyer_currency} {num(x.buyer_amount)}</td>
                          <td>Invoice {x.invoice_status} · bill {x.bill_status}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              );
            })()}
          </section>
          <GroupCash />
        </>
      )}
    </>
  );
}

type CashRow = { id: string; name: string; currency: string; opening: number; closing: number;
  group_opening: number; group_in: number; group_out: number; fx_effect: number; group_closing: number };
type Cash = { currency: string; companies: CashRow[];
  totals: { opening: number; cash_in: number; cash_out: number; fx_effect: number; closing: number } };

function GroupCash() {
  const [from, setFrom] = useState(`${today().slice(0, 4)}-01-01`);
  const [to, setTo] = useState(today());
  const [cash, setCash] = useState<Cash | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    rpc<Cash>('accounting', 'consolidated_cash', { p_from: from, p_to: to })
      .then((c) => { setCash(c); setError(''); })
      .catch((e: any) => setError(e.message || 'Could not load group cash'));
  }, [from, to]);
  return (
    <section className="card">
      <h2>Group cash</h2>
      <p className="muted">Opening at the rate the day before, money in and out at the average rate, closing at the closing rate.</p>
      <div className="form-grid">
        <label>From<input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
        <label>To<input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></label>
      </div>
      {error && <ErrorNotice title="Group cash didn’t load" message={error} />}
      {!cash ? (error ? null : <SkeletonTable />) : (
        <div className="table-wrap">
        <table className={k.collapse}>
          <thead><tr><th>Company</th><th className={`num ${k.lo}`}>Own currency closing</th><th className="num">Opening</th><th className={`num ${k.lo}`}>In</th><th className={`num ${k.lo}`}>Out</th><th className="num">Exchange effect</th><th className="num">Closing ({cash.currency})</th></tr></thead>
          <tbody>
            {cash.companies.map((c) => (
              <tr key={c.id}>
                <td>{c.name}</td><td className={`num ${k.lo}`}>{c.currency} {num(c.closing)}</td><td className="num">{num(c.group_opening)}</td><td className={`num ${k.lo}`}>{num(c.group_in)}</td>
                <td className={`num ${k.lo}`}>{num(c.group_out)}</td><td className="num">{num(c.fx_effect)}</td><td className="num">{num(c.group_closing)}</td>
              </tr>
            ))}
            <tr><th>Group</th><th className={k.lo} /><th className="num">{num(cash.totals.opening)}</th><th className={`num ${k.lo}`}>{num(cash.totals.cash_in)}</th><th className={`num ${k.lo}`}>{num(cash.totals.cash_out)}</th>
              <th className="num">{num(cash.totals.fx_effect)}</th><th className="num">{num(cash.totals.closing)}</th></tr>
          </tbody>
        </table>
        </div>
      )}
    </section>
  );
}
