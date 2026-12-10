import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { useSort, SortTh } from '@/components/AccountingKit';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/subscriptions.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Franchise() {
  return <AppShell><FranchiseApp /></AppShell>;
}

const lastMonth = () => { const d = new Date(); d.setDate(1); d.setMonth(d.getMonth() - 1); return d.toISOString().slice(0, 7); };
const monthLabel = (m: string) => new Date(`${m}-01T12:00:00`).toLocaleDateString(undefined, { month: 'long', year: 'numeric' });
const pct = (v: any) => Number(v).toLocaleString(undefined, { maximumFractionDigits: 3 });
const RESULT: Record<string, string> = {
  will_invoice: 'Will be invoiced', invoiced: 'Invoiced', already_invoiced: 'Already invoiced', no_sales_report: 'Waiting for sales report', nothing_due: 'Nothing due'
};

function FranchiseApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const isAdmin = !!account?.isManager;
  const [month, setMonth] = useState(lastMonth());
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<{ kind: 'agreement' | 'sales' | 'run'; row?: any } | null>(null);

  const load = useCallback(async () => {
    try { setData(await rpc('billing', 'franchise_data', { p_period: `${month}-01` })); setError(''); } catch (err: any) { setError(err.message); }
  }, [month]);
  useEffect(() => { load(); }, [load]);
  const [query, setQuery] = useState('');
  const found = useMemo(() => {
    const q = query.trim().toLowerCase();
    const all: any[] = data?.franchisees || [];
    return q ? all.filter((f) => `${f.name} ${f.territory || ''} ${f.invoice_number || ''}`.toLowerCase().includes(q)) : all;
  }, [data, query]);
  const { sorted, sort, toggle } = useSort<any>(found, (f, key) => (key === 'sales' ? (f.sales == null ? null : Number(f.sales)) : key === 'invoiced' ? Number(f.invoiced || 0) : f[key]));

  const head = (
    <div className="page-head">
      <div>
        <h1>Franchise royalties</h1>
        <p className="muted">Each franchisee’s agreement sets a royalty and marketing fee on their reported sales, plus any fixed monthly fee. Run the month to raise real invoices in Accounting.</p>
      </div>
      <div style={{ display: 'flex', gap: 8, alignItems: 'end' }}>
        <label>Month<input type="month" value={month} onChange={(e) => e.target.value && setMonth(e.target.value)} /></label>
        {isAdmin && <button type="button" onClick={() => setOpen({ kind: 'agreement' })}>Add a franchisee</button>}
        {data?.franchisees?.length > 0 && <button type="button" className="primary" onClick={() => setOpen({ kind: 'run' })}>Invoice this month</button>}
      </div>
    </div>
  );
  if (error) return <div className="stack"><SubscriptionsNav />{head}<ErrorNotice title="Franchise royalties didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><SubscriptionsNav />{head}<div role="status" aria-label="Loading franchise royalties"><SkeletonTable rows={4} columns={6} /></div></div>;
  const cur = data.currency;

  return (
    <div className="stack">
      <SubscriptionsNav />
      {head}
      {data.franchisees.length > 0 && (() => {
        const live = data.franchisees.filter((f: any) => f.in_term);
        const missing = live.filter((f: any) => f.sales == null && (Number(f.royalty_pct) > 0 || Number(f.marketing_pct) > 0));
        const todo = live.filter((f: any) => !f.invoice_number);
        return <>
          <div className="stats">
            <div className="card"><span className="stat-label">Invoiced this month</span><span className="stat-value">{money(live.reduce((sum: number, f: any) => sum + Number(f.invoiced || 0), 0), cur)}</span><span className="muted">{(live.length - todo.length).toLocaleString()} of {live.length.toLocaleString()} franchisees</span></div>
            <div className="card"><span className="stat-label">Sales reported</span><span className="stat-value">{money(live.reduce((sum: number, f: any) => sum + Number(f.sales || 0), 0), cur)}</span></div>
          </div>
          {missing.length > 0 && (
            <div className={`card ${s.attention}`} role="note" aria-label="Needs attention">
              <strong>Needs attention</strong>
              <ul><li>{missing.map((f: any) => f.name).join(', ')} {missing.length === 1 ? 'hasn’t' : 'haven’t'} reported sales for this month, so {missing.length === 1 ? 'its' : 'their'} percent fees can’t be invoiced yet.</li></ul>
            </div>
          )}
        </>;
      })()}
      <section className="card">
        {data.franchisees.length === 0
          ? <EmptyState compact title="No franchisees yet" line="Add each franchisee with the fees in their agreement." action={isAdmin ? { label: 'Add a franchisee', onClick: () => setOpen({ kind: 'agreement' }) } : undefined} />
          : (
            <div className="stack">
            {data.franchisees.length > 5 && <label className="muted small">Find a franchisee<input type="search" value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Name, territory or invoice" /></label>}
            {sorted.length === 0 ? <EmptyState compact icon="search" title="No franchisees match" line={`Nothing matches “${query}”.`} action={{ label: 'Clear search', onClick: () => setQuery('') }} /> : (
            <div className="table-wrap">
              <table className={s.collapse}>
                <thead><tr><SortTh sortKey="name" sort={sort} onSort={toggle}>Franchisee</SortTh><th className={s.lo}>Agreement</th><SortTh numeric sortKey="sales" sort={sort} onSort={toggle}>Sales reported</SortTh><SortTh sortKey="invoiced" sort={sort} onSort={toggle}>This month</SortTh><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {sorted.map((f: any) => (
                    <tr key={f.id}>
                      <td><strong>{f.name}</strong>{f.territory && <div className="muted small">{f.territory}</div>}</td>
                      <td className={`small ${s.lo}`}>
                        {[Number(f.royalty_pct) > 0 && `${pct(f.royalty_pct)}% royalty`, Number(f.marketing_pct) > 0 && `${pct(f.marketing_pct)}% marketing`, Number(f.fixed_fee) > 0 && `${money(f.fixed_fee, cur)} fixed`].filter(Boolean).join(' + ')}
                        <div className="muted">From {formatDate(f.starts_on)}{f.ends_on ? ` to ${formatDate(f.ends_on)}` : ''}{!f.is_active && ' · Stopped'}</div>
                      </td>
                      <td className="num">{f.sales != null ? money(f.sales, cur) : <span className="muted">Not reported</span>}</td>
                      <td>{f.invoice_number ? <span className="badge paid">{f.invoice_number} · {money(f.invoiced, cur)}</span> : f.in_term ? <span className="badge pending">Not invoiced</span> : <span className="muted small">Outside agreement</span>}</td>
                      <td style={{ whiteSpace: 'nowrap' }}>
                        {canEdit && !f.invoice_number && <button type="button" className="small" aria-label={`${f.sales != null ? 'Change' : 'Enter'} sales for ${f.name}`} onClick={() => setOpen({ kind: 'sales', row: f })}>{f.sales != null ? 'Change sales' : 'Enter sales'}</button>}
                        {isAdmin && <button type="button" className="small" aria-label={`Edit agreement for ${f.name}`} onClick={() => setOpen({ kind: 'agreement', row: f })}>Edit</button>}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            )}
            </div>
          )}
        <p className="muted small">A franchisee with a percent fee is only invoiced once their sales for the month are in. Each franchisee is invoiced at most once a month.</p>
      </section>
      {open?.kind === 'agreement' && <Agreement row={open.row} customers={data.customers} onClose={() => setOpen(null)} onDone={() => { setOpen(null); load(); }} />}
      {open?.kind === 'sales' && open.row && <Sales row={open.row} month={month} currency={cur} onClose={() => setOpen(null)} onDone={() => { setOpen(null); load(); }} />}
      {open?.kind === 'run' && <Run month={month} currency={cur} isAdmin={isAdmin} onClose={() => setOpen(null)} onDone={() => { setOpen(null); load(); }} />}
    </div>
  );
}

function Agreement({ row, customers, onClose, onDone }: { row?: any; customers: any[]; onClose: () => void; onDone: () => void }) {
  const [form, setForm] = useState({
    customer_id: row?.customer_id || '', new_name: '', new_email: '', territory: row?.territory || '',
    royalty_pct: String(row?.royalty_pct ?? '6'), marketing_pct: String(row?.marketing_pct ?? '0'), fixed_fee: String(row?.fixed_fee ?? '0'),
    fixed_fee_label: row?.fixed_fee_label || 'Monthly franchise fee', due_days: String(row?.due_days ?? '15'),
    starts_on: row?.starts_on || new Date().toISOString().slice(0, 10), ends_on: row?.ends_on || '', is_active: row?.is_active ?? true
  });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: any) => setForm({ ...form, [k]: v });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try { await rpc('billing', 'save_franchisee', { p_id: row?.id || null, p_data: form }); toast.success('Agreement saved'); onDone(); }
      catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={row ? `Edit ${row.name}` : 'Add a franchisee'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          {!row && <label>Franchisee<select value={form.customer_id} onChange={(e) => set('customer_id', e.target.value)}>
            <option value="">A new customer…</option>{customers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>}
          {!row && !form.customer_id && <>
            <label>Name<input value={form.new_name} onChange={(e) => set('new_name', e.target.value)} maxLength={120} required /></label>
            <label>Email for invoices<input type="email" value={form.new_email} onChange={(e) => set('new_email', e.target.value)} /></label>
          </>}
          <label>Territory<input value={form.territory} onChange={(e) => set('territory', e.target.value)} maxLength={120} placeholder="Optional" /></label>
          <label>Royalty % of sales<input type="number" inputMode="decimal" step="0.001" min={0} max={100} value={form.royalty_pct} onChange={(e) => set('royalty_pct', e.target.value)} /></label>
          <label>Marketing fund % of sales<input type="number" inputMode="decimal" step="0.001" min={0} max={100} value={form.marketing_pct} onChange={(e) => set('marketing_pct', e.target.value)} /></label>
          <label>Fixed monthly fee<input type="number" inputMode="decimal" step="0.01" min={0} value={form.fixed_fee} onChange={(e) => set('fixed_fee', e.target.value)} /></label>
          <label>Fixed fee wording<input value={form.fixed_fee_label} onChange={(e) => set('fixed_fee_label', e.target.value)} maxLength={80} /></label>
          <label>Days to pay<input type="number" inputMode="numeric" min={0} max={120} value={form.due_days} onChange={(e) => set('due_days', e.target.value)} /></label>
          <label>Starts<input type="date" value={form.starts_on} onChange={(e) => set('starts_on', e.target.value)} required /></label>
          <label>Ends<input type="date" value={form.ends_on} onChange={(e) => set('ends_on', e.target.value)} /></label>
          {row && <label className="check"><input type="checkbox" checked={form.is_active} onChange={(e) => set('is_active', e.target.checked)} /> Billing this franchisee</label>}
        </div>
        {problem && <p className="error" role="alert">{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save agreement'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function Sales({ row, month, currency, onClose, onDone }: { row: any; month: string; currency: string; onClose: () => void; onDone: () => void }) {
  const [sales, setSales] = useState(row.sales != null ? String(row.sales) : '');
  const [note, setNote] = useState(row.sales_note || '');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const n = Number(sales) || 0;
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try { await rpc('billing', 'report_franchise_sales', { p_franchisee: row.id, p_period: `${month}-01`, p_sales: sales, p_note: note }); toast.success('Sales saved'); onDone(); }
      catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={`${row.name} sales for ${monthLabel(month)}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Sales reported<input type="number" inputMode="decimal" step="0.01" min={0} value={sales} onChange={(e) => setSales(e.target.value)} required autoFocus /></label>
          <label>Note<input value={note} onChange={(e) => setNote(e.target.value)} maxLength={300} placeholder="Optional, for example the report they sent" /></label>
        </div>
        <p className="muted small">That makes {money(n * Number(row.royalty_pct) / 100, currency)} royalty{Number(row.marketing_pct) > 0 && ` and ${money(n * Number(row.marketing_pct) / 100, currency)} marketing`}{Number(row.fixed_fee) > 0 && `, plus ${money(row.fixed_fee, currency)} fixed`}.</p>
        {problem && <p className="error" role="alert">{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save sales'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function Run({ month, currency, isAdmin, onClose, onDone }: { month: string; currency: string; isAdmin: boolean; onClose: () => void; onDone: () => void }) {
  const [preview, setPreview] = useState<any>(null);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => {
    rpc('billing', 'run_royalties', { p_period: `${month}-01`, p_confirm: false }).then(setPreview).catch((err) => setProblem(err.message));
  }, [month]);
  const due = (preview?.rows || []).filter((r: any) => r.result === 'will_invoice');
  const go = async () => {
    if (!(await confirmDialog(`Raise ${due.length} ${due.length === 1 ? 'invoice' : 'invoices'} for ${money(preview.total, currency)}? They are sent and posted to your books.`))) return;
    return run(async () => {
      try { const r = await rpc('billing', 'run_royalties', { p_period: `${month}-01`, p_confirm: true }); toast.success(`${r.invoices} ${r.invoices === 1 ? 'invoice' : 'invoices'} raised`); onDone(); }
      catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={`Invoice franchise fees for ${monthLabel(month)}`} onClose={onClose}>
      <div className="stack">
        {!preview ? (problem ? <p className="error" role="alert">{problem}</p> : <SkeletonTable rows={3} columns={4} />) : (
          <>
            {preview.rows.length === 0 ? <p>No franchisee has an agreement covering this month.</p> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Franchisee</th><th className="num">Royalty</th><th className="num">Marketing</th><th className="num">Fixed</th><th className="num">Total</th><th>Result</th></tr></thead>
                  <tbody>
                    {preview.rows.map((r: any) => (
                      <tr key={r.name}>
                        <td>{r.name}</td>
                        <td className="num">{r.royalty != null ? money(r.royalty, currency) : ''}</td>
                        <td className="num">{r.marketing != null ? money(r.marketing, currency) : ''}</td>
                        <td className="num">{r.fixed_fee != null ? money(r.fixed_fee, currency) : ''}</td>
                        <td className="num">{r.total != null ? <strong>{money(r.total, currency)}</strong> : ''}</td>
                        <td>{RESULT[r.result] || r.result}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
            {!isAdmin && due.length > 0 && <p className="muted small">An owner or admin raises the invoices.</p>}
            {problem && <p className="error" role="alert">{problem}</p>}
          </>
        )}
        <div className="form-actions">
          {isAdmin && due.length > 0 && <button type="button" className="primary" disabled={busy} onClick={go}>{busy ? 'Raising…' : `Raise ${due.length} ${due.length === 1 ? 'invoice' : 'invoices'}`}</button>}
          <button type="button" onClick={onClose}>Close</button>
        </div>
      </div>
    </Modal>
  );
}
