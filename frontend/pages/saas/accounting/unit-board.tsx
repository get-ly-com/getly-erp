import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Units for sale in each development project, and who has reserved or bought each one.

export default function UnitBoard() {
  return <AppShell><UnitBoardApp /></AppShell>;
}

type Option = { id: string; name: string };
type Unit = { id: string; name: string; unit_type: string | null; size_sqm: number | null; sale_price: number | null;
  status: 'available' | 'reserved' | 'sold'; buyer_id: string | null; buyer: string | null; note: string | null; changed_at: string | null };
type Project = { id: string; name: string; address: string | null; units: Unit[] };
type Data = { projects: Project[]; contacts: Option[] };

const STATUS = { available: 'Available', reserved: 'Reserved', sold: 'Sold' };
const TONE: Record<string, string> = { available: 'var(--green, #2e7d32)', reserved: 'var(--amber, #b26a00)', sold: 'var(--muted, #666)' };

function UnitBoardApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [project, setProject] = useState<null | { name: string; address: string }>(null);
  const [unit, setUnit] = useState<null | { property_id: string; name: string; unit_type: string; size_sqm: string; sale_price: string }>(null);
  const [edit, setEdit] = useState<null | { unit: Unit; status: string; buyer: string; note: string }>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setData(await rpc<Data>('accounting', 'unit_board')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);
  const act = (fn: () => Promise<void>) => run(async () => {
    try { setError(''); await fn(); await load(); } catch (err: any) { setError(err.message); }
  });

  const saveProject = (e: FormEvent) => { e.preventDefault(); act(async () => {
    await rpc('accounting', 'save_rental_property', { p_id: null, p_data: { ...project, kind: 'project' } });
    toast.success('Project added'); setProject(null);
  }); };
  const saveUnit = (e: FormEvent) => { e.preventDefault(); act(async () => {
    await rpc('accounting', 'save_rental_unit', { p_id: null, p_data: unit });
    toast.success('Unit added'); setUnit(null);
  }); };
  const saveStatus = (e: FormEvent) => { e.preventDefault(); if (!edit) return; act(async () => {
    await rpc('accounting', 'set_unit_sale', { p_unit: edit.unit.id, p_status: edit.status, p_buyer: edit.status === 'available' ? null : edit.buyer || null, p_note: edit.note });
    toast.success(`${edit.unit.name} is now ${STATUS[edit.status as keyof typeof STATUS].toLowerCase()}`); setEdit(null);
  }); };

  if (!data) return <div className="stack"><AccountingNav />{error ? <p className="error">{error}</p> : <SkeletonTable rows={4} columns={4} />}</div>;

  const all = data.projects.flatMap((p) => p.units);
  const count = (s: string) => all.filter((u) => u.status === s).length;
  const value = (s: string) => all.filter((u) => u.status === s).reduce((n, u) => n + Number(u.sale_price || 0), 0);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Unit availability" line="Every unit in your projects at a glance: available, reserved or sold, and who the buyer is.">
        <button onClick={() => setProject({ name: '', address: '' })}>Add project</button>
        {data.projects.length > 0 && <button className="primary" onClick={() => setUnit({ property_id: data.projects[0].id, name: '', unit_type: '', size_sqm: '', sale_price: '' })}>Add unit</button>}
      </PageHead>
      {error && <p className="error">{error}</p>}

      <div className="stats">
        <div className="card"><span className="muted small">Available</span><strong>{count('available')}</strong><span className="muted small">{money(value('available'))}</span></div>
        <div className="card"><span className="muted small">Reserved</span><strong>{count('reserved')}</strong><span className="muted small">{money(value('reserved'))}</span></div>
        <div className="card"><span className="muted small">Sold</span><strong>{count('sold')}</strong><span className="muted small">{money(value('sold'))}</span></div>
      </div>

      {project && (
        <form className="card" onSubmit={saveProject}>
          <h2>Add a project</h2>
          <div className="form-grid">
            <label>Name<input required maxLength={120} placeholder="Palm Towers" value={project.name} onChange={(e) => setProject({ ...project, name: e.target.value })} /></label>
            <label>Address<input maxLength={500} value={project.address} onChange={(e) => setProject({ ...project, address: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setProject(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
        </form>
      )}
      {unit && (
        <form className="card" onSubmit={saveUnit}>
          <h2>Add a unit</h2>
          <div className="form-grid">
            <label>Project<select value={unit.property_id} onChange={(e) => setUnit({ ...unit, property_id: e.target.value })}>
              {data.projects.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
            <label>Unit<input required maxLength={80} placeholder="A-101" value={unit.name} onChange={(e) => setUnit({ ...unit, name: e.target.value })} /></label>
            <label>Type<input maxLength={60} placeholder="3 bed apartment" value={unit.unit_type} onChange={(e) => setUnit({ ...unit, unit_type: e.target.value })} /></label>
            <label>Size (m²)<input type="number" min="0" step="0.01" value={unit.size_sqm} onChange={(e) => setUnit({ ...unit, size_sqm: e.target.value })} /></label>
            <label>Price<input type="number" min="0" step="0.01" value={unit.sale_price} onChange={(e) => setUnit({ ...unit, sale_price: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setUnit(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
        </form>
      )}
      {edit && (
        <form className="card" onSubmit={saveStatus}>
          <h2>{edit.unit.name}</h2>
          <div className="form-grid">
            <label>Status<select value={edit.status} onChange={(e) => setEdit({ ...edit, status: e.target.value })}>
              {Object.entries(STATUS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
            {edit.status !== 'available' && <label>Buyer<select required value={edit.buyer} onChange={(e) => setEdit({ ...edit, buyer: e.target.value })}>
              <option value="">Choose a contact</option>
              {data.contacts.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>}
            <label>Note<input maxLength={500} placeholder="Booking fee paid" value={edit.note} onChange={(e) => setEdit({ ...edit, note: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setEdit(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
        </form>
      )}

      {data.projects.length === 0 ? (
        <EmptyState title="Add your first project" line="Add a development project and its units, then mark each one available, reserved or sold." />
      ) : data.projects.map((p) => (
        <section key={p.id} className="card">
          <h2>{p.name}</h2>
          {p.address && <p className="muted small">{p.address}</p>}
          {p.units.length === 0 ? <p className="muted">No units yet.</p> : (
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(150px, 1fr))', gap: 8 }}>
              {p.units.map((u) => (
                <button key={u.id} type="button" onClick={() => setEdit({ unit: u, status: u.status, buyer: u.buyer_id || '', note: u.note || '' })}
                  style={{ textAlign: 'left', borderLeft: `4px solid ${TONE[u.status]}`, padding: 10 }} aria-label={`${u.name}, ${STATUS[u.status]}`}>
                  <strong>{u.name}</strong>
                  <div className="small">{STATUS[u.status]}{u.buyer ? ` · ${u.buyer}` : ''}</div>
                  <div className="muted small">{[u.unit_type, u.size_sqm ? `${Number(u.size_sqm)} m²` : null, u.sale_price ? money(u.sale_price) : null].filter(Boolean).join(' · ')}</div>
                  {u.changed_at && u.status !== 'available' && <div className="muted small">Since {formatDate(u.changed_at.slice(0, 10))}</div>}
                </button>
              ))}
            </div>
          )}
        </section>
      ))}
    </div>
  );
}
