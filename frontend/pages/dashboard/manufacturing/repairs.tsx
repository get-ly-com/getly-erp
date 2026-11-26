import Link from 'next/link';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import ManufacturingNav from '@/components/ManufacturingNav';
import { Attention, withCount, ItemSelect, Lookups, REPAIR_STATUS, Status, qty, ref, text, useLookups } from '@/components/MfgKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/manufacturing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function ManufacturingRepairs() {
  return <AppShell><RepairsApp /></AppShell>;
}

const OPEN = ['quote', 'approved', 'in_repair', 'repaired'];
const FILTERS = [
  { key: 'open', label: 'Open' },
  { key: 'quote', label: 'Quotes' },
  { key: 'in_repair', label: 'In repair' },
  { key: 'repaired', label: 'Ready' },
  { key: 'all', label: 'All' }
];
// What can happen next, in the order the buttons show
const NEXT: Record<string, { action: string; label: string; primary?: boolean; danger?: boolean }[]> = {
  quote: [{ action: 'approve', label: 'Customer approved', primary: true }, { action: 'start', label: 'Start repair' }, { action: 'cancel', label: 'Cancel', danger: true }],
  approved: [{ action: 'start', label: 'Start repair', primary: true }, { action: 'cancel', label: 'Cancel', danger: true }],
  in_repair: [{ action: 'finish', label: 'Mark repaired', primary: true }, { action: 'cancel', label: 'Cancel', danger: true }],
  repaired: [{ action: 'invoice', label: 'Send to invoice', primary: true }, { action: 'close', label: 'Close without invoice' }]
};
const DONE_WORDS: Record<string, string> = {
  approve: 'Quote approved', start: 'Repair started', finish: 'Marked repaired', invoice: 'Invoice drafted', close: 'Repair closed', cancel: 'Repair cancelled'
};

const lineTotal = (l: any) => Number(l.quantity || 0) * Number(l.unit_price || 0);

function RepairsApp() {
  const canEdit = useAccount()?.canEdit;
  const lookups = useLookups();
  const [repairs, setRepairs] = useState<any[] | null>(null);
  const [lines, setLines] = useState<any[]>([]);
  const [customers, setCustomers] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [show, setShow] = useState('open');
  const [search, setSearch] = useState('');
  const [openId, setOpenId] = useState<string | null>(null);
  const [form, setForm] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [r, l] = await Promise.all([
        rows('mfg', 'repairs', (q) => q.order('created_at', { ascending: false }).limit(500)),
        rows('mfg', 'repair_lines', (q) => q.order('position'))
      ]);
      setRepairs(r);
      setLines(l);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
    api.get('/api/accounting/customers').then((list) => setCustomers(Array.isArray(list) ? list : [])).catch(() => setCustomers([]));
  }, []);

  const customerName = (id: string) => customers.find((c) => c.id === id)?.name || 'Customer';
  const linesOf = (id: string) => lines.filter((l) => l.repair_id === id);
  const totalOf = (r: any) => (r.under_warranty ? 0 : linesOf(r.id).reduce((sum, l) => sum + lineTotal(l), 0));

  const shown = useMemo(() => {
    const words = search.trim().toLowerCase();
    return (repairs || [])
      .filter((r) => show === 'all' || (show === 'open' ? OPEN.includes(r.status) : show === 'quote' ? ['quote', 'approved'].includes(r.status) : r.status === show))
      .filter((r) => !words || `${ref('RO', r.number)} ${r.product_name || ''} ${r.serial || ''} ${customerName(r.customer_id)}`.toLowerCase().includes(words));
  }, [repairs, show, search, customers]);

  const all = repairs || [];
  const quotes = all.filter((r) => r.status === 'quote');
  const inRepair = all.filter((r) => r.status === 'in_repair' || r.status === 'approved');
  const ready = all.filter((r) => r.status === 'repaired');
  const late = all.filter((r) => ['quote', 'approved', 'in_repair'].includes(r.status) && r.promised_date && r.promised_date < today());
  const repair = all.find((r) => r.id === openId);
  const countFor = (key: string) => key === 'all' ? all.length : key === 'open' ? all.filter((r) => OPEN.includes(r.status)).length
    : key === 'quote' ? all.filter((r) => ['quote', 'approved'].includes(r.status)).length : all.filter((r) => r.status === key).length;
  const clear = () => { setShow('open'); setSearch(''); };

  const act = (r: any, action: string) => run(async () => {
    if (action === 'cancel' && !(await confirmDialog(`Cancel ${ref('RO', r.number)}?`))) return;
    if (action === 'finish' && linesOf(r.id).some((l) => l.kind === 'part') && !(await confirmDialog('The parts on this repair will be taken out of stock. Continue?'))) return;
    try {
      const out = await rpc<any>('mfg', 'repair_action', { p_id: r.id, p_action: action });
      toast.success(DONE_WORDS[action], {
        detail: action === 'invoice' ? `${out.invoice_number || 'Draft invoice'} for ${money(out.amount)} is waiting in Accounting`
          : action === 'finish' && Number(out.parts_cost) ? `Parts used cost ${money(out.parts_cost)}` : `${ref('RO', r.number)} ${r.product_name || ''}`
      });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  return (
    <div className={`stack ${s.page}`}>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Repairs</h1>
          <p className="muted">Take in customers’ products, quote the work, track the repair, then invoice it or cover it under warranty.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setForm({})}><Icon name="plus" size={16} /> New repair</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />
      <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'repair' : 'repairs'} shown</p>

      {repairs && (
        <Attention tone={late.length ? 'danger' : 'warn'} items={[
          ...late.map((r) => ({ key: `l-${r.id}`, tag: 'Past promised date', text: <>{ref('RO', r.number)} · {r.product_name || 'Product'} for {customerName(r.customer_id)} · promised {formatDate(r.promised_date)}</>, onClick: () => setOpenId(r.id), action: 'Open' })),
          ...ready.map((r) => ({ key: `r-${r.id}`, tag: 'Ready to hand back', text: <>{ref('RO', r.number)} · {r.product_name || 'Product'} for {customerName(r.customer_id)}{r.under_warranty ? ' · warranty' : ` · ${money(totalOf(r))} to invoice`}</>, onClick: () => setOpenId(r.id), action: 'Open' }))
        ]} />
      )}

      {!repairs ? (error ? null : <SkeletonStats count={4} />) : (
        <div className={s.tiles}>
          <button type="button" className={s.tile} onClick={() => setShow('quote')}>
            <span className={s.tileLabel}><Icon name="quote" size={15} /> Waiting for approval</span>
            <span className={s.tileValue}>{quotes.length}</span>
            <span className={s.tileNote}>{money(quotes.reduce((sum, r) => sum + totalOf(r), 0))} quoted</span>
          </button>
          <button type="button" className={`${s.tile} ${late.length ? s.tileBad : ''}`} onClick={() => setShow('in_repair')}>
            <span className={s.tileLabel}><Icon name="settings" size={15} /> In the workshop</span>
            <span className={s.tileValue}>{inRepair.length}</span>
            <span className={s.tileNote}>{late.length ? <span className={s.late}>{late.length} past the promised date</span> : 'All on time'}</span>
          </button>
          <button type="button" className={`${s.tile} ${ready.length ? s.tileGood : ''}`} onClick={() => setShow('repaired')}>
            <span className={s.tileLabel}><Icon name="check" size={15} /> Ready to hand back</span>
            <span className={s.tileValue}>{ready.length}</span>
            <span className={s.tileNote}>{money(ready.reduce((sum, r) => sum + totalOf(r), 0))} to invoice</span>
          </button>
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="invoice" size={15} /> Invoiced</span>
            <span className={s.tileValue}>{all.filter((r) => r.status === 'invoiced').length}</span>
            <span className={s.tileNote}>{all.filter((r) => r.under_warranty).length} under warranty</span>
          </div>
        </div>
      )}

      <div className={s.toolbar}>
        <input type="search" aria-label="Search repairs" placeholder="Search by customer, product or serial" value={search} onChange={(e) => setSearch(e.target.value)} />
        <Segmented label="Show repairs" value={show} onChange={setShow}
          options={FILTERS.map((f) => ({ value: f.key, label: withCount(f.label, repairs ? countFor(f.key) : undefined) }))} />
        {(search || show !== 'open') && <button type="button" className="ghost small" onClick={clear}>Clear filters</button>}
        {repairs && <span className={s.toolbarEnd}>{shown.length} of {all.length}</span>}
      </div>

      {!repairs ? (error ? null : <SkeletonTable rows={4} columns={5} />) : all.length === 0 ? (
        <div className="card">
          <EmptyState icon="settings" title="No repairs yet" line="When a customer brings something in, log it here with what is wrong. Add parts and labour to quote it."
            action={canEdit ? { label: 'New repair', onClick: () => setForm({}) } : undefined} />
        </div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another word or show all repairs." action={{ label: 'Clear filters', onClick: () => { setShow('all'); setSearch(''); } }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Repair</th><th className={s.hideSm}>Customer</th><th>Status</th><th className={s.hideSm}>Promised</th><th className="num">Total</th></tr></thead>
            <tbody>
              {shown.map((r) => {
                const isLate = ['quote', 'approved', 'in_repair'].includes(r.status) && r.promised_date && r.promised_date < today();
                return (
                  <tr key={r.id} className={s.clickRow} onClick={() => setOpenId(r.id)}>
                    <td className="wrap">
                      <div className={s.name}>
                        <button type="button" className="link" style={{ textAlign: 'left', fontWeight: 600 }} onClick={(e) => { e.stopPropagation(); setOpenId(r.id); }}>{r.product_name || 'Product'}</button>
                        <span className={s.ref}>{ref('RO', r.number)}{r.serial ? ` · ${r.serial}` : ''}</span>
                      </div>
                    </td>
                    <td className={`wrap ${s.hideSm}`}>{customerName(r.customer_id)}</td>
                    <td><Status map={REPAIR_STATUS} value={r.status} />{r.under_warranty && <span className="badge info" style={{ marginLeft: 6 }}>Warranty</span>}</td>
                    <td className={s.hideSm}>{r.promised_date ? <span className={isLate ? s.late : ''}>{isLate ? 'Late · ' : ''}{formatDate(r.promised_date)}</span> : <span className="muted">—</span>}</td>
                    <td className="num">{r.under_warranty ? <span className="muted">Free</span> : money(totalOf(r))}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      <Drawer open={!!repair} onClose={() => setOpenId(null)} width={560}
        title={repair ? repair.product_name || 'Repair' : ''}
        subtitle={repair ? `${ref('RO', repair.number)} · ${customerName(repair.customer_id)}` : undefined}
        footer={repair && canEdit && (NEXT[repair.status] || ['quote', 'approved', 'in_repair'].includes(repair.status)) ? (
          <div className="row-actions" style={{ flexWrap: 'wrap', justifyContent: 'flex-start' }}>
            {(NEXT[repair.status] || []).map((n) => (
              <button key={n.action} type="button" disabled={busy} aria-busy={busy || undefined} className={n.primary ? 'primary' : n.danger ? 'danger' : ''} onClick={() => act(repair, n.action)}>{n.label}</button>
            ))}
            {['quote', 'approved', 'in_repair'].includes(repair.status) && <button type="button" onClick={() => setForm({ ...repair, lines: linesOf(repair.id) })}>Edit</button>}
          </div>
        ) : undefined}>
        {repair && (
          <>
            <section className={s.drawerSection}>
              <Status map={REPAIR_STATUS} value={repair.status} />
              <dl className={s.kv}>
                {repair.serial && <><dt>Serial</dt><dd>{repair.serial}</dd></>}
                <dt>Problem</dt><dd>{repair.problem}</dd>
                {repair.diagnosis && <><dt>Diagnosis</dt><dd>{repair.diagnosis}</dd></>}
                <dt>Warranty</dt><dd>{repair.under_warranty ? `Covered${repair.warranty_until ? ` until ${formatDate(repair.warranty_until)}` : ''}, so the customer pays nothing` : 'Not covered'}</dd>
                {repair.promised_date && <><dt>Promised</dt><dd>{formatDate(repair.promised_date)}</dd></>}
                <dt>Taken in</dt><dd>{formatDate(repair.created_at)}</dd>
                {repair.invoice_id && <><dt>Invoice</dt><dd><Link href="/dashboard/accounting">Open Accounting</Link></dd></>}
              </dl>
            </section>
            <section className={s.drawerSection}>
              <h3>Parts and labour</h3>
              {linesOf(repair.id).length === 0 ? <p className="muted">Nothing added yet. Edit the repair to quote parts and labour.</p> : (
                <div className={s.costs}>
                  {linesOf(repair.id).map((l) => (
                    <div key={l.id} className={s.costRow}>
                      <span>{l.kind === 'part' ? 'Part · ' : ''}{l.description} <span className="muted">× {qty(l.quantity)}{l.kind === 'labour' ? ' h' : ''}</span></span>
                      <span>{money(lineTotal(l))}</span>
                    </div>
                  ))}
                  <div className={`${s.costRow} ${s.total}`}><span>{repair.under_warranty ? 'Customer pays (warranty)' : 'Total'}</span><span>{money(totalOf(repair))}</span></div>
                  {Number(repair.parts_cost) > 0 && <div className={s.costRow}><span className="muted">Parts cost you</span><span className="muted">{money(repair.parts_cost)}</span></div>}
                </div>
              )}
            </section>
          </>
        )}
      </Drawer>

      {form && <RepairForm repair={form.id ? form : undefined} lookups={lookups} customers={customers} onClose={() => setForm(null)} onSaved={async (id) => { await load(); setOpenId(id); }} />}
    </div>
  );
}

type Line = { kind: string; item_id: string; description: string; quantity: string; unit_price: string };

function RepairForm({ repair, lookups, customers, onClose, onSaved }: { repair?: any; lookups: Lookups; customers: any[]; onClose: () => void; onSaved: (id: string) => void }) {
  const [form, setForm] = useState({
    customer_id: text(repair?.customer_id), item_id: text(repair?.item_id), product_name: text(repair?.product_name), serial: text(repair?.serial),
    problem: text(repair?.problem), diagnosis: text(repair?.diagnosis), under_warranty: !!repair?.under_warranty, warranty_until: text(repair?.warranty_until),
    location_id: text(repair?.location_id), promised_date: text(repair?.promised_date)
  });
  const [lines, setLines] = useState<Line[]>((repair?.lines || []).map((l: any) => ({
    kind: l.kind, item_id: text(l.item_id), description: text(l.description), quantity: String(Number(l.quantity)), unit_price: String(Number(l.unit_price))
  })));
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const setLine = (n: number, patch: Partial<Line>) => setLines((all) => all.map((l, i) => (i === n ? { ...l, ...patch } : l)));
  const total = lines.reduce((sum, l) => sum + lineTotal(l), 0);
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const id = await rpc<string>('mfg', 'save_repair', {
          p_id: repair?.id || null,
          p_data: {
            ...form, item_id: form.item_id || null, location_id: form.location_id || null, warranty_until: form.warranty_until || null,
            promised_date: form.promised_date || null, under_warranty: form.under_warranty,
            lines: lines.map((l) => ({
              kind: l.kind, item_id: l.kind === 'part' ? l.item_id : null, description: l.description || null,
              quantity: String(Number(l.quantity) || 0), unit_price: String(Number(l.unit_price) || 0)
            }))
          }
        });
        toast.success(repair ? 'Repair saved' : 'Repair logged', { detail: form.product_name || lookups.itemName(form.item_id) });
        await onSaved(id);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={repair ? `Edit ${ref('RO', repair.number)}` : 'New repair'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Customer
            <select required value={form.customer_id} onChange={(e) => set('customer_id', e.target.value)}>
              <option value="">Choose a customer</option>
              {customers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
          </label>
          <ItemSelect items={lookups.items} value={form.item_id} onChange={(id) => set('item_id', id)} label="Product from your stock list" blank="Not one we sell" />
          <label>Or type the product<input maxLength={200} required={!form.item_id} placeholder="e.g. Espresso machine" value={form.product_name} onChange={(e) => set('product_name', e.target.value)} /></label>
          <label>Serial number<input maxLength={120} value={form.serial} onChange={(e) => set('serial', e.target.value)} /></label>
          <label>Promised for<input type="date" value={form.promised_date} onChange={(e) => set('promised_date', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>What is wrong<textarea required rows={2} maxLength={4000} value={form.problem} onChange={(e) => set('problem', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Diagnosis<textarea rows={2} maxLength={4000} value={form.diagnosis} onChange={(e) => set('diagnosis', e.target.value)} /></label>
          <label className={s.check}>
            <input type="checkbox" checked={form.under_warranty} onChange={(e) => set('under_warranty', e.target.checked)} /> Under warranty (no charge)
          </label>
          <label>Warranty until<input type="date" value={form.warranty_until} onChange={(e) => set('warranty_until', e.target.value)} /></label>
          <label>Parts come from
            <select value={form.location_id} onChange={(e) => set('location_id', e.target.value)}>
              <option value="">Main place</option>
              {lookups.locations.map((l) => <option key={l.id} value={l.id}>{l.name}</option>)}
            </select>
          </label>

          <fieldset className={s.fieldset}>
            <legend>Parts and labour</legend>
            <div className={s.lines}>
              {lines.map((line, n) => (
                <div key={n} className={`${s.line} ${s.lineRepair}`}>
                  <label>Type
                    <select value={line.kind} onChange={(e) => setLine(n, { kind: e.target.value, item_id: '' })}>
                      <option value="part">Part</option>
                      <option value="labour">Labour</option>
                    </select>
                  </label>
                  {line.kind === 'part' ? (
                    <ItemSelect items={lookups.items} value={line.item_id} label="Part" required
                      onChange={(id) => setLine(n, { item_id: id, description: lookups.itemName(id), unit_price: line.unit_price === '0' || !line.unit_price ? String(Number(lookups.item(id)?.price || 0)) : line.unit_price })} />
                  ) : (
                    <label>Work done<input maxLength={300} placeholder="Labour" value={line.description} onChange={(e) => setLine(n, { description: e.target.value })} /></label>
                  )}
                  <label>{line.kind === 'labour' ? 'Hours' : 'Qty'}<input type="number" required min={line.kind === 'labour' ? '0.01' : '1'} step={line.kind === 'labour' ? '0.25' : '1'} inputMode="decimal" value={line.quantity} onChange={(e) => setLine(n, { quantity: e.target.value })} /></label>
                  <label>{line.kind === 'labour' ? 'Rate' : 'Price'}<input type="number" min="0" step="0.01" inputMode="decimal" value={line.unit_price} onChange={(e) => setLine(n, { unit_price: e.target.value })} /></label>
                  <button type="button" className={s.iconButton} aria-label={`Remove line ${n + 1}`} onClick={() => setLines((all) => all.filter((_, i) => i !== n))}><Icon name="x" size={16} /></button>
                </div>
              ))}
              <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                <button type="button" className={s.addLine} onClick={() => setLines((all) => [...all, { kind: 'part', item_id: '', description: '', quantity: '1', unit_price: '0' }])}><Icon name="plus" size={14} /> Add part</button>
                <button type="button" className={s.addLine} onClick={() => setLines((all) => [...all, { kind: 'labour', item_id: '', description: 'Labour', quantity: '1', unit_price: '0' }])}><Icon name="plus" size={14} /> Add labour</button>
              </div>
            </div>
          </fieldset>
          <div className={s.estimate}>
            <span>Quote <strong>{money(form.under_warranty ? 0 : total)}</strong></span>
            {form.under_warranty && total > 0 && <span className="muted">({money(total)} covered by warranty)</span>}
          </div>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{repair ? 'Save' : 'Log repair'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
