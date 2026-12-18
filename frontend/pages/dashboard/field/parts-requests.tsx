import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';

export default function FieldPartsRequests() {
  return <AppShell><PartsRequestsApp /></AppShell>;
}

const STATUS: Record<string, [string, string]> = {
  requested: ['waiting', 'Waiting'], approved: ['active', 'Approved'], done: ['active', 'Done'],
  rejected: ['overdue', 'Turned down'], cancelled: ['', 'Cancelled']
};
const TABS: [string, string][] = [['open', 'Open'], ['done', 'Closed'], ['all', 'All']];

// Technicians ask for parts for a job (from the warehouse or another van) or send unused parts back.
// Owners and admins approve; "Hand over" moves the stock with an inventory transfer.
function PartsRequestsApp() {
  const manager = !!useAccount()?.isManager;
  const [tab, setTab] = useState('open');
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<any | null>(null);
  const { busy, run } = useSubmit();

  const load = async (status = tab) => {
    try {
      setData(await rpc('field', 'parts_requests_list', { p_status: status }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(tab); }, [tab]);

  const act = (r: any, action: string) => run(async () => {
    let note: string | null = null;
    if (action === 'reject') {
      note = window.prompt('Why turn it down? (optional)');
      if (note === null) return;
    }
    if (action === 'cancel' && !window.confirm(`Cancel request ${r.number}?`)) return;
    try {
      const res = await rpc('field', 'parts_request_decide', { p_id: r.id, p_action: action, p_note: note });
      if (res.flag) toast.error('Approved, but nothing moved', { detail: res.flag });
      else toast.success(action === 'hand_over' ? 'Handed over' : action === 'approve' ? 'Approved' : action === 'reject' ? 'Turned down' : 'Cancelled',
        { detail: `${r.quantity} x ${r.item.name}` });
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const rowsList = data?.requests || [];

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Parts requests</h1>
          <p className="muted">Ask for parts for a job, or send unused parts back. Once approved and handed over, the stock moves to the van.</p>
        </div>
        {data?.technicians?.length > 0 && (
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <button onClick={() => setForm({ kind: 'return' })}>Return parts</button>
            <button className="primary" onClick={() => setForm({ kind: 'request' })}><Icon name="plus" size={16} /> Ask for parts</button>
          </div>
        )}
      </div>

      <div role="tablist" aria-label="Show" style={{ display: 'flex', gap: 6 }}>
        {TABS.map(([key, label]) => (
          <button key={key} role="tab" aria-selected={tab === key} className={tab === key ? 'small primary' : 'small ghost'} onClick={() => setTab(key)}>{label}</button>
        ))}
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      <WhoCarries />

      {!data ? (error ? null : <SkeletonTable rows={4} columns={5} />) : rowsList.length === 0 ? (
        <div className="card"><EmptyState icon="box" title={tab === 'open' ? 'Nothing waiting' : 'No requests yet'} line="Requests for parts and returns show up here." /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>#</th><th>Part</th><th>Who</th><th className={s.hidePhone}>From → to</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {rowsList.map((r: any) => {
                const [tone, label] = STATUS[r.status] || ['', r.status];
                const open = r.status === 'requested' || r.status === 'approved';
                return (
                  <tr key={r.id}>
                    <td>{r.number}{r.kind === 'return' && <div><span className="badge">Return</span></div>}</td>
                    <td><strong>{r.quantity} x {r.item.name}</strong>{r.job && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>Job {r.job.label} {r.job.title}</div>}
                      {r.note && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{r.note}</div>}</td>
                    <td>{r.technician.name}<div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{formatDate(r.created_at)}</div></td>
                    <td className={s.hidePhone}>{r.from || <span className="muted">—</span>} → {r.to || <span className="muted">no van set</span>}
                      {open && r.from_stock != null && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{r.from_stock} in stock there</div>}</td>
                    <td><span className={`badge ${tone}`}>{label}</span>
                      {r.flag && <div style={{ fontSize: 'var(--text-xs)', color: 'var(--danger, #b42318)' }}>{r.flag}</div>}
                      {r.decision_note && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{r.decision_note}</div>}</td>
                    <td className={s.rowActions}>
                      {open && manager && r.status === 'requested' && <button className="small ghost" disabled={busy} onClick={() => act(r, 'approve')}>Approve</button>}
                      {open && manager && <button className="small primary" disabled={busy} onClick={() => act(r, 'hand_over')}>Hand over</button>}
                      {open && manager && <button className="small ghost danger" disabled={busy} onClick={() => act(r, 'reject')}>Turn down</button>}
                      {open && !manager && r.mine && <button className="small ghost" disabled={busy} onClick={() => act(r, 'cancel')}>Cancel</button>}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      {form && data && <RequestForm kind={form.kind} data={data} onClose={() => setForm(null)} onSaved={() => load()} />}
    </div>
  );
}

// "Who already carries this part": search a part and see which vans (and the warehouse) have it
function WhoCarries() {
  const [q, setQ] = useState('');
  const [found, setFound] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const search = async (event: FormEvent) => {
    event.preventDefault();
    try {
      setFound(await rpc('field', 'part_carriers', { p_search: q }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  return (
    <section className="card" aria-labelledby="carries-head" style={{ display: 'grid', gap: 10 }}>
      <h2 id="carries-head" style={{ margin: 0, fontSize: 'var(--text-lg)' }}>Who has this part?</h2>
      <form onSubmit={search} style={{ display: 'flex', gap: 8 }}>
        <input aria-label="Part name, SKU or barcode" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Part name, SKU or barcode" style={{ flex: 1 }} />
        <button disabled={!q.trim()}>Search</button>
      </form>
      <ErrorNotice message={error} />
      {found && (found.length === 0 ? <p className="muted" style={{ margin: 0 }}>No part matches.</p> : (
        <div className={s.list}>
          {found.map((i) => (
            <div key={i.id} className={s.cell} style={{ padding: '8px 0' }}>
              <strong>{i.name}</strong>{i.sku && <span className="muted"> · {i.sku}</span>}
              <div className="muted">
                {i.places.length === 0 ? 'Out of stock everywhere' : i.places.map((p: any) =>
                  `${p.technician ? `${p.technician} (${p.location})` : p.location}: ${p.quantity}`).join(' · ')}
              </div>
            </div>
          ))}
        </div>
      ))}
    </section>
  );
}

function RequestForm({ kind, data, onClose, onSaved }: { kind: 'request' | 'return'; data: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const me = data.technicians.find((t: any) => t.me);
  const main = data.locations.find((l: any) => l.is_main);
  const [form, setForm] = useState({
    technician_id: me?.id || data.technicians[0]?.id || '', job_id: '', item_id: '', quantity: '1', note: '',
    place: kind === 'request' ? main?.id || '' : main?.id || ''
  });
  const [q, setQ] = useState('');
  const [items, setItems] = useState<any[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));
  const tech = data.technicians.find((t: any) => t.id === form.technician_id);
  const places = data.locations.filter((l: any) => l.id !== tech?.van_location_id);

  const find = async () => {
    try {
      setItems(await rpc('field', 'part_carriers', { p_search: q }));
    } catch (err: any) {
      setError(err.message);
    }
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const payload: any = { kind, technician_id: form.technician_id, job_id: form.job_id || null, item_id: form.item_id, quantity: form.quantity, note: form.note };
        if (kind === 'request') payload.from_location = form.place; else payload.to_location = form.place;
        const res = await rpc('field', 'parts_request_save', { p_data: payload });
        toast.success(kind === 'request' ? 'Request sent' : 'Return sent', { detail: `Number ${res.number}. Owners and admins have been told.` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const picked = items.find((i) => i.id === form.item_id);
  return (
    <Modal title={kind === 'request' ? 'Ask for parts' : 'Return parts'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Technician
            <select required value={form.technician_id} onChange={(e) => set('technician_id', e.target.value)}>
              {data.technicians.map((t: any) => <option key={t.id} value={t.id}>{t.name}{t.van_location_id ? '' : ' (no van)'}</option>)}
            </select>
          </label>
          <label>Job (optional)
            <select value={form.job_id} onChange={(e) => set('job_id', e.target.value)}>
              <option value="">No job</option>
              {data.jobs.map((j: any) => <option key={j.id} value={j.id}>{j.label} {j.title}</option>)}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Find the part
            <span style={{ display: 'flex', gap: 8 }}>
              <input value={q} onChange={(e) => setQ(e.target.value)} placeholder="Name, SKU or barcode" style={{ flex: 1 }}
                onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); find(); } }} />
              <button type="button" onClick={find} disabled={!q.trim()}>Search</button>
            </span>
          </label>
          {items.length > 0 && (
            <label style={{ gridColumn: '1 / -1' }}>Part
              <select required value={form.item_id} onChange={(e) => set('item_id', e.target.value)}>
                <option value="">Choose…</option>
                {items.map((i) => <option key={i.id} value={i.id}>{i.name}{i.sku ? ` (${i.sku})` : ''}</option>)}
              </select>
            </label>
          )}
          <label>How many<input required type="number" min={1} max={100000} value={form.quantity} onChange={(e) => set('quantity', e.target.value)} /></label>
          <label>{kind === 'request' ? 'Take from' : 'Send back to'}
            <select required value={form.place} onChange={(e) => set('place', e.target.value)}>
              {places.map((l: any) => {
                const owner = data.technicians.find((t: any) => t.van_location_id === l.id);
                return <option key={l.id} value={l.id}>{owner ? `${owner.name}'s van (${l.name})` : l.name}</option>;
              })}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Note<textarea rows={2} maxLength={500} value={form.note} onChange={(e) => set('note', e.target.value)} /></label>
        </div>
        {picked && picked.places.length > 0 && (
          <p className="muted">Has it now: {picked.places.map((p: any) => `${p.technician || p.location} ${p.quantity}`).join(' · ')}</p>
        )}
        {kind === 'request' && tech && !tech.van_location_id && <p className="muted">{tech.name} has no van set, so the stock can only move once one is set in Field settings.</p>}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || !form.item_id} aria-busy={busy}>{busy ? 'Sending…' : 'Send'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
