import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import Modal from '@/components/Modal';
import ManufacturingNav from '@/components/ManufacturingNav';
import { Attention, ItemSelect, qty, ref, text, useLookups, withCount } from '@/components/MfgKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/manufacturing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function ManufacturingJobWork() {
  return <AppShell><JobWorkApp /></AppShell>;
}

const STATUS: Record<string, [string, string]> = {
  open: ['With subcontractor', 'badge scheduled'],
  returned: ['Returned', 'badge active'],
  billed: ['Billed', 'badge paid'],
  cancelled: ['Cancelled', 'badge inactive']
};
const KIND: Record<string, string> = { issue: 'Sent', return: 'Returned', wastage: 'Wasted', output: 'Finished pieces received' };

function JobWorkApp() {
  const canEdit = useAccount()?.canEdit;
  const lookups = useLookups();
  const [orders, setOrders] = useState<any[] | null>(null);
  const [vendors, setVendors] = useState<any[]>([]);
  const [form, setForm] = useState<any>(null);
  const [open, setOpen] = useState<any>(null);
  const [error, setError] = useState('');

  const load = async () => {
    try {
      setOrders(await rows('mfg', 'jobwork_orders', (q) => q.order('number', { ascending: false }).limit(300)));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => {
    load();
    api.get('/api/accounting/vendors').then((list) => setVendors(Array.isArray(list) ? list : [])).catch(() => setVendors([]));
  }, []);
  const vendorName = (id: string) => vendors.find((v) => v.id === id)?.name || 'Subcontractor';
  const [search, setSearch] = useState('');
  const [show, setShow] = useState<'open' | 'returned' | 'billed' | 'all'>('open');
  const all = orders || [];
  const words = search.trim().toLowerCase();
  const shown = all
    .filter((o) => show === 'all' || o.status === show)
    .filter((o) => !words || `${ref('JW', o.number)} ${o.process} ${vendorName(o.vendor_id)}`.toLowerCase().includes(words));
  const overdue = all.filter((o) => o.status === 'open' && o.due_date && o.due_date < today());
  const unbilled = all.filter((o) => o.status === 'returned' && !o.bill_id);
  const clear = () => { setSearch(''); setShow('open'); };

  return (
    <div className={`stack ${s.page}`}>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Job work</h1>
          <p className="muted">Send material to a subcontractor for stitching, dyeing, printing or finishing. Track what went out, what came back, the wastage, and their bill.</p>
        </div>
        {canEdit && <button type="button" className="primary" onClick={() => setForm({})}>New job work</button>}
      </div>
      <ErrorNotice message={error} onRetry={() => load()} />
      {orders && (
        <Attention tone={overdue.length ? 'danger' : 'warn'} items={[
          ...overdue.map((o) => ({ key: `o-${o.id}`, tag: 'Overdue', text: <>{ref('JW', o.number)} · {o.process} with {vendorName(o.vendor_id)} was due back {formatDate(o.due_date)}</>, onClick: () => setOpen(o), action: 'Open' })),
          ...unbilled.map((o) => ({ key: `b-${o.id}`, tag: 'Returned, not billed', text: <>{ref('JW', o.number)} · {o.process} from {vendorName(o.vendor_id)}</>, onClick: () => setOpen(o), action: 'Draft bill' }))
        ]} />
      )}
      {orders && orders.length > 0 && (
        <div className={s.toolbar}>
          <input type="search" aria-label="Search job work" placeholder="Search by number, work or subcontractor" value={search} onChange={(e) => setSearch(e.target.value)} />
          <Segmented label="Show job work" value={show} onChange={setShow} options={[
            { value: 'open', label: withCount('With subcontractor', all.filter((o) => o.status === 'open').length) },
            { value: 'returned', label: withCount('Returned', all.filter((o) => o.status === 'returned').length) },
            { value: 'billed', label: withCount('Billed', all.filter((o) => o.status === 'billed').length) },
            { value: 'all', label: withCount('All', all.length) }
          ]} />
          {(search || show !== 'open') && <button type="button" className="ghost small" onClick={clear}>Clear filters</button>}
          <span className={s.toolbarEnd} aria-live="polite">{shown.length} shown</span>
        </div>
      )}
      {orders === null ? <div className="card"><SkeletonTable rows={5} columns={5} /></div> : orders.length === 0 ? (
        <div className="card"><EmptyState icon="manufacturing" title="No job work yet" line="Create one when you hand material to a subcontractor. The material stays in your stock until it comes back or is written off as wastage."
          action={canEdit ? { label: 'New job work', onClick: () => setForm({}) } : undefined} /></div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another word or show all job work." action={{ label: 'Clear filters', onClick: () => { setSearch(''); setShow('all'); } }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Job work</th><th className={s.hideSm}>Subcontractor</th><th className={s.hideSm}>Sent</th><th>Due</th><th className={`num ${s.hideSm}`}>Pieces back</th><th>Status</th><th className={s.hideSm}><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {shown.map((o) => {
                const late = o.due_date && o.due_date < today() && o.status === 'open';
                return (
                <tr key={o.id} className={s.clickRow} onClick={() => setOpen(o)}>
                  <td className="wrap"><div className={s.name}><button type="button" className="link" style={{ textAlign: 'left', fontWeight: 600 }} onClick={(e) => { e.stopPropagation(); setOpen(o); }}>{o.process}</button><span className={s.ref}>{ref('JW', o.number)}{o.output_item_id ? ` · ${lookups.itemName(o.output_item_id)}` : ''}</span></div></td>
                  <td className={s.hideSm}>{vendorName(o.vendor_id)}</td>
                  <td className={s.hideSm}>{formatDate(o.issued_on)}</td>
                  <td><span className={late ? s.late : ''}>{late ? 'Overdue · ' : ''}{o.due_date ? formatDate(o.due_date) : '—'}</span></td>
                  <td className={`num ${s.hideSm}`}>{qty(o.received_qty)}{o.expected_qty ? <span className="muted"> of {qty(o.expected_qty)}</span> : ''}</td>
                  <td><span className={STATUS[o.status]?.[1]}>{STATUS[o.status]?.[0]}</span></td>
                  <td className={s.hideSm}><div className="row-actions"><button type="button" className="ghost" aria-label={`Open ${ref('JW', o.number)}`} onClick={(e) => { e.stopPropagation(); setOpen(o); }}>Open</button></div></td>
                </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      {form && <JobForm job={form.id ? form : undefined} vendors={vendors} lookups={lookups} onClose={() => setForm(null)} onSaved={load} />}
      {open && <JobDetail job={open} canEdit={!!canEdit} lookups={lookups} onEdit={() => { setForm(open); setOpen(null); }} onClose={() => setOpen(null)} onChanged={load} />}
    </div>
  );
}

function JobForm({ job, vendors, lookups, onClose, onSaved }: { job?: any; vendors: any[]; lookups: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    vendor_id: text(job?.vendor_id), process: text(job?.process), output_item_id: text(job?.output_item_id), expected_qty: text(job?.expected_qty ?? ''),
    rate: text(job?.rate ?? ''), allowed_wastage_pct: text(job?.allowed_wastage_pct ?? '2'), issued_on: text(job?.issued_on || today()), due_date: text(job?.due_date), note: text(job?.note)
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm((f) => ({ ...f, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        await rpc('mfg', 'save_jobwork', { p_id: job?.id || null, p_data: { ...form, output_item_id: form.output_item_id || null } });
        toast.success(job ? 'Job work saved' : 'Job work created', { detail: form.process });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={job ? `${ref('JW', job.number)} ${job.process}` : 'New job work'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Subcontractor
            <select required value={form.vendor_id} onChange={(e) => set('vendor_id', e.target.value)}>
              <option value="">Choose a supplier</option>
              {vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
            </select>
          </label>
          <label>Work to be done<input required maxLength={200} value={form.process} onChange={(e) => set('process', e.target.value)} placeholder="Stitching kurtas" /></label>
          <ItemSelect items={lookups.items} value={form.output_item_id} onChange={(id) => set('output_item_id', id)} label="What comes back (optional)" blank="Not a stock item" />
          <label>Pieces expected back<input type="number" min={0} value={form.expected_qty} onChange={(e) => set('expected_qty', e.target.value)} /></label>
          <label>Rate per piece<input inputMode="decimal" value={form.rate} onChange={(e) => set('rate', e.target.value)} /></label>
          <label>Allowed wastage %<input inputMode="decimal" value={form.allowed_wastage_pct} onChange={(e) => set('allowed_wastage_pct', e.target.value)} /></label>
          {!job && <label>Sent on<input type="date" value={form.issued_on} onChange={(e) => set('issued_on', e.target.value)} /></label>}
          <label>Due back<input type="date" value={form.due_date} onChange={(e) => set('due_date', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Note<textarea rows={2} maxLength={1000} value={form.note} onChange={(e) => set('note', e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy || undefined}>{job ? 'Save' : 'Create job work'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function JobDetail({ job, canEdit, lookups, onEdit, onClose, onChanged }: { job: any; canEdit: boolean; lookups: any; onEdit: () => void; onClose: () => void; onChanged: () => void }) {
  const [data, setData] = useState<any>(null);
  const [moves, setMoves] = useState<any[]>([]);
  const [move, setMove] = useState({ kind: 'issue', item_id: '', quantity: '', note: '' });
  const [error, setError] = useState('');
  const [confirm, setConfirm] = useState<'' | 'bill' | 'writeoff'>('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [d, m] = await Promise.all([rpc('mfg', 'jobwork_summary', { p_order: job.id }), rows('mfg', 'jobwork_moves', (q) => q.eq('order_id', job.id).order('created_at'))]);
      setData(d);
      setMoves(m);
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, [job.id]);
  const o = data?.order || job;
  const closed = o.status === 'billed' || o.status === 'cancelled';
  const unwritten = (data?.lines || []).reduce((n: number, l: any) => n + Number(l.unwritten_wastage || 0), 0);

  const record = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        await rpc('mfg', 'jobwork_move', { p_order: job.id, p_kind: move.kind, p_item: move.kind === 'output' ? null : move.item_id || null, p_quantity: Number(move.quantity), p_note: move.note || null });
        toast.success(`${KIND[move.kind]}: ${move.quantity}`);
        setMove({ ...move, quantity: '', note: '' });
        await load();
        onChanged();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const act = (what: 'bill' | 'writeoff') => run(async () => {
    try {
      if (what === 'bill') {
        const b = await rpc<any>('mfg', 'bill_jobwork', { p_order: job.id });
        toast.success('Bill drafted', { detail: `${b.bill_number || 'Draft bill'} for ${money(b.amount)} is waiting in Accounting for approval` });
      } else {
        const w = await rpc<any>('mfg', 'write_off_jobwork_wastage', { p_order: job.id });
        toast.success('Wastage written off', { detail: `${w.items} materials, ${money(w.cost)} booked as a stock adjustment` });
      }
      setConfirm('');
      await load();
      onChanged();
    } catch (err: any) {
      setConfirm('');
      setError(err.message);
    }
  });
  const setStatus = (status: string) => run(async () => {
    try {
      await rpc('mfg', 'set_jobwork_status', { p_order: job.id, p_status: status });
      await load();
      onChanged();
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <Modal title={`${ref('JW', o.number)} ${o.process}`} onClose={onClose}>
      {!data ? <SkeletonTable rows={3} columns={5} /> : (
        <div className="stack">
          <p style={{ margin: 0 }}>
            <strong>{data.vendor}</strong> · <span className={STATUS[o.status]?.[1]}>{STATUS[o.status]?.[0]}</span>
            {data.output_item ? ` · makes ${data.output_item}` : ''} · {qty(o.received_qty)}{o.expected_qty ? ` of ${qty(o.expected_qty)}` : ''} pieces back
          </p>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Material</th><th className={`num ${s.hideSm}`}>Sent</th><th className={`num ${s.hideSm}`}>Returned</th><th className="num">Wasted</th><th className="num">Still with them</th></tr></thead>
              <tbody>
                {data.lines.length === 0 ? <tr><td colSpan={5} className="muted">No material sent yet.</td></tr> : data.lines.map((l: any) => (
                  <tr key={l.item_id}>
                    <td>{l.item}</td>
                    <td className={`num ${s.hideSm}`}>{qty(l.issued)}</td>
                    <td className={`num ${s.hideSm}`}>{qty(l.returned)}</td>
                    <td className="num"><span className={l.over_allowance ? s.bad : ''}>{qty(l.wastage)} ({l.wastage_pct}%){l.over_allowance ? ' · over limit' : ''}</span></td>
                    <td className="num"><strong>{qty(l.with_subcontractor)}</strong></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          {data.lines.some((l: any) => l.over_allowance) && <p className={s.bad} style={{ margin: 0 }}>Wastage is above the {o.allowed_wastage_pct}% allowed. You may want to deduct it from their bill.</p>}

          {canEdit && !closed && (
            <form onSubmit={record} className="form-grid">
              <label>What happened
                <select value={move.kind} onChange={(e) => setMove({ ...move, kind: e.target.value })}>
                  {Object.entries(KIND).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                </select>
              </label>
              {move.kind !== 'output' && <ItemSelect items={lookups.items} value={move.item_id} onChange={(id) => setMove({ ...move, item_id: id })} label="Material" required />}
              <label>Quantity<input required type="number" min={1} value={move.quantity} onChange={(e) => setMove({ ...move, quantity: e.target.value })} /></label>
              <label>Note<input maxLength={300} value={move.note} onChange={(e) => setMove({ ...move, note: e.target.value })} placeholder="Challan number" /></label>
              <div className="form-actions" style={{ gridColumn: '1 / -1' }}><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Record'}</button></div>
            </form>
          )}

          {moves.length > 0 && (
            <details>
              <summary>History ({moves.length})</summary>
              <ul>{moves.map((m) => <li key={m.id}>{formatDate(m.created_at)} · {KIND[m.kind]} {qty(m.quantity)} {lookups.itemName(m.item_id)}{m.note ? ` · ${m.note}` : ''}{m.written_off ? ' · written off' : ''}</li>)}</ul>
            </details>
          )}

          <div className="card" style={{ padding: 12 }}>
            <strong>Job-work bill</strong>
            <p style={{ margin: '4px 0' }}>{qty(o.received_qty)} pieces × {money(o.rate)} = <strong>{money(data.bill_amount)}</strong>{data.bill_number ? ` · ${data.bill_number} drafted` : ''}</p>
            <div className={s.toolbar}>
              <button type="button" onClick={() => window.print()}>Print</button>
              {canEdit && !o.bill_id && o.status !== 'cancelled' && Number(data.bill_amount) > 0 && <button type="button" disabled={busy} aria-busy={busy || undefined} onClick={() => setConfirm('bill')}>Draft bill in Accounting</button>}
              {canEdit && unwritten > 0 && <button type="button" disabled={busy} aria-busy={busy || undefined} onClick={() => setConfirm('writeoff')}>Write off {qty(unwritten)} wasted</button>}
              {canEdit && o.status === 'open' && <button type="button" disabled={busy} aria-busy={busy || undefined} onClick={() => setStatus('returned')}>Mark returned</button>}
              {canEdit && !closed && <button type="button" onClick={onEdit}>Edit</button>}
              {canEdit && !closed && <button type="button" className="danger" disabled={busy} aria-busy={busy || undefined} onClick={async () => { if ((await confirmDialog(`Cancel ${ref('JW', o.number)} ${o.process}?`))) setStatus('cancelled'); }}>Cancel job work</button>}
            </div>
          </div>
          {confirm && (
            <div className="card" role="alertdialog" style={{ padding: 12 }}>
              <p style={{ marginTop: 0 }}>{confirm === 'bill'
                ? `Draft a bill from ${data.vendor} for ${money(data.bill_amount)}? It will wait in Accounting for approval before it is posted.`
                : `Take ${qty(unwritten)} wasted units out of stock and book their cost as a stock adjustment? This posts to your books.`}</p>
              <div className={s.toolbar}><button type="button" className="primary" disabled={busy} aria-busy={busy || undefined} onClick={() => act(confirm)}>Yes, go ahead</button><button type="button" onClick={() => setConfirm('')}>Not now</button></div>
            </div>
          )}
          <ErrorNotice message={error} />
        </div>
      )}
    </Modal>
  );
}
