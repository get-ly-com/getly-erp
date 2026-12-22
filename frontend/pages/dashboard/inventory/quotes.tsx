import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import Modal from '@/components/Modal';
import { call, ops, qty, useProcure } from '@/components/OpsKit';
import SupplierEmail from '@/components/purchasing/SupplierEmail';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Quotes() {
  return <AppShell><QuotesApp /></AppShell>;
}

type Filter = 'open' | 'closed';

function QuotesApp() {
  const router = useRouter();
  const { data, error, reload } = useProcure<any[]>('rfq_overview');
  const [vendors, setVendors] = useState<any[]>([]);
  const [filter, setFilter] = useState<Filter>('open');
  const [entering, setEntering] = useState<{ rfq: any; vendor: any } | null>(null);
  const [awarding, setAwarding] = useState<{ rfq: any; vendor: any } | null>(null);
  const [adding, setAdding] = useState<any>(null);
  const [search, setSearch] = useState('');
  const [emailing, setEmailing] = useState<any>(null);

  useEffect(() => {
    api.get('/api/accounting/vendors').then((rows) => setVendors(rows.filter((v: any) => v.is_active !== false))).catch(() => setVendors([]));
  }, []);

  useEffect(() => {
    const id = router.query.open;
    if (typeof id !== 'string' || !data) return;
    const row = data.find((r) => r.id === id);
    if (row && row.status !== 'open') setFilter('closed');
    setTimeout(() => document.getElementById(`rfq-${id}`)?.scrollIntoView({ behavior: 'smooth', block: 'start' }), 50);
  }, [router.query.open, data]);

  const q = search.trim().toLowerCase();
  const rows = (data || []).filter((row) => (filter === 'open' ? row.status === 'open' : row.status !== 'open')
    && (!q || `${row.title} ${row.number} ${row.request_number || ''} ${row.vendors.map((v: any) => v.vendor).join(' ')}`.toLowerCase().includes(q)));
  const openRfqs = (data || []).filter((row) => row.status === 'open');
  const allIn = openRfqs.filter((row) => row.vendors.length > 0 && row.vendors.every((v: any) => v.quote));
  const overdue = openRfqs.filter((row) => row.due_date && row.due_date < today() && row.vendors.some((v: any) => !v.quote));
  const cancel = async (rfq: any) => {
    if (!(await confirmDialog(`Cancel ${rfq.number}? The request goes back to approved, so you can order it another way.`))) return;
    try {
      await call('cancel_rfq', { p_rfq: rfq.id });
      await reload();
      toast.success(`${rfq.number} cancelled`);
    } catch (err: any) {
      toast.error('Could not cancel', { detail: err.message });
    }
  };

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Quotes" line="Ask several suppliers, enter what each one quotes, and compare them side by side. Award one and the purchase order is made for you." />
      <InventoryNav />
      <ErrorNotice title="Could not load quotes" message={error} onRetry={reload} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${rows.length} ${rows.length === 1 ? 'quote' : 'quotes'} shown` : 'Loading quotes'}</p>

      {data && data.length > 0 && (
        <>
          <Attention clear="No quote is waiting on you." points={[
            allIn.length > 0 && { label: `${allIn.length} with every quote in, ready to award`, action: 'Show', onClick: () => setFilter('open') },
            overdue.length > 0 && { label: `${overdue.length} past the due date with quotes still missing. Chase the suppliers.` }
          ]} />
          <div className={styles.statRow}>
            <Stat label="Waiting for a decision" value={openRfqs.length} tone={openRfqs.length ? 'warn' : 'good'} note={`${allIn.length} with every quote in`} />
            <Stat label="Awarded" value={(data || []).filter((row) => row.status === 'awarded').length} note="Turned into purchase orders" />
          </div>
        </>
      )}
      <div className={styles.toolbar}>
        <SearchBox value={search} onChange={setSearch} label="Search quotes" placeholder="Title, number or supplier" />
        <Segmented<Filter> label="Show" value={filter} onChange={setFilter} options={[
          { value: 'open', label: `Waiting ${openRfqs.length}` },
          { value: 'closed', label: `Awarded and cancelled ${(data || []).length - openRfqs.length}` }
        ]} />
      </div>

      {!data ? <SkeletonTable rows={4} columns={5} /> : rows.length === 0 ? (
        <div className="card">
          <EmptyState icon="quote" title={filter === 'open' ? 'No quotes to compare' : 'Nothing awarded yet'}
            line={q ? 'No quote matches that search.' : 'Quotes start from an approved purchase request: open it and choose Ask for quotes.'}
            action={q ? { label: 'Clear filters', onClick: () => setSearch('') } : { label: 'See purchase requests', href: '/dashboard/inventory/requests' }} />
        </div>
      ) : rows.map((rfq) => (
        <RfqCard key={rfq.id} rfq={rfq} highlight={router.query.open === rfq.id}
          onEnter={(vendor) => setEntering({ rfq, vendor })} onAward={(vendor) => setAwarding({ rfq, vendor })}
          onEmail={() => setEmailing(rfq)} onAdd={() => setAdding(rfq)} onCancel={() => cancel(rfq)} />
      ))}

      {entering && <QuoteForm rfq={entering.rfq} vendor={entering.vendor} onClose={() => setEntering(null)}
        onSaved={async () => { setEntering(null); await reload(); toast.success('Quote saved', { detail: `${entering.vendor.vendor} on ${entering.rfq.number}` }); }} />}
      {adding && (
        <Modal title="Add a supplier" onClose={() => setAdding(null)}>
          <p className="muted">Enter a quote from someone you didn't ask at first.</p>
          <div className="stack" style={{ gap: 6 }}>
            {vendors.filter((v) => !adding.vendors.some((x: any) => x.vendor_id === v.id)).map((v) => (
              <button key={v.id} type="button" style={{ textAlign: 'left' }} onClick={() => { setEntering({ rfq: adding, vendor: { vendor_id: v.id, vendor: v.name } }); setAdding(null); }}>{v.name}</button>
            ))}
          </div>
          <div className="form-actions"><button type="button" onClick={() => setAdding(null)}>Close</button></div>
        </Modal>
      )}
      {emailing && <SupplierEmail kind="rfq" refId={emailing.id} title={`Email suppliers about ${emailing.number}`} onClose={() => setEmailing(null)} />}
      {awarding && <AwardForm rfq={awarding.rfq} vendor={awarding.vendor} onClose={() => setAwarding(null)}
        onDone={async (result) => {
          setAwarding(null);
          await reload();
          toast.success(`${result.po_number} made for ${awarding.vendor.vendor}`, {
            detail: result.status === 'approved' ? 'Approved already: it is within the approved request' : 'It costs more than the approved request, so it is waiting for approval',
            action: { label: 'Open orders', onClick: () => router.push('/dashboard/accounting/purchase-orders') }
          });
        }} />}
    </div>
  );
}

// A private link for one supplier: they open it without an account and type their own prices
async function copySupplierLink(rfq: any, vendor: any) {
  try {
    const token = await call('supplier_link', { p_rfq: rfq.id, p_vendor: vendor.vendor_id });
    const link = `${window.location.origin}/supplier/${token}`;
    try { await navigator.clipboard.writeText(link); toast.success('Supplier link copied', { detail: `Send it to ${vendor.vendor}. Their quote shows up here when they send it.` }); }
    catch { window.prompt(`Send this link to ${vendor.vendor}`, link); }
  } catch (err: any) { toast.error('Couldn’t make the link', { detail: err.message }); }
}

function RfqCard({ rfq, highlight, onEnter, onAward, onEmail, onAdd, onCancel }: {
  rfq: any; highlight: boolean; onEnter: (vendor: any) => void; onAward: (vendor: any) => void; onEmail: () => void; onAdd: () => void; onCancel: () => void;
}) {
  const quoted = rfq.vendors.filter((v: any) => v.quote);
  const cheapestFor = (lineId: string) => {
    const prices = quoted.map((v: any) => Number(v.quote.prices[lineId])).filter((p: number) => !Number.isNaN(p));
    return prices.length > 1 ? Math.min(...prices) : null;
  };
  const awarded = rfq.vendors.find((v: any) => v.quote?.id === rfq.awarded_quote_id);
  const fastest = quoted.filter((v: any) => v.quote.complete && v.quote.lead_days !== null).sort((a: any, b: any) => a.quote.lead_days - b.quote.lead_days)[0];
  const best = rfq.vendors.find((v: any) => v.quote?.id === rfq.best_quote_id);
  const saving = best && quoted.length > 1 ? Math.max(...quoted.filter((v: any) => v.quote.complete).map((v: any) => Number(v.quote.total))) - Number(best.quote.total) : 0;

  return (
    <section id={`rfq-${rfq.id}`} className="card" style={highlight ? { boxShadow: '0 0 0 2px var(--accent)' } : undefined}>
      <div className={ops.spread} style={{ marginBottom: 'var(--s-3)' }}>
        <div>
          <h2 style={{ margin: 0 }}>{rfq.title}</h2>
          <div className="muted small">
            <span className={ops.ref}>{rfq.number}</span>
            {rfq.request_number && <> · from <Link href={`/dashboard/inventory/requests?open=${rfq.request_id}`}>{rfq.request_number}</Link> (approved {money(rfq.request_total)})</>}
            {rfq.due_date && <> · quotes due {formatDate(rfq.due_date)}</>}
          </div>
        </div>
        <div className={ops.row}>
          {rfq.status === 'open' ? <span className="badge pending">{quoted.length} of {rfq.vendors.length} quotes in</span>
            : rfq.status === 'awarded' ? <span className="badge approved">Awarded to {awarded?.vendor}</span> : <span className="badge cancelled">Cancelled</span>}
          {rfq.po_number && <Link className="button small" href="/dashboard/accounting/purchase-orders">{rfq.po_number}</Link>}
          {rfq.status === 'open' && rfq.vendors.length > 0 && <button type="button" className="small" onClick={onEmail}>Email suppliers</button>}
          {rfq.status === 'open' && <button type="button" className="small" onClick={onAdd}>Add a supplier</button>}
          {rfq.status === 'open' && <button type="button" className="small ghost" aria-label={`Cancel ${rfq.number}`} onClick={onCancel}>Cancel</button>}
        </div>
      </div>

      {rfq.status === 'open' && best && quoted.length > 1 && (
        <div className={`${ops.callout} ${ops.good}`} style={{ marginBottom: 'var(--s-3)' }}>
          <p><strong>{best.vendor}</strong> is cheapest at {money(best.quote.total)}{saving > 0 ? `, ${money(saving)} less than the dearest` : ''}.
            {fastest && fastest.vendor_id !== best.vendor_id ? ` ${fastest.vendor} is quickest, in ${fastest.quote.lead_days} days.` : ''}</p>
        </div>
      )}

      <div className="table-wrap">
        <table className={ops.compare}>
          <thead>
            <tr>
              <th>Line</th>
              {rfq.vendors.map((v: any) => (
                <th key={v.vendor_id} className={v.quote?.id === rfq.best_quote_id && rfq.status === 'open' ? ops.best : undefined}>
                  <div className={ops.vendorHead}>
                    <span>{v.vendor}</span>
                    {v.quote ? <span className="muted small">{v.quote.quote_ref || 'Quote'} · {formatDate(v.quote.received_on)}</span> : <span className="muted small">Waiting</span>}
                    {v.quote?.id === rfq.best_quote_id && rfq.status === 'open' && <span className={ops.winner}>Best price</span>}
                  </div>
                </th>
              ))}
            </tr>
          </thead>
          <tbody>
            {rfq.lines.map((line: any) => {
              const cheapest = cheapestFor(line.id);
              return (
                <tr key={line.id}>
                  <td className="wrap">{line.description}<span className={ops.sub}>{qty(line.quantity)} {line.unit || ''}</span></td>
                  {rfq.vendors.map((v: any) => {
                    const price = v.quote?.prices?.[line.id];
                    if (price === undefined || price === null) return <td key={v.vendor_id} className={ops.missing}>{v.quote ? 'Not quoted' : ''}</td>;
                    return (
                      <td key={v.vendor_id} className={v.quote.id === rfq.best_quote_id && rfq.status === 'open' ? ops.best : undefined}>
                        <span className={cheapest !== null && Number(price) === cheapest ? ops.cheapest : undefined}>{money(price)}</span>
                        <span className={ops.sub}>{money(Number(price) * Number(line.quantity))}</span>
                      </td>
                    );
                  })}
                </tr>
              );
            })}
          </tbody>
          <tfoot>
            <tr>
              <td>Total before tax</td>
              {rfq.vendors.map((v: any) => <td key={v.vendor_id} className={v.quote?.id === rfq.best_quote_id && rfq.status === 'open' ? ops.best : undefined}>{v.quote ? money(v.quote.total) : ''}</td>)}
            </tr>
            <tr>
              <td className="muted">Delivery</td>
              {rfq.vendors.map((v: any) => <td key={v.vendor_id} className="muted">{v.quote?.lead_days !== null && v.quote?.lead_days !== undefined ? `${v.quote.lead_days} days` : ''}</td>)}
            </tr>
            <tr>
              <td className="muted">Valid until</td>
              {rfq.vendors.map((v: any) => (
                <td key={v.vendor_id} className={v.quote?.expired ? ops.bad : 'muted'}>{v.quote?.valid_until ? `${formatDate(v.quote.valid_until)}${v.quote.expired ? ' (expired)' : ''}` : ''}</td>
              ))}
            </tr>
            {rfq.status === 'open' && (
              <tr>
                <td />
                {rfq.vendors.map((v: any) => (
                  <td key={v.vendor_id}>
                    <div className="row-actions" style={{ justifyContent: 'flex-end' }}>
                      <button className="small ghost" title="A private link the supplier can open without an account to send their prices" onClick={() => copySupplierLink(rfq, v)}>Copy supplier link</button>
                      <button className="small" onClick={() => onEnter(v)}>{v.quote ? 'Change' : 'Enter quote'}</button>
                      {v.quote?.complete && !v.quote.expired && <button className="small primary" onClick={() => onAward(v)}>Award</button>}
                    </div>
                  </td>
                ))}
              </tr>
            )}
          </tfoot>
        </table>
      </div>
      {quoted.some((v: any) => v.quote.notes) && (
        <ul className="muted small" style={{ margin: 'var(--s-3) 0 0', paddingLeft: 18 }}>
          {quoted.filter((v: any) => v.quote.notes).map((v: any) => <li key={v.vendor_id}><strong>{v.vendor}:</strong> {v.quote.notes}</li>)}
        </ul>
      )}
    </section>
  );
}

function QuoteForm({ rfq, vendor, onClose, onSaved }: { rfq: any; vendor: any; onClose: () => void; onSaved: () => void }) {
  const q = vendor.quote;
  const [form, setForm] = useState<any>({
    quote_ref: q?.quote_ref || '', received_on: q?.received_on || today(), valid_until: q?.valid_until || '', lead_days: q?.lead_days ?? '', notes: q?.notes || '',
    prices: Object.fromEntries(rfq.lines.map((line: any) => [line.id, q?.prices?.[line.id] !== undefined ? String(Number(q.prices[line.id])) : '']))
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const total = rfq.lines.reduce((sum: number, line: any) => sum + Number(form.prices[line.id] || 0) * Number(line.quantity), 0);
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await call('save_quote', { p_rfq: rfq.id, p_vendor: vendor.vendor_id, p_data: {
          ...form, prices: rfq.lines.map((line: any) => ({ rfq_line_id: line.id, unit_price: form.prices[line.id] }))
        } });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Quote from ${vendor.vendor}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Their reference<input maxLength={60} value={form.quote_ref} onChange={(e) => setForm({ ...form, quote_ref: e.target.value })} /></label>
          <label>Received<input type="date" required max={today()} value={form.received_on} onChange={(e) => setForm({ ...form, received_on: e.target.value })} /></label>
          <label>Valid until<input type="date" value={form.valid_until} onChange={(e) => setForm({ ...form, valid_until: e.target.value })} /></label>
          <label>Delivery (days)<input type="number" min="0" max="365" value={form.lead_days} onChange={(e) => setForm({ ...form, lead_days: e.target.value })} /></label>
        </div>
        <div className="table-wrap" style={{ margin: 'var(--s-3) 0' }}>
          <table>
            <thead><tr><th>Line</th><th className="num">Qty</th><th className="num">Price each</th><th className="num">Total</th></tr></thead>
            <tbody>
              {rfq.lines.map((line: any) => (
                <tr key={line.id}>
                  <td className="wrap">{line.description}</td>
                  <td className="num">{qty(line.quantity)}</td>
                  <td className="num"><input aria-label={`Price for ${line.description}`} type="number" min="0" step="0.0001" style={{ width: 110 }} placeholder="Not quoted"
                    value={form.prices[line.id]} onChange={(e) => setForm({ ...form, prices: { ...form.prices, [line.id]: e.target.value } })} /></td>
                  <td className="num">{form.prices[line.id] === '' ? '' : money(Number(form.prices[line.id]) * Number(line.quantity))}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <p className={ops.right}>Total <strong>{money(total)}</strong> before tax</p>
        <label>Notes<textarea rows={2} maxLength={1000} value={form.notes} onChange={(e) => setForm({ ...form, notes: e.target.value })} placeholder="Conditions, minimums, delivery terms" /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save quote</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function AwardForm({ rfq, vendor, onClose, onDone }: { rfq: any; vendor: any; onClose: () => void; onDone: (result: any) => void }) {
  const lead = Number(vendor.quote.lead_days || 0);
  const [expected, setExpected] = useState(() => {
    const d = new Date();
    d.setDate(d.getDate() + lead);
    return new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const over = rfq.request_total !== null && Number(vendor.quote.total) > Number(rfq.request_total);
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        onDone(await call('award_rfq', { p_rfq: rfq.id, p_quote: vendor.quote.id, p_expected: expected || null }));
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Award ${rfq.number} to ${vendor.vendor}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p>A purchase order for <strong>{money(vendor.quote.total)}</strong> before tax is made at the quoted prices. The other quotes are kept for the record.</p>
        {over && <div className={`${ops.callout} ${ops.warn}`}><p>This is more than the {money(rfq.request_total)} that was approved. If it's over by more than the price tolerance, the order waits for approval in Accounting.</p></div>}
        <div className="form-grid" style={{ marginTop: 'var(--s-3)' }}>
          <label>Expected by<input type="date" value={expected} onChange={(e) => setExpected(e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Award and make the order</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
