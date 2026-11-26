import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import Modal from '@/components/Modal';
import ManufacturingNav from '@/components/ManufacturingNav';
import { Attention, addDays, qty, ref, text, useLookups, withCount } from '@/components/MfgKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, today } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/manufacturing.module.css';

export default function ManufacturingLots() {
  return <AppShell><LotsApp /></AppShell>;
}

const VERDICT: Record<string, [string, string]> = {
  pass: ['Passed', 'badge active'],
  fail: ['Failed', 'badge failed'],
  incomplete: ['Tests still to do', 'badge scheduled'],
  no_tests: ['No tests set up', 'badge inactive']
};

function LotsApp() {
  const canEdit = useAccount()?.canEdit;
  const lookups = useLookups();
  const [lots, setLots] = useState<any[] | null>(null);
  const [search, setSearch] = useState('');
  const [selected, setSelected] = useState<any>(null);
  const [tab, setTab] = useState<'trace' | 'coa'>('trace');
  const [batchOpen, setBatchOpen] = useState(false);
  const [error, setError] = useState('');
  const [show, setShow] = useState<'all' | 'stock' | 'soon' | 'expired'>('all');

  const load = async () => {
    try {
      setLots(await rows('inventory', 'lots', (q) => q.order('created_at', { ascending: false }).limit(500)));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const now = today();
  const soonCut = addDays(now, 30);
  const isExpired = (l: any) => !!l.expiry_date && l.expiry_date < now && Number(l.quantity) > 0;
  const isSoon = (l: any) => !!l.expiry_date && l.expiry_date >= now && l.expiry_date <= soonCut && Number(l.quantity) > 0;
  const shown = useMemo(() => {
    const term = search.trim().toLowerCase();
    return (lots || [])
      .filter((l) => show === 'all' || (show === 'stock' ? Number(l.quantity) > 0 : show === 'soon' ? isSoon(l) : isExpired(l)))
      .filter((l) => !term || l.lot_number.toLowerCase().includes(term) || lookups.itemName(l.item_id).toLowerCase().includes(term));
  }, [lots, search, show, lookups]);
  const expired = (lots || []).filter(isExpired);
  const soon = (lots || []).filter(isSoon);
  const clear = () => { setSearch(''); setShow('all'); };
  const pick = (l: any, t: 'trace' | 'coa') => {
    setSelected(l); setTab(t);
    setTimeout(() => document.getElementById('lot-detail')?.scrollIntoView({ behavior: 'smooth', block: 'start' }), 50);
  };

  return (
    <div className={`stack ${s.page}`}>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Lots and recall</h1>
          <p className="muted">Every batch you make or buy, what went into it, who it was sold to, and its certificate of analysis.</p>
        </div>
        {canEdit && <button type="button" className="primary" onClick={() => setBatchOpen(true)}>Put made items into a lot</button>}
      </div>
      <ErrorNotice message={error} onRetry={() => load()} />

      {lots && (
        <Attention tone={expired.length ? 'danger' : 'warn'} items={[
          ...expired.map((l) => ({ key: `x-${l.id}`, tag: 'Expired, still in stock', text: <>Lot {l.lot_number} · {lookups.itemName(l.item_id)} · {qty(l.quantity)} left, expired {formatDate(l.expiry_date)}</>, onClick: () => pick(l, 'trace'), action: 'Trace' })),
          ...soon.map((l) => ({ key: `s-${l.id}`, tag: 'Expires within 30 days', text: <>Lot {l.lot_number} · {lookups.itemName(l.item_id)} · {qty(l.quantity)} left, expires {formatDate(l.expiry_date)}</>, onClick: () => pick(l, 'trace'), action: 'Trace' }))
        ]} />
      )}

      <div className={s.toolbar}>
        <input type="search" placeholder="Find a lot number or item" value={search} onChange={(e) => setSearch(e.target.value)} aria-label="Find a lot" />
        <Segmented label="Show lots" value={show} onChange={setShow} options={[
          { value: 'all', label: withCount('All', (lots || []).length) },
          { value: 'stock', label: withCount('In stock', (lots || []).filter((l) => Number(l.quantity) > 0).length) },
          { value: 'soon', label: withCount('Expiring', soon.length) },
          { value: 'expired', label: withCount('Expired', expired.length) }
        ]} />
        {(search || show !== 'all') && <button type="button" className="ghost small" onClick={clear}>Clear filters</button>}
        <span className={s.toolbarEnd} aria-live="polite">{shown.length} {shown.length === 1 ? 'lot' : 'lots'}</span>
      </div>

      {lots === null ? <div className="card"><SkeletonTable rows={6} columns={5} /></div> : lots.length === 0 ? (
        <div className="card"><EmptyState icon="inventory" title="No lots yet" line="Lots appear when you receive stock for items that track lots, or when you put made items into a lot here."
          action={canEdit ? { label: 'Put made items into a lot', onClick: () => setBatchOpen(true) } : undefined} /></div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="No lots match" line="Try another lot number or item." action={{ label: 'Clear filters', onClick: clear }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Lot</th><th className={s.hideSm}>Item</th><th className={s.hideSm}>Received or made</th><th>Expires</th><th className="num">On hand</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {shown.map((l) => (
                <tr key={l.id} className={selected?.id === l.id ? 'selected' : ''}>
                  <td><div className={s.name}><strong>{l.lot_number}</strong><span className={s.ref}>{lookups.itemName(l.item_id)}</span></div></td>
                  <td className={`wrap ${s.hideSm}`}>{lookups.itemName(l.item_id)}</td>
                  <td className={s.hideSm}>{formatDate(l.received_on)}</td>
                  <td>{l.expiry_date ? <span className={isExpired(l) ? s.late : ''}>{isExpired(l) ? 'Expired · ' : isSoon(l) ? 'Soon · ' : ''}{formatDate(l.expiry_date)}</span> : <span className="muted">—</span>}</td>
                  <td className="num">{qty(l.quantity)}</td>
                  <td>
                    <div className="row-actions">
                      <button type="button" aria-label={`Recall trace for lot ${l.lot_number}`} onClick={() => pick(l, 'trace')}>Recall trace</button>
                      <button type="button" className="ghost" aria-label={`Certificate for lot ${l.lot_number}`} onClick={() => pick(l, 'coa')}>Certificate</button>
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {selected && (
        <section className="card stack" id="lot-detail" aria-label={`Lot ${selected.lot_number}`}>
          <div className="page-head" style={{ margin: 0 }}>
            <div>
              <h2 style={{ margin: 0 }}>Lot {selected.lot_number}</h2>
              <p className="muted" style={{ margin: 0 }}>{lookups.itemName(selected.item_id)}</p>
            </div>
            <Segmented label="Lot view" value={tab} onChange={setTab} options={[
              { value: 'trace', label: 'Recall trace' }, { value: 'coa', label: 'Certificate of analysis' }
            ]} />
          </div>
          {tab === 'trace' ? <Trace lot={selected} canEdit={!!canEdit} onChanged={load} /> : <Coa lot={selected} canEdit={!!canEdit} />}
        </section>
      )}

      {batchOpen && <BatchForm lookups={lookups} lots={lots || []} onClose={() => setBatchOpen(false)} onSaved={load} />}
    </div>
  );
}

function Trace({ lot, canEdit, onChanged }: { lot: any; canEdit: boolean; onChanged: () => void }) {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [selling, setSelling] = useState(false);
  const load = async () => {
    try {
      setData(await rpc('mfg', 'recall_trace', { p_lot: lot.id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { setData(null); load(); }, [lot.id]);

  if (error) return <ErrorNotice message={error} onRetry={() => load()} />;
  if (!data) return <SkeletonTable rows={3} columns={4} />;

  const csv = () => {
    const lines = [['Customer', 'Email', 'Phone', 'Invoice', 'Date', 'Lot', 'Item', 'Quantity']]
      .concat((data.shipments || []).map((x: any) => [x.customer, x.email, x.phone, x.invoice_number, x.invoice_date, x.lot_number, x.item, x.quantity]));
    const body = lines.map((r) => r.map((v: any) => `"${String(v ?? '').replace(/"/g, '""')}"`).join(',')).join('\n');
    const link = document.createElement('a');
    link.href = URL.createObjectURL(new Blob([body], { type: 'text/csv' }));
    link.download = `recall-${data.lot.lot_number}.csv`;
    link.click();
  };

  return (
    <div className="stack">
      <div className={s.tiles}>
        <div className={s.tile}><span className={s.tileLabel}>Customers to contact</span><span className={s.tileValue}>{data.customers.length}</span></div>
        <div className={s.tile}><span className={s.tileLabel}>Units shipped</span><span className={s.tileValue}>{qty(data.units_shipped)}</span></div>
        <div className={s.tile}><span className={s.tileLabel}>Lots made from it</span><span className={s.tileValue}>{data.forward_lots.length}</span></div>
        <div className={s.tile}><span className={s.tileLabel}>Input lots</span><span className={s.tileValue}>{data.backward.length}</span></div>
      </div>
      <div className={s.toolbar}>
        {data.shipments.length > 0 && <button type="button" onClick={csv}>Download customer list</button>}
        <button type="button" className="no-print" onClick={() => window.print()}>Print</button>
        {canEdit && <button type="button" onClick={() => setSelling(true)}>Record a sale from this lot</button>}
        {data.made_on?.length > 0 && <span className={s.toolbarEnd}>Made on {data.made_on.map((m: any) => m.order).join(', ')}</span>}
      </div>

      <h3 style={{ margin: 0 }}>Forward: who has it</h3>
      {data.shipments.length === 0 ? <p className="muted">Nothing from this lot (or lots made from it) has been sold yet.</p> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Customer</th><th>Invoice</th><th className={s.hideSm}>Lot</th><th className="num">Quantity</th></tr></thead>
            <tbody>
              {data.shipments.map((x: any, i: number) => (
                <tr key={i}>
                  <td className="wrap"><div className={s.name}><strong>{x.customer || 'Unknown customer'}</strong><span className={s.ref}>{[x.email, x.phone].filter(Boolean).join(' · ')}</span></div></td>
                  <td>{x.invoice_number} <span className="muted">{formatDate(x.invoice_date)}</span></td>
                  <td className={s.hideSm}>{x.lot_number} <span className="muted">{x.item}</span></td>
                  <td className="num">{qty(x.quantity)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {data.forward_lots.length > 0 && (
        <p className="muted">Made into: {data.forward_lots.map((l: any) => `${l.lot_number} (${l.item}, ${qty(l.on_hand)} still on hand)`).join(', ')}</p>
      )}

      <h3 style={{ margin: 0 }}>Backward: where it came from</h3>
      {data.backward.length === 0 ? <p className="muted">No input lots are recorded for this lot. Bought-in lots show their supplier below once received through a purchase order.</p> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Input lot</th><th className={s.hideSm}>Went into</th><th className="num">Used</th><th>Supplier</th></tr></thead>
            <tbody>
              {data.backward.map((x: any, i: number) => (
                <tr key={i}>
                  <td className="wrap"><div className={s.name}><strong>{x.lot_number}</strong><span className={s.ref}>{x.item}</span></div></td>
                  <td className={s.hideSm}>{x.into_lot}</td>
                  <td className="num">{qty(x.quantity)}</td>
                  <td className="wrap">{x.supplier ? <div className={s.name}><strong>{x.supplier}</strong><span className={s.ref}>{[x.po, x.receipt, x.supplier_email].filter(Boolean).join(' · ')}</span></div> : <span className="muted">Not received on a purchase order</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {selling && <SaleForm lot={lot} onClose={() => setSelling(false)} onSaved={async () => { await load(); onChanged(); }} />}
    </div>
  );
}

function SaleForm({ lot, onClose, onSaved }: { lot: any; onClose: () => void; onSaved: () => void }) {
  const [invoices, setInvoices] = useState<any[]>([]);
  const [invoice, setInvoice] = useState('');
  const [count, setCount] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => { api.get('/api/accounting/invoices').then((list) => setInvoices(Array.isArray(list) ? list : [])).catch(() => setInvoices([])); }, []);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        await rpc('mfg', 'record_lot_sale', { p_lot: lot.id, p_invoice: invoice, p_quantity: Number(count) });
        toast.success('Sale linked to the lot', { detail: `Lot ${lot.lot_number}` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Sold from lot ${lot.lot_number}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">Link the invoice that shipped units from this lot, so a recall can find the customer. The invoice has already taken the stock.</p>
        <div className="form-grid">
          <label>Invoice
            <select required value={invoice} onChange={(e) => setInvoice(e.target.value)}>
              <option value="">Choose an invoice</option>
              {invoices.map((i) => <option key={i.id} value={i.id}>{i.invoice_number} · {i.customer_name || ''}</option>)}
            </select>
          </label>
          <label>How many<input required type="number" min={1} max={lot.quantity} value={count} onChange={(e) => setCount(e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>Link sale</button></div>
      </form>
    </Modal>
  );
}

function BatchForm({ lookups, lots, onClose, onSaved }: { lookups: any; lots: any[]; onClose: () => void; onSaved: () => void }) {
  const [orders, setOrders] = useState<any[]>([]);
  const [components, setComponents] = useState<any[]>([]);
  const [form, setForm] = useState({ order: '', lot_number: '', expiry: '', quantity: '' });
  const [inputs, setInputs] = useState<{ lot_id: string; quantity: string }[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => {
    rows('mfg', 'orders', (q) => q.gt('produced', 0).order('created_at', { ascending: false }).limit(200)).then(setOrders).catch(() => setOrders([]));
  }, []);
  useEffect(() => {
    if (!form.order) { setComponents([]); return; }
    rows('mfg', 'order_components', (q) => q.eq('order_id', form.order)).then(setComponents).catch(() => setComponents([]));
  }, [form.order]);
  const order = orders.find((o) => o.id === form.order);
  const usable = lots.filter((l) => l.quantity > 0 && components.some((c) => c.item_id === l.item_id));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        const made = await rpc<any>('mfg', 'record_batch', {
          p_order: form.order, p_lot_number: form.lot_number, p_expiry: form.expiry || null, p_quantity: Number(form.quantity),
          p_inputs: inputs.filter((i) => i.lot_id && i.quantity)
        });
        toast.success(`Lot ${form.lot_number} saved`, { detail: `${made.inputs} input lots linked` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="Put made items into a lot" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Manufacturing order
            <select required value={form.order} onChange={(e) => setForm({ ...form, order: e.target.value })}>
              <option value="">Choose an order</option>
              {orders.map((o) => <option key={o.id} value={o.id}>{ref('MO', o.number)} · {lookups.itemName(o.item_id)} · {qty(o.produced)} made</option>)}
            </select>
          </label>
          <label>Lot number<input required maxLength={60} value={form.lot_number} onChange={(e) => setForm({ ...form, lot_number: e.target.value })} /></label>
          <label>How many in this lot<input required type="number" min={1} max={order?.produced} value={form.quantity} onChange={(e) => setForm({ ...form, quantity: e.target.value })} /></label>
          <label>Expiry date (optional)<input type="date" value={form.expiry} onChange={(e) => setForm({ ...form, expiry: e.target.value })} /></label>
        </div>
        {form.order && (
          <div className="stack" style={{ marginTop: 12 }}>
            <strong>Input lots used</strong>
            {usable.length === 0 && <p className="muted">None of this order&apos;s materials have lots in stock. You can still save the lot.</p>}
            {inputs.map((row, i) => (
              <div key={i} className="form-grid">
                <label>Lot
                  <select value={row.lot_id} onChange={(e) => setInputs(inputs.map((r, j) => (j === i ? { ...r, lot_id: e.target.value } : r)))}>
                    <option value="">Choose</option>
                    {usable.map((l) => <option key={l.id} value={l.id}>{l.lot_number} · {lookups.itemName(l.item_id)} · {qty(l.quantity)} left</option>)}
                  </select>
                </label>
                <label>Used<input type="number" min={1} value={row.quantity} onChange={(e) => setInputs(inputs.map((r, j) => (j === i ? { ...r, quantity: e.target.value } : r)))} /></label>
              </div>
            ))}
            {usable.length > 0 && <div><button type="button" onClick={() => setInputs([...inputs, { lot_id: '', quantity: '' }])}>Add an input lot</button></div>}
          </div>
        )}
        <ErrorNotice message={error} />
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>Save lot</button></div>
      </form>
    </Modal>
  );
}

function Coa({ lot, canEdit }: { lot: any; canEdit: boolean }) {
  const [coa, setCoa] = useState<any>(null);
  const [values, setValues] = useState<Record<string, string>>({});
  const [specOpen, setSpecOpen] = useState<any>(null);
  const [specs, setSpecs] = useState<any[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [c, sp] = await Promise.all([rpc('mfg', 'lot_coa', { p_lot: lot.id }), rows('mfg', 'coa_specs', (q) => q.eq('item_id', lot.item_id).order('position'))]);
      setCoa(c);
      setSpecs(sp);
      const v: Record<string, string> = {};
      (c.tests || []).forEach((t: any) => { v[t.spec_id] = text(t.kind === 'range' ? t.value : t.text_value); });
      setValues(v);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { setCoa(null); load(); }, [lot.id]);

  const save = () => run(async () => {
    try {
      const results = (coa.tests || []).map((t: any) => (t.kind === 'range' ? { spec_id: t.spec_id, value: values[t.spec_id] || '' } : { spec_id: t.spec_id, text_value: values[t.spec_id] || '' }));
      const res = await rpc<any>('mfg', 'record_coa_results', { p_lot: lot.id, p_results: results });
      toast.success('Results saved', { detail: VERDICT[res.coa.verdict]?.[0] });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  if (error) return <ErrorNotice message={error} onRetry={() => load()} />;
  if (!coa) return <SkeletonTable rows={3} columns={4} />;
  const limit = (t: any) => (t.kind === 'text' ? t.expected : [t.min_value != null && `min ${t.min_value}`, t.max_value != null && `max ${t.max_value}`].filter(Boolean).join(' · ')) + (t.unit ? ` ${t.unit}` : '');

  return (
    <div className="stack">
      <div className={`${s.toolbar} no-print`}>
        <span className={VERDICT[coa.verdict]?.[1]}>{VERDICT[coa.verdict]?.[0]}</span>
        {canEdit && <button type="button" onClick={() => setSpecOpen({})}>Add a test for this item</button>}
        {coa.total > 0 && <button type="button" onClick={() => window.print()}>Print certificate</button>}
        {canEdit && coa.total > 0 && <button type="button" disabled={busy} aria-busy={busy || undefined} onClick={save}>{busy ? 'Saving…' : 'Save results'}</button>}
      </div>
      {coa.total === 0 ? (
        <EmptyState compact icon="manufacturing" title="No tests for this item yet" line="Add the tests a lot must pass, like pH, moisture or appearance. Results are checked against the limits for you."
          action={canEdit ? { label: 'Add a test', onClick: () => setSpecOpen({}) } : undefined} />
      ) : (
        <div className="coa-print">
          <div className="print-only" style={{ marginBottom: 12 }}>
            <h2 style={{ margin: 0 }}>Certificate of analysis</h2>
            <p style={{ margin: 0 }}>{coa.company}</p>
          </div>
          <p style={{ margin: '0 0 8px' }}>
            <strong>{coa.item?.name}</strong>{coa.item?.sku ? ` · ${coa.item.sku}` : ''} · Lot <strong>{coa.lot.lot_number}</strong>
            {coa.made_on ? ` · Made ${formatDate(coa.made_on)}` : ` · Received ${formatDate(coa.lot.received_on)}`}
            {coa.lot.expiry_date ? ` · Expires ${formatDate(coa.lot.expiry_date)}` : ''}
          </p>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Test</th><th className={s.hideSm}>Method</th><th>Limit</th><th>Result</th><th>Verdict</th></tr></thead>
              <tbody>
                {coa.tests.map((t: any) => (
                  <tr key={t.spec_id}>
                    <td className="wrap"><strong>{t.name}</strong>{canEdit && <button type="button" className="link no-print" style={{ marginLeft: 6 }} aria-label={`Edit test ${t.name}`} onClick={() => setSpecOpen(specs.find((x) => x.id === t.spec_id))}>Edit</button>}</td>
                    <td className={`wrap ${s.hideSm}`}>{t.method || <span className="muted">—</span>}</td>
                    <td>{limit(t)}</td>
                    <td>
                      {canEdit ? (
                        <input className="no-print" aria-label={`Result for ${t.name}`} inputMode={t.kind === 'range' ? 'decimal' : 'text'} value={values[t.spec_id] || ''}
                          onChange={(e) => setValues({ ...values, [t.spec_id]: e.target.value })} style={{ maxWidth: 160 }} />
                      ) : null}
                      <span className={canEdit ? 'print-only' : ''}>{t.kind === 'range' ? text(t.value) : text(t.text_value)} {t.kind === 'range' && t.value != null ? t.unit || '' : ''}</span>
                    </td>
                    <td>{t.passed == null ? <span className="muted">Not tested</span> : t.passed ? <span className={s.good}>✓ Pass</span> : <span className={s.bad}>✕ Fail</span>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <p style={{ marginTop: 12 }}><strong>Overall: {VERDICT[coa.verdict]?.[0]}</strong>{coa.tested_last ? ` · Last tested ${formatDate(coa.tested_last)}` : ''}</p>
        </div>
      )}
      <style jsx global>{`
        .print-only { display: none; }
        @media print { .print-only { display: inline; } h2.print-only, div.print-only { display: block; } }
      `}</style>
      {specOpen && <SpecForm itemId={lot.item_id} spec={specOpen.id ? specOpen : undefined} onClose={() => setSpecOpen(null)} onSaved={load} />}
    </div>
  );
}

function SpecForm({ itemId, spec, onClose, onSaved }: { itemId: string; spec?: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    name: text(spec?.name), method: text(spec?.method), unit: text(spec?.unit), kind: spec?.kind || 'range',
    min_value: text(spec?.min_value), max_value: text(spec?.max_value), expected: text(spec?.expected), active: spec ? spec.active : true
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        await rpc('mfg', 'save_coa_spec', { p_id: spec?.id || null, p_data: { ...form, item_id: itemId } });
        toast.success('Test saved', { detail: form.name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={spec ? 'Edit test' : 'New test'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Test name<input required value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder="pH" /></label>
          <label>Method (optional)<input value={form.method} onChange={(e) => setForm({ ...form, method: e.target.value })} placeholder="USP 791" /></label>
          <label>Result is
            <select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })}>
              <option value="range">A number within limits</option>
              <option value="text">A word that must match</option>
            </select>
          </label>
          {form.kind === 'range' ? (
            <>
              <label>Lowest allowed<input inputMode="decimal" value={form.min_value} onChange={(e) => setForm({ ...form, min_value: e.target.value })} /></label>
              <label>Highest allowed<input inputMode="decimal" value={form.max_value} onChange={(e) => setForm({ ...form, max_value: e.target.value })} /></label>
              <label>Unit (optional)<input value={form.unit} onChange={(e) => setForm({ ...form, unit: e.target.value })} placeholder="%" /></label>
            </>
          ) : (
            <label>Expected result<input required value={form.expected} onChange={(e) => setForm({ ...form, expected: e.target.value })} placeholder="Clear" /></label>
          )}
          {spec && <label><input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} /> Still in use</label>}
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>Save test</button></div>
      </form>
    </Modal>
  );
}

