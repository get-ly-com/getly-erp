import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { CompareBars } from '@/components/ui/DataViz';
import RevenueContractForm from '@/components/RevenueContractForm';
import RevenueNav from '@/components/RevenueNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { queryId, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { RC_STATUS, cur, day, errorText, month, pct, pill } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/revenue.module.css';
import { rcLabel } from '../index';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function RevenueContract() {
  return <AppShell><ContractApp /></AppShell>;
}

type Ob = { id: string; position: number; name: string; ssp_id: string | null; ssp_missing: boolean; quantity: number; stated_price: number; ssp_unit: number;
  ssp_total: number; recognition: 'point' | 'over_time'; start_date: string | null; months: number | null; satisfied_on: string | null; allocated: number;
  modification_id: string | null; earned: number; scheduled: number };
type Detail = {
  contract: any; obligations: Ob[];
  lines: { id: string; obligation_id: string; period: string; recognise_on: string; amount: number; posted: boolean; entry_id: string | null; modification_id: string | null }[];
  invoices: { invoice_id: string; invoice_number: string; invoice_date: string; status: string; amount: number; base_amount: number; entry_id: string | null }[];
  invoice_choices: { id: string; invoice_number: string; invoice_date: string; net: number; status: string }[];
  modifications: { id: string; effective_date: string; description: string; price_change: number; created_at: string;
    detail: { pool: number; price_change: number; before: any[]; after: any[] } }[];
  ssp: { id: string; name: string; price: number; recognition: string; months: number | null }[];
  clm_contracts: { id: string; number: number; title: string }[];
};

function ContractApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const canEdit = useAccount()?.canEdit !== false;
  const [data, setData] = useState<Detail | null>(null);
  const [customers, setCustomers] = useState<{ id: string; name: string }[]>([]);
  const [error, setError] = useState('');
  const [dialog, setDialog] = useState<'edit' | 'modify' | 'invoice' | null>(null);
  const [deliver, setDeliver] = useState<Ob | null>(null);

  const load = useCallback(async () => {
    if (!id) return;
    try {
      setData(await rpc<Detail>('revenue', 'revenue_contract_detail', { p_id: id }));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, [id]);
  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    if (dialog === 'edit' && !customers.length) rpc<any>('revenue', 'revenue_overview').then((o) => setCustomers(o.customers)).catch(() => undefined);
  }, [dialog]);

  const { busy, run } = useSubmit();
  const act = (fn: string, params: Record<string, unknown>, done: string, detail?: string) => run(async () => {
    try {
      await rpc('revenue', fn, params);
      toast.success(done, detail ? { detail } : undefined);
      await load();
    } catch (err) { toast.error('That didn’t work', { detail: errorText(err) }); }
  });

  const c = data?.contract;
  const lines = data?.lines || [];
  // Allocation maths, shown from the stored numbers
  const maths = useMemo(() => {
    if (!data) return null;
    const original = data.obligations.filter((o) => !o.modification_id);
    const totalSsp = original.reduce((s, o) => s + Number(o.ssp_total), 0);
    const price = Number(c.transaction_price) - data.modifications.reduce((s, m) => s + Number(m.price_change), 0);
    return { original, totalSsp, price };
  }, [data]);

  if (error && !data) return <div className="stack"><RevenueNav /><ErrorNotice title="This contract didn’t load" message={error} onRetry={load} /><p><Link href={'/dashboard/revenue'}>{'Back to contracts'}</Link></p></div>;
  if (!data || !maths) return <div className="stack"><RevenueNav /><SkeletonStats count={4} /><SkeletonTable rows={6} columns={6} /></div>;

  const [cls, label] = pill(RC_STATUS, c.status);
  const billed = data.invoices.reduce((s, i) => s + Number(i.amount), 0);
  const earned = lines.filter((l) => l.posted).reduce((s, l) => s + Number(l.amount), 0);
  const scheduled = lines.reduce((s, l) => s + Number(l.amount), 0);
  const dueNow = lines.filter((l) => !l.posted && l.recognise_on <= today()).reduce((s, l) => s + Number(l.amount), 0);
  const obName = (oid: string) => data.obligations.find((o) => o.id === oid)?.name || '';
  const months = Array.from(new Set(lines.map((l) => l.period))).sort();
  const dates = lines.map((l) => l.recognise_on).sort();
  const t0 = dates.length ? new Date(`${c.start_date || dates[0]}T00:00:00`).getTime() : 0;
  const t1 = dates.length ? new Date(`${dates[dates.length - 1]}T00:00:00`).getTime() : 0;
  const elapsedPct = t1 > t0 ? ((Date.now() - t0) / (t1 - t0)) * 100 : 0;
  const earnedPct = Number(c.transaction_price) ? ((earned + dueNow) / Number(c.transaction_price)) * 100 : 0;
  const behind = elapsedPct - earnedPct > 10;

  return (
    <div className="stack">
      <RevenueNav />
      <div className="page-head">
        <div>
          <h1>{rcLabel(c.number)} {c.name} <span className={`badge ${cls}`}>{label}</span></h1>
          <p className="muted">{c.customer}
            {c.quote_number && <> · from quote <Link href={`/dashboard/crm/quote/${c.quote_id}`}>{c.quote_number}</Link></>}
            {c.order_number && <> · order <Link href="/dashboard/revenue/orders">SO-{String(c.order_number).padStart(4, '0')}</Link></>}
            {c.clm_number && <> · signed contract <Link href={`/dashboard/docs/contracts/${c.contract_id}`}>C-{String(c.clm_number).padStart(4, '0')}</Link></>}
          </p>
        </div>
        {canEdit && (
          <div className="row-actions">
            {c.status === 'draft' && <>
              <button className="primary" disabled={busy} onClick={() => act('activate_contract', { p_id: c.id }, 'Contract started', 'The price is allocated and the schedule is written')}>Allocate and start</button>
              <button onClick={() => setDialog('edit')}>Edit</button>
            </>}
            {c.status === 'active' && <button onClick={() => setDialog('modify')}>Change the contract</button>}
            {['draft', 'active', 'completed'].includes(c.status) && <button onClick={() => setDialog('invoice')}>Link an invoice</button>}
            {['draft', 'active'].includes(c.status) && <button className="danger" disabled={busy} onClick={async () => { if ((await confirmDialog('Cancel this revenue contract? Its schedule is removed.'))) act('cancel_revenue_contract', { p_id: c.id }, 'Contract cancelled'); }}>Cancel</button>}
          </div>
        )}
      </div>
      <p className="sr-only" role="status" aria-live="polite">{busy ? 'Saving' : `${data.obligations.length} ${data.obligations.length === 1 ? 'obligation' : 'obligations'}, ${cur(earned, c.currency)} earned and posted${dueNow ? `, ${cur(dueNow, c.currency)} ready to post` : ''}`}</p>

      <div className="stats">
        <div className="card"><div className="stat-label">Transaction price</div><div className="stat-value">{cur(c.transaction_price, c.currency)}</div><span className="muted">Starts {day(c.start_date)}</span></div>
        <div className="card"><div className="stat-label">Billed</div><div className="stat-value">{cur(billed, c.currency)}</div><span className="muted">{data.invoices.length} {data.invoices.length === 1 ? 'invoice' : 'invoices'} linked</span></div>
        <div className="card"><div className="stat-label">Earned and posted</div><div className="stat-value">{cur(earned, c.currency)}</div><span className="muted">{dueNow ? `${cur(dueNow, c.currency)} ready to post` : 'Up to date'}</span></div>
        <div className="card"><div className="stat-label">Deferred</div><div className="stat-value">{cur(billed - earned, c.currency)}</div><span className="muted">{billed - earned < 0 ? 'Earned ahead of billing' : 'Billed, not yet earned'}</span></div>
      </div>

      {c.status !== 'draft' && dates.length > 0 && (
        <section className="card" aria-labelledby="rc-term">
          <h3 id="rc-term" className={r.title}>Term so far</h3>
          <CompareBars rows={[
            { label: 'Time elapsed', pct: elapsedPct, tone: 'neutral' },
            { label: 'Revenue earned', pct: earnedPct, tone: behind ? 'warn' : 'good' },
          ]} note={behind
            ? <>Earning is behind the calendar: {Math.round(elapsedPct - earnedPct)} points. Check for obligations waiting to be marked delivered.</>
            : <>Earning is on pace with the schedule, which runs to {day(dates[dates.length - 1])}.</>} />
        </section>
      )}

      {c.status === 'draft' && data.obligations.some((o) => o.ssp_missing) && (
        <p className="notice">Some obligations have no standalone selling price from the list, so the price on the line is used for now. Check them under Selling prices, or edit the draft, before starting.</p>
      )}

      <section className="card">
        <h3 className={r.title}>How the price is shared out <span className="muted small">Relative standalone selling price</span></h3>
        <p className={r.maths}>
          Each obligation gets <code>transaction price × its standalone selling price ÷ all standalone selling prices</code>, rounded to the cent.
          Any cent left over by rounding goes to the obligation with the largest standalone price, so the shares always add up exactly.
          Here: <code>{cur(maths.price, c.currency)} ÷ {cur(maths.totalSsp, c.currency)}</code> = {maths.totalSsp ? (maths.price / maths.totalSsp).toFixed(6) : '0'} of each standalone price
          {maths.totalSsp > maths.price ? `, a ${pct((1 - maths.price / maths.totalSsp) * 100)} discount spread across everything.` : '.'}
        </p>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Obligation</th><th>Earned</th><th className="num">Standalone price</th><th className="num">Share</th><th>Working</th><th className="num">Price on contract</th><th className="num">Allocated</th><th className="num">Posted</th><th /></tr></thead>
            <tbody>
              {data.obligations.map((o) => {
                const share = maths.totalSsp && !o.modification_id ? Number(o.ssp_total) / maths.totalSsp : null;
                return (
                  <tr key={o.id}>
                    <td className="wrap"><strong>{o.name}</strong>{Number(o.quantity) !== 1 && <div className="muted small">{Number(o.quantity)} × {cur(o.ssp_unit, c.currency)}</div>}
                      {o.modification_id && <div className="muted small">Added by a change</div>}{o.ssp_missing && <div className={`small ${r.warn}`}>Not from the selling price list</div>}</td>
                    <td className="wrap">{o.recognition === 'over_time' ? `Evenly over ${o.months} months from ${month(o.start_date!)}` : o.satisfied_on ? `Delivered ${day(o.satisfied_on)}` : 'When delivered'}</td>
                    <td className="num">{cur(o.ssp_total, c.currency)}</td>
                    <td className="num">{share === null ? '-' : pct(share * 100)}</td>
                    <td><span className={r.formula}>{share === null ? 'See changes below' : `${cur(maths.price, c.currency)} × ${(share * 100).toFixed(4)}%`}</span></td>
                    <td className="num">{cur(o.stated_price, c.currency)}</td>
                    <td className="num"><strong>{c.status === 'draft' ? '-' : cur(o.allocated, c.currency)}</strong></td>
                    <td className="num">{cur(o.earned, c.currency)}</td>
                    <td>{canEdit && c.status === 'active' && o.recognition === 'point' && !o.satisfied_on && <button className="small" onClick={() => setDeliver(o)}>Mark delivered</button>}</td>
                  </tr>
                );
              })}
              <tr>
                <td colSpan={2}><strong>Total</strong></td>
                <td className="num">{cur(data.obligations.reduce((s, o) => s + Number(o.ssp_total), 0), c.currency)}</td>
                <td /><td />
                <td className="num">{cur(data.obligations.reduce((s, o) => s + Number(o.stated_price), 0), c.currency)}</td>
                <td className="num"><strong>{c.status === 'draft' ? '-' : cur(data.obligations.reduce((s, o) => s + Number(o.allocated), 0), c.currency)}</strong></td>
                <td className="num">{cur(earned, c.currency)}</td>
                <td />
              </tr>
            </tbody>
          </table>
        </div>
        {c.status !== 'draft' && Math.abs(scheduled - Number(c.transaction_price)) > 0.004 && (
          <p className="muted small">{cur(Number(c.transaction_price) - scheduled, c.currency)} is not scheduled yet because it is earned on delivery. Mark it delivered when it is.</p>
        )}
      </section>

      {data.modifications.length > 0 && (
        <section className="card">
          <h3 className={r.title}>Changes <span className="muted small">Treated as new from the date they take effect. Earlier months stay as they were.</span></h3>
          {data.modifications.map((m) => (
            <div key={m.id} className={r.stack} style={{ marginBottom: 'var(--s-3)' }}>
              <p style={{ margin: 0 }}><strong>{day(m.effective_date)}:</strong> {m.description} ({Number(m.price_change) >= 0 ? '+' : ''}{cur(m.price_change, c.currency)})</p>
              <p className={r.maths}>
                Still to earn before the change: <code>{cur(Number(m.detail.pool) - Number(m.detail.price_change), c.currency)}</code> plus the price change <code>{cur(m.detail.price_change, c.currency)}</code> = <code>{cur(m.detail.pool, c.currency)}</code>,
                shared out by what is left of each standalone price.
              </p>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Obligation</th><th className="num">Earned before</th><th className="num">Standalone price left</th><th className="num">New share</th><th className="num">Allocated now</th></tr></thead>
                  <tbody>
                    {m.detail.before.map((b: any) => {
                      const a = m.detail.after.find((x: any) => x.id === b.id) || {};
                      return (
                        <tr key={b.id}>
                          <td>{b.name}</td>
                          <td className="num">{cur(b.earned_before, c.currency)}</td>
                          <td className="num">{cur(b.remaining_ssp, c.currency)}</td>
                          <td className="num">{cur(a.share, c.currency)}</td>
                          <td className="num">{cur(a.allocated, c.currency)}</td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
            </div>
          ))}
        </section>
      )}

      <div className={r.grid}>
        <section className="card">
          <h3 className={r.title}>Schedule <span className="muted small">Dr 2200 Deferred Revenue, Cr 4000 Sales Revenue</span></h3>
          {lines.length === 0 ? <p className="muted">{c.status === 'draft' ? 'The schedule is written when the contract starts.' : 'Nothing scheduled yet.'}</p> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Month</th><th>Obligation</th><th>Earned on</th><th className="num">Amount</th><th>Status</th></tr></thead>
                <tbody>
                  {months.map((m) => lines.filter((l) => l.period === m).map((l) => (
                    <tr key={l.id}>
                      <td>{month(l.period)}</td>
                      <td className="wrap">{obName(l.obligation_id)}</td>
                      <td>{day(l.recognise_on)}</td>
                      <td className="num">{cur(l.amount, c.currency)}</td>
                      <td>{l.posted ? <span className="badge posted">Posted</span> : l.recognise_on <= today() ? <span className="badge due">Ready to post</span> : <span className="badge">Scheduled</span>}</td>
                    </tr>
                  )))}
                </tbody>
              </table>
            </div>
          )}
          {dueNow > 0 && canEdit && <div className="form-actions"><button className="primary" disabled={busy} onClick={() => act('run_recognition', { p_through: today() }, 'Revenue posted')}>Post {cur(dueNow, c.currency)} earned so far</button></div>}
        </section>

        <section className="card">
          <h3 className={r.title}>Invoices <span className="muted small">Each moves its net amount into Deferred Revenue (Dr 4000, Cr 2200)</span></h3>
          {data.invoices.length === 0 ? <p className="muted">No invoice linked yet. Revenue can still be earned; until it is billed it shows as earned ahead of billing.</p> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Invoice</th><th>Date</th><th className="num">Net</th><th /></tr></thead>
                <tbody>
                  {data.invoices.map((i) => (
                    <tr key={i.invoice_id}>
                      <td><Link href={`/dashboard/accounting/invoice/${i.invoice_id}`}>{i.invoice_number}</Link> <span className={`badge ${i.status}`}>{i.status}</span></td>
                      <td>{day(i.invoice_date)}</td>
                      <td className="num">{cur(i.amount, c.currency)}</td>
                      <td>{canEdit && <button className="small" disabled={busy} onClick={async () => { if ((await confirmDialog(`Unlink ${i.invoice_number}? Its deferral is reversed today.`))) act('unlink_invoice', { p_id: c.id, p_invoice: i.invoice_id }, 'Invoice unlinked'); }}>Unlink</button>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>
      </div>

      {dialog === 'edit' && <RevenueContractForm data={{ customers, ssp: data.ssp, clm_contracts: data.clm_contracts, base_currency: c.currency }} row={data} onClose={() => setDialog(null)} onSaved={load} />}
      {dialog === 'invoice' && <InvoiceDialog data={data} onClose={() => setDialog(null)} onPick={(inv) => { setDialog(null); act('link_invoice', { p_id: c.id, p_invoice: inv }, 'Invoice linked', 'Its net amount is now in Deferred Revenue'); }} />}
      {dialog === 'modify' && <ModifyDialog data={data} onClose={() => setDialog(null)} onSaved={load} />}
      {deliver && <DeliverDialog ob={deliver} currency={c.currency} onClose={() => setDeliver(null)} onSave={(date) => { setDeliver(null); act('satisfy_obligation', { p_obligation: deliver.id, p_date: date }, 'Marked delivered', `${cur(deliver.allocated, c.currency)} is earned on ${day(date)}`); }} />}
    </div>
  );
}

function InvoiceDialog({ data, onClose, onPick }: { data: Detail; onClose: () => void; onPick: (id: string) => void }) {
  const [choice, setChoice] = useState('');
  return (
    <Modal title="Link an invoice" onClose={onClose}>
      {data.invoice_choices.length === 0 ? <p className="muted">No posted invoice for {data.contract.customer} in {data.contract.currency} is free to link. Send the invoice in Accounting first.</p> : (
        <form onSubmit={(e) => { e.preventDefault(); if (choice) onPick(choice); }}>
          <label>Invoice
            <select required value={choice} onChange={(e) => setChoice(e.target.value)}>
              <option value="">Choose an invoice</option>
              {data.invoice_choices.map((i) => <option key={i.id} value={i.id}>{i.invoice_number}, {day(i.invoice_date)}, {cur(i.net, data.contract.currency)} net</option>)}
            </select>
          </label>
          <p className="muted small">The invoice already put the sale into Sales Revenue. Linking it moves the net amount to Deferred Revenue, and the schedule earns it back.</p>
          <div className="form-actions"><button className="primary">Link invoice</button><button type="button" onClick={onClose}>Cancel</button></div>
        </form>
      )}
    </Modal>
  );
}

function DeliverDialog({ ob, currency, onClose, onSave }: { ob: Ob; currency: string; onClose: () => void; onSave: (date: string) => void }) {
  const [date, setDate] = useState(today());
  return (
    <Modal title={`Mark ${ob.name} delivered`} onClose={onClose}>
      <form onSubmit={(e) => { e.preventDefault(); onSave(date); }}>
        <label>Delivered on<input required type="date" value={date} onChange={(e) => setDate(e.target.value)} /></label>
        <p className="muted small">Its share of {cur(ob.allocated, currency)} is earned on this date.</p>
        <div className="form-actions"><button className="primary">Mark delivered</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function ModifyDialog({ data, onClose, onSaved }: { data: Detail; onClose: () => void; onSaved: () => void }) {
  const c = data.contract;
  const [form, setForm] = useState({ effective_date: today().slice(0, 8) + '01', description: '', price_change: '' });
  const [adds, setAdds] = useState<any[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      await rpc('revenue', 'modify_contract', { p_id: c.id, p_data: { ...form, add: adds } });
      toast.success('Change recorded', { detail: 'What is left is shared out again from the effective date' });
      await onSaved();
      onClose();
    } catch (err) { setError(errorText(err)); }
  }); };
  const setAdd = (i: number, k: string, v: any) => setAdds(adds.map((a, n) => (n === i ? { ...a, [k]: v } : a)));
  return (
    <Modal title="Change the contract" onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small">A change counts from its effective date onward: whatever is not earned yet, plus or minus the price change, is shared out again over what is still to be delivered. Months already posted stay as they are.</p>
        <div className="form-grid">
          <label>Takes effect<input required type="date" value={form.effective_date} onChange={(e) => setForm({ ...form, effective_date: e.target.value })} /></label>
          <label>Price change ({c.currency})<input type="number" step="0.01" value={form.price_change} onChange={(e) => setForm({ ...form, price_change: e.target.value })} placeholder="4000 or -500" /></label>
        </div>
        <label>What changed<input required maxLength={500} value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} placeholder="Customer doubles the coffee order from November" /></label>
        <h4 className={r.title} style={{ marginTop: 'var(--s-3)' }}>Anything added</h4>
        <div className={r.lineGrid}>
          {adds.map((a, i) => (
            <div key={i} className={r.lineRow}>
              <label>What<input required value={a.name} onChange={(e) => setAdd(i, 'name', e.target.value)} /></label>
              <label>Standalone price<input required type="number" min="0.01" step="0.01" value={a.ssp_unit} onChange={(e) => setAdd(i, 'ssp_unit', e.target.value)} /></label>
              <label>Earned
                <select value={a.recognition} onChange={(e) => setAdd(i, 'recognition', e.target.value)}>
                  <option value="over_time">Evenly, month by month</option>
                  <option value="point">When delivered</option>
                </select>
              </label>
              {a.recognition === 'over_time' && <label>Months<input required type="number" min="1" max="120" value={a.months} onChange={(e) => setAdd(i, 'months', e.target.value)} /></label>}
              <button type="button" aria-label="Remove" onClick={() => setAdds(adds.filter((_, n) => n !== i))}>×</button>
            </div>
          ))}
        </div>
        <button type="button" onClick={() => setAdds([...adds, { name: '', ssp_unit: '', recognition: 'over_time', months: '12' }])}>Add an obligation</button>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy}>Record the change</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
