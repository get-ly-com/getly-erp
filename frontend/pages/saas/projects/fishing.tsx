import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Fishing and aquaculture: vessel trips with catch by species and crew shares; ponds and cages with
// stocking, feed, deaths, growth samples, feed conversion and harvest into stock at cost per kg.
export default function Fishing() {
  return <AppShell><FishingApp /></AppShell>;
}

type Tab = 'trips' | 'aqua';
const num = (v: any) => Number(v || 0);
const kg = (v: any) => `${num(v).toLocaleString(undefined, { maximumFractionDigits: 2 })} kg`;

function useForm(initial: Record<string, any>) {
  const [form, setForm] = useState<Record<string, any>>(initial);
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.type === 'checkbox' ? e.target.checked : e.target.value });
  return { form, setForm, set };
}
const Actions = ({ onClose, busy, label = 'Save' }: { onClose: () => void; busy: boolean; label?: string }) => (
  <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{label}</button></div>
);

function FishingApp() {
  const router = useRouter();
  const [tab, setTab] = useState<Tab>('trips');
  useEffect(() => { if (router.query.tab === 'aqua' || router.query.tab === 'trips') setTab(router.query.tab); }, [router.query.tab]);
  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Fishing and aquaculture</h1>
          <p className="muted">Every trip with its catch and crew shares, and every pond or cage from stocking to harvest.</p>
        </div>
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          <Link href="/saas/projects/fishing-more" className="button">Quotas, certificates and tracking</Link>
          <Link href="/saas/projects/aqua-more" className="button">Feed, water, value and hatchery</Link>
        </div>
      </div>
      <div className="tabs" role="tablist" aria-label="Fishing and aquaculture">
        {([['trips', 'Vessels and trips'], ['aqua', 'Ponds and cages']] as [Tab, string][]).map(([key, label]) => (
          <button key={key} type="button" role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
        ))}
      </div>
      {tab === 'trips' ? <Trips /> : <Aqua />}
    </div>
  );
}

// ---------- Vessels and trips ----------

const TRIP_STATUS: Record<string, string> = { at_sea: 'At sea', landed: 'Landed', settled: 'Settled' };

function Trips() {
  const [data, setData] = useState<any>(null);
  const [vessel, setVessel] = useState<any>(null);
  const [trip, setTrip] = useState<any>(null);
  const [open, setOpen] = useState<string | null>(null);
  const load = () => rpc('projects', 'fishing_overview').then(setData).catch((err) => { toast.error(err.message); setData({ vessels: [], trips: [], species_year: [] }); });
  useEffect(() => { load(); }, []);
  if (!data) return <div className="card"><SkeletonTable rows={4} columns={6} /></div>;
  const yearValue = data.species_year.reduce((s: number, x: any) => s + num(x.value), 0);
  const yearKg = data.species_year.reduce((s: number, x: any) => s + num(x.kg), 0);
  const current = data.trips.find((t: any) => t.id === open);
  return (
    <div className="stack">
      <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
        <button onClick={() => setVessel({ crew_share_pct: 50, active: true })}>New vessel</button>
        <button className="primary" disabled={data.vessels.length === 0} onClick={() => setTrip({ departed_on: today(), vessel_id: data.vessels[0]?.id })}>New trip</button>
      </div>
      {data.vessels.length === 0 ? <div className="card"><EmptyState icon="projects" title="No vessels yet" line="Add each boat with the share of the catch that goes to the crew. Then log trips, the catch by species and who sailed." /></div> : (
        <>
          <div className="stats">
            <div className="card"><span className="muted">Vessels</span><strong>{data.vessels.filter((v: any) => v.active).length}</strong></div>
            <div className="card"><span className="muted">Landed this year</span><strong>{kg(yearKg)}</strong></div>
            <div className="card"><span className="muted">Landed value this year</span><strong>{money(yearValue)}</strong></div>
            <div className="card"><span className="muted">Top species</span><strong>{data.species_year[0]?.species || '—'}</strong></div>
          </div>
          <div className="card table-wrap">
            <table><thead><tr><th>Vessel</th><th>Registration</th><th>Home port</th><th style={{ textAlign: 'right' }}>Crew share</th><th /></tr></thead>
              <tbody>{data.vessels.map((v: any) => <tr key={v.id}><td><strong>{v.name}</strong>{!v.active && <span className="muted"> (not in use)</span>}</td><td>{v.registration || '—'}</td><td>{v.home_port || '—'}</td><td style={{ textAlign: 'right' }}>{num(v.crew_share_pct)}%</td><td style={{ textAlign: 'right' }}><button className="link" onClick={() => setVessel(v)}>Edit</button></td></tr>)}</tbody></table>
          </div>
          {data.trips.length > 0 && (
            <div className="card table-wrap">
              <table><thead><tr><th>Vessel</th><th>Out</th><th>Back</th><th style={{ textAlign: 'right' }}>Catch</th><th style={{ textAlign: 'right' }}>Landed value</th><th style={{ textAlign: 'right' }}>Costs</th><th style={{ textAlign: 'right' }}>Crew pool</th><th>Status</th><th /></tr></thead>
                <tbody>{data.trips.map((t: any) => (
                  <tr key={t.id}><td><strong>{t.vessel}</strong></td><td>{formatDate(t.departed_on)}</td><td>{t.returned_on ? formatDate(t.returned_on) : '—'}</td>
                    <td style={{ textAlign: 'right' }}>{kg(t.catch_kg)}</td><td style={{ textAlign: 'right' }}>{money(t.gross)}</td><td style={{ textAlign: 'right' }}>{money(t.expenses)}</td>
                    <td style={{ textAlign: 'right' }}>{money(t.crew_pool)}</td>
                    <td><span className={`badge ${t.status === 'settled' ? 'success' : t.status === 'at_sea' ? 'warning' : ''}`}>{TRIP_STATUS[t.status]}</span></td>
                    <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}><button className="link" onClick={() => setOpen(t.id)}>Catch and crew</button>{t.status !== 'settled' && <>{' '}<button className="link" onClick={() => setTrip(t)}>Edit</button></>}</td></tr>
                ))}</tbody></table>
            </div>
          )}
        </>
      )}
      {vessel && <VesselForm row={vessel} onClose={() => setVessel(null)} onSaved={load} />}
      {trip && <TripForm row={trip} vessels={data.vessels} onClose={() => setTrip(null)} onSaved={load} />}
      {current && <TripDetail trip={current} canPost={data.can_post} onClose={() => setOpen(null)} onChanged={load} />}
    </div>
  );
}

function VesselForm({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => Promise<any> }) {
  const { form, set } = useForm({ name: row.name || '', registration: row.registration || '', home_port: row.home_port || '', crew_share_pct: String(row.crew_share_pct ?? 50), active: row.active !== false });
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try { await rpc('projects', 'vessel_save', { p_id: row.id || null, p_data: form }); toast.success('Vessel saved'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
  }); };
  return (
    <Modal title={row.id ? 'Edit vessel' : 'New vessel'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input value={form.name} onChange={set('name')} required maxLength={120} /></label>
          <label>Registration<input value={form.registration} onChange={set('registration')} maxLength={60} /></label>
        </div>
        <div className="form-grid">
          <label>Home port<input value={form.home_port} onChange={set('home_port')} maxLength={120} /></label>
          <label>Crew share of the net catch (%)<input type="number" min="0" max="100" step="0.01" value={form.crew_share_pct} onChange={set('crew_share_pct')} /></label>
        </div>
        <label><span><input type="checkbox" checked={form.active} onChange={set('active')} /> In use</span></label>
        <Actions onClose={onClose} busy={busy} />
      </form>
    </Modal>
  );
}

function TripForm({ row, vessels, onClose, onSaved }: { row: any; vessels: any[]; onClose: () => void; onSaved: () => Promise<any> }) {
  const { form, set } = useForm({ vessel_id: row.vessel_id || '', departed_on: row.departed_on || today(), returned_on: row.returned_on || '', landing_port: row.landing_port || '', expenses: row.expenses == null ? '' : String(row.expenses), crew_share_pct: row.crew_share_pct == null ? '' : String(row.crew_share_pct), notes: row.notes || '' });
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try { await rpc('projects', 'fish_trip_save', { p_id: row.id || null, p_data: form }); toast.success('Trip saved'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
  }); };
  return (
    <Modal title={row.id ? 'Edit trip' : 'New trip'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <label>Vessel<select value={form.vessel_id} onChange={set('vessel_id')} required>{vessels.filter((v) => v.active || v.id === form.vessel_id).map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}</select></label>
        <div className="form-grid">
          <label>Left on<input type="date" value={form.departed_on} onChange={set('departed_on')} required /></label>
          <label>Back on<input type="date" value={form.returned_on} onChange={set('returned_on')} /></label>
        </div>
        <div className="form-grid">
          <label>Landed at<input value={form.landing_port} onChange={set('landing_port')} maxLength={120} /></label>
          <label>Trip costs (fuel, ice, bait, food)<input type="number" min="0" step="0.01" value={form.expenses} onChange={set('expenses')} /></label>
        </div>
        {row.id && <label>Crew share for this trip (%)<input type="number" min="0" max="100" step="0.01" value={form.crew_share_pct} onChange={set('crew_share_pct')} /></label>}
        <label>Notes<textarea rows={2} value={form.notes} onChange={set('notes')} /></label>
        <Actions onClose={onClose} busy={busy} />
      </form>
    </Modal>
  );
}

function TripDetail({ trip, canPost, onClose, onChanged }: { trip: any; canPost: boolean; onClose: () => void; onChanged: () => Promise<any> }) {
  const c = useForm({ species: '', weight: '', price: '' });
  const w = useForm({ name: '', role: '', shares: '1' });
  const { busy, run } = useSubmit();
  const locked = trip.status === 'settled';
  const addCatch = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try { await rpc('projects', 'fish_catch_add', { p_trip: trip.id, p_species: c.form.species, p_weight_kg: Number(c.form.weight), p_price_per_kg: Number(c.form.price || 0) }); c.setForm({ species: '', weight: '', price: '' }); await onChanged(); } catch (err: any) { toast.error(err.message); }
  }); };
  const addCrew = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try { await rpc('projects', 'fish_crew_add', { p_trip: trip.id, p_name: w.form.name, p_role: w.form.role, p_shares: Number(w.form.shares) }); w.setForm({ name: '', role: '', shares: '1' }); await onChanged(); } catch (err: any) { toast.error(err.message); }
  }); };
  const remove = (kind: string, id: string) => run(async () => { try { await rpc('projects', 'fish_line_remove', { p_kind: kind, p_id: id }); await onChanged(); } catch (err: any) { toast.error(err.message); } });
  const settle = () => run(async () => {
    if (!window.confirm(`Settle this trip? ${money(trip.crew_pool)} is posted to the books as crew wages owed, and the trip is locked.`)) return;
    try { await rpc('projects', 'fish_trip_settle', { p_trip: trip.id }); toast.success('Trip settled'); await onChanged(); } catch (err: any) { toast.error(err.message); }
  });
  return (
    <Modal title={`${trip.vessel}, ${formatDate(trip.departed_on)}`} onClose={onClose}>
      <div className="stack">
        <h3 style={{ margin: 0 }}>Catch</h3>
        {trip.catch.length > 0 && <div className="table-wrap"><table><thead><tr><th>Species</th><th style={{ textAlign: 'right' }}>Weight</th><th style={{ textAlign: 'right' }}>Price per kg</th><th style={{ textAlign: 'right' }}>Value</th><th /></tr></thead>
          <tbody>{trip.catch.map((x: any) => <tr key={x.id}><td>{x.species}</td><td style={{ textAlign: 'right' }}>{kg(x.weight_kg)}</td><td style={{ textAlign: 'right' }}>{money(x.price_per_kg)}</td><td style={{ textAlign: 'right' }}>{money(x.landed_value)}</td><td style={{ textAlign: 'right' }}>{!locked && <button className="link" disabled={busy} onClick={() => remove('catch', x.id)}>Remove</button>}</td></tr>)}</tbody></table></div>}
        {!locked && <form className="form-grid" onSubmit={addCatch}>
          <label>Species<input value={c.form.species} onChange={c.set('species')} required maxLength={80} placeholder="Tuna" /></label>
          <label>Weight (kg)<input type="number" min="0" step="0.01" value={c.form.weight} onChange={c.set('weight')} required /></label>
          <label>Price per kg<input type="number" min="0" step="0.01" value={c.form.price} onChange={c.set('price')} /></label>
          <label>&nbsp;<button className="primary" disabled={busy}>Add catch</button></label>
        </form>}
        <h3 style={{ margin: 0 }}>Crew and shares</h3>
        {trip.crew.length > 0 && <div className="table-wrap"><table><thead><tr><th>Name</th><th>Role</th><th style={{ textAlign: 'right' }}>Shares</th><th style={{ textAlign: 'right' }}>Pay</th><th /></tr></thead>
          <tbody>{trip.crew.map((x: any) => <tr key={x.id}><td>{x.name}</td><td>{x.role || '—'}</td><td style={{ textAlign: 'right' }}>{num(x.shares)}</td><td style={{ textAlign: 'right' }}>{money(num(x.shares) * num(trip.per_share))}</td><td style={{ textAlign: 'right' }}>{!locked && <button className="link" disabled={busy} onClick={() => remove('crew', x.id)}>Remove</button>}</td></tr>)}</tbody></table></div>}
        {!locked && <form className="form-grid" onSubmit={addCrew}>
          <label>Name<input value={w.form.name} onChange={w.set('name')} required maxLength={120} /></label>
          <label>Role<input value={w.form.role} onChange={w.set('role')} maxLength={60} placeholder="Skipper" /></label>
          <label>Shares<input type="number" min="0.25" step="0.25" value={w.form.shares} onChange={w.set('shares')} required /></label>
          <label>&nbsp;<button className="primary" disabled={busy}>Add crew</button></label>
        </form>}
        <div className="card" style={{ margin: 0 }}>
          <p style={{ margin: 0 }}>Landed value {money(trip.gross)} less trip costs {money(trip.expenses)} leaves <strong>{money(trip.net)}</strong>. The crew gets {num(trip.crew_share_pct)}%: <strong>{money(trip.crew_pool)}</strong>{num(trip.total_shares) > 0 && <> over {num(trip.total_shares)} shares, {money(trip.per_share)} a share</>}. The boat keeps {money(trip.owner_share)}.</p>
        </div>
        <div style={{ display: 'flex', justifyContent: 'flex-end' }}>
          {locked ? <span className="badge success">Settled</span> : !canPost ? <span className="muted">An owner or admin settles the trip.</span>
            : <button className="primary" disabled={busy || trip.status !== 'landed'} title={trip.status !== 'landed' ? 'Enter the return date first' : undefined} onClick={settle}>Settle and post crew shares</button>}
        </div>
      </div>
    </Modal>
  );
}

// ---------- Ponds and cages ----------

const LOG_KINDS: Record<string, string> = { feed: 'Feed', mortality: 'Deaths', sample: 'Growth sample', cost: 'Other cost' };

function Aqua() {
  const [data, setData] = useState<any>(null);
  const [unit, setUnit] = useState<any>(null);
  const [stocking, setStocking] = useState(false);
  const [open, setOpen] = useState<string | null>(null);
  const load = () => rpc('projects', 'aqua_overview').then(setData).catch((err) => { toast.error(err.message); setData({ units: [], batches: [], items: [] }); });
  useEffect(() => { load(); }, []);
  if (!data) return <div className="card"><SkeletonTable rows={4} columns={6} /></div>;
  const growing = data.batches.filter((b: any) => b.status === 'growing');
  const current = data.batches.find((b: any) => b.id === open);
  return (
    <div className="stack">
      <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
        <button onClick={() => setUnit({ kind: 'pond', size_unit: 'm2', active: true })}>New pond or cage</button>
        <button className="primary" disabled={data.units.length === 0} onClick={() => setStocking(true)}>Stock a batch</button>
      </div>
      {data.units.length === 0 ? <div className="card"><EmptyState icon="projects" title="No ponds or cages yet" line="Add each pond, cage or tank. Then stock a batch and log feed, deaths and growth samples to see survival and feed conversion." /></div> : (
        <>
          <div className="stats">
            <div className="card"><span className="muted">Batches growing</span><strong>{growing.length}</strong></div>
            <div className="card"><span className="muted">Fish in water</span><strong>{growing.reduce((s: number, b: any) => s + num(b.alive), 0).toLocaleString()}</strong></div>
            <div className="card"><span className="muted">Estimated biomass</span><strong>{kg(growing.reduce((s: number, b: any) => s + num(b.biomass_kg), 0))}</strong></div>
            <div className="card"><span className="muted">Cost in the water</span><strong>{money(growing.reduce((s: number, b: any) => s + num(b.total_cost), 0))}</strong></div>
          </div>
          <div className="card table-wrap">
            <table><thead><tr><th>Pond or cage</th><th>Type</th><th>Size</th><th>Current batch</th><th /></tr></thead>
              <tbody>{data.units.map((u: any) => <tr key={u.id}><td><strong>{u.name}</strong></td><td>{u.kind}</td><td>{u.size ? `${num(u.size)} ${u.size_unit}` : '—'}</td><td>{growing.filter((b: any) => b.unit_id === u.id).map((b: any) => b.species).join(', ') || <span className="muted">Empty</span>}</td><td style={{ textAlign: 'right' }}><button className="link" onClick={() => setUnit(u)}>Edit</button></td></tr>)}</tbody></table>
          </div>
          {data.batches.length > 0 && (
            <div className="card table-wrap">
              <table><thead><tr><th>Batch</th><th>Stocked</th><th style={{ textAlign: 'right' }}>Alive</th><th style={{ textAlign: 'right' }}>Survival</th><th style={{ textAlign: 'right' }}>Avg weight</th><th style={{ textAlign: 'right' }}>Biomass</th><th style={{ textAlign: 'right' }}>Feed</th><th style={{ textAlign: 'right' }}>FCR</th><th style={{ textAlign: 'right' }}>Cost</th><th>Status</th><th /></tr></thead>
                <tbody>{data.batches.map((b: any) => (
                  <tr key={b.id}><td><strong>{b.species}</strong><span className="muted"> · {b.unit}</span></td><td>{formatDate(b.stocked_on)}</td>
                    <td style={{ textAlign: 'right' }}>{num(b.alive).toLocaleString()}</td><td style={{ textAlign: 'right' }}>{num(b.survival_pct)}%</td>
                    <td style={{ textAlign: 'right' }}>{num(b.avg_g)} g</td><td style={{ textAlign: 'right' }}>{kg(b.biomass_kg)}</td><td style={{ textAlign: 'right' }}>{kg(b.feed_kg)}</td>
                    <td style={{ textAlign: 'right' }}>{b.fcr ?? '—'}</td>
                    <td style={{ textAlign: 'right' }}>{money(b.total_cost)}{b.cost_per_kg && <div className="muted">{money(b.cost_per_kg)}/kg</div>}</td>
                    <td><span className={`badge ${b.status === 'harvested' ? 'success' : b.status === 'lost' ? 'danger' : ''}`}>{b.status}</span></td>
                    <td style={{ textAlign: 'right' }}><button className="link" onClick={() => setOpen(b.id)}>Open</button></td></tr>
                ))}</tbody></table>
            </div>
          )}
        </>
      )}
      {unit && <UnitForm row={unit} onClose={() => setUnit(null)} onSaved={load} />}
      {stocking && <StockForm units={data.units.filter((u: any) => u.active)} onClose={() => setStocking(false)} onSaved={load} />}
      {current && <BatchDetail batch={current} items={data.items} canPost={data.can_post} onClose={() => setOpen(null)} onChanged={load} />}
    </div>
  );
}

function UnitForm({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => Promise<any> }) {
  const { form, set } = useForm({ name: row.name || '', kind: row.kind, size: row.size == null ? '' : String(row.size), size_unit: row.size_unit, active: row.active !== false });
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try { await rpc('projects', 'aqua_unit_save', { p_id: row.id || null, p_data: form }); toast.success('Saved'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
  }); };
  return (
    <Modal title={row.id ? 'Edit pond or cage' : 'New pond or cage'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input value={form.name} onChange={set('name')} required maxLength={120} placeholder="Pond 1" /></label>
          <label>Type<select value={form.kind} onChange={set('kind')}>{['pond', 'cage', 'tank', 'raceway', 'other'].map((k) => <option key={k}>{k}</option>)}</select></label>
        </div>
        <div className="form-grid">
          <label>Size<input type="number" min="0" step="any" value={form.size} onChange={set('size')} /></label>
          <label>Unit<select value={form.size_unit} onChange={set('size_unit')}>{['m2', 'm3', 'acre', 'hectare'].map((k) => <option key={k}>{k}</option>)}</select></label>
        </div>
        <label><span><input type="checkbox" checked={form.active} onChange={set('active')} /> In use</span></label>
        <Actions onClose={onClose} busy={busy} />
      </form>
    </Modal>
  );
}

function StockForm({ units, onClose, onSaved }: { units: any[]; onClose: () => void; onSaved: () => Promise<any> }) {
  const { form, set } = useForm({ unit: units[0]?.id || '', species: '', date: today(), count: '', avg: '', cost: '', notes: '' });
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try { await rpc('projects', 'aqua_batch_stock', { p_unit: form.unit, p_species: form.species, p_stocked_on: form.date, p_count: Number(form.count), p_avg_g: Number(form.avg || 0), p_cost: Number(form.cost || 0), p_notes: form.notes }); toast.success('Batch stocked'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
  }); };
  return (
    <Modal title="Stock a batch" onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Pond or cage<select value={form.unit} onChange={set('unit')} required>{units.map((u) => <option key={u.id} value={u.id}>{u.name}</option>)}</select></label>
          <label>Species<input value={form.species} onChange={set('species')} required maxLength={80} placeholder="Tilapia" /></label>
        </div>
        <div className="form-grid">
          <label>Stocked on<input type="date" value={form.date} max={today()} onChange={set('date')} required /></label>
          <label>How many<input type="number" min="1" step="1" value={form.count} onChange={set('count')} required /></label>
        </div>
        <div className="form-grid">
          <label>Average weight (g)<input type="number" min="0" step="any" value={form.avg} onChange={set('avg')} /></label>
          <label>Cost of fingerlings<input type="number" min="0" step="0.01" value={form.cost} onChange={set('cost')} /></label>
        </div>
        <label>Notes<input value={form.notes} onChange={set('notes')} maxLength={300} /></label>
        <Actions onClose={onClose} busy={busy} />
      </form>
    </Modal>
  );
}

function BatchDetail({ batch, items, canPost, onClose, onChanged }: { batch: any; items: any[]; canPost: boolean; onClose: () => void; onChanged: () => Promise<any> }) {
  const l = useForm({ kind: 'feed', date: today(), qty: '', cost: '', note: '' });
  const h = useForm({ kg: '', item: '', date: today() });
  const { busy, run } = useSubmit();
  const growing = batch.status === 'growing';
  const qtyLabel = l.form.kind === 'feed' ? 'Feed (kg)' : l.form.kind === 'mortality' ? 'How many died' : l.form.kind === 'sample' ? 'Average weight (g)' : null;
  const addLog = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try { await rpc('projects', 'aqua_log_add', { p_batch: batch.id, p_kind: l.form.kind, p_date: l.form.date, p_qty: Number(l.form.qty || 0), p_cost: Number(l.form.cost || 0), p_note: l.form.note }); l.setForm({ ...l.form, qty: '', cost: '', note: '' }); await onChanged(); } catch (err: any) { toast.error(err.message); }
  }); };
  const removeLog = (id: string) => run(async () => { try { await rpc('projects', 'aqua_log_remove', { p_log: id }); await onChanged(); } catch (err: any) { toast.error(err.message); } });
  const harvest = (e: FormEvent) => { e.preventDefault(); run(async () => {
    const whole = Math.round(Number(h.form.kg));
    if (!window.confirm(`Harvest ${whole} kg into stock at about ${money(num(batch.total_cost) / whole)}/kg? This posts ${money(batch.total_cost)} into inventory and closes the batch.`)) return;
    try { await rpc('projects', 'aqua_harvest', { p_batch: batch.id, p_kg: Number(h.form.kg), p_item: h.form.item, p_date: h.form.date }); toast.success('Harvest received into stock'); await onChanged(); } catch (err: any) { toast.error(err.message); }
  }); };
  const lost = () => run(async () => {
    const note = window.prompt('What happened to this batch?');
    if (note === null) return;
    try { await rpc('projects', 'aqua_batch_lost', { p_batch: batch.id, p_note: note }); await onChanged(); } catch (err: any) { toast.error(err.message); }
  });
  return (
    <Modal title={`${batch.species}, ${batch.unit}`} onClose={onClose}>
      <div className="stack">
        <p style={{ margin: 0 }}>Stocked {num(batch.stocked_count).toLocaleString()} on {formatDate(batch.stocked_on)}. {num(batch.alive).toLocaleString()} alive ({num(batch.survival_pct)}%), about {kg(batch.biomass_kg)}. Feed so far {kg(batch.feed_kg)}{batch.fcr != null && <>, feed conversion <strong>{batch.fcr}</strong></>}. Total cost {money(batch.total_cost)}.</p>
        {batch.status === 'harvested' && <p style={{ margin: 0 }}>Harvested {kg(batch.harvested_kg)} on {formatDate(batch.harvested_on)} into {batch.item} at {money(batch.cost_per_kg)}/kg.</p>}
        {growing && <form className="stack" onSubmit={addLog}>
          <div className="form-grid">
            <label>Log<select value={l.form.kind} onChange={l.set('kind')}>{Object.entries(LOG_KINDS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
            <label>Date<input type="date" value={l.form.date} min={batch.stocked_on} max={today()} onChange={l.set('date')} required /></label>
            {qtyLabel && <label>{qtyLabel}<input type="number" min="0" step={l.form.kind === 'mortality' ? '1' : 'any'} value={l.form.qty} onChange={l.set('qty')} required /></label>}
            {(l.form.kind === 'feed' || l.form.kind === 'cost') && <label>Cost<input type="number" min="0" step="0.01" value={l.form.cost} onChange={l.set('cost')} required={l.form.kind === 'cost'} /></label>}
          </div>
          <div className="form-grid">
            <label>Note<input value={l.form.note} onChange={l.set('note')} maxLength={300} /></label>
            <label>&nbsp;<button className="primary" disabled={busy}>Add</button></label>
          </div>
        </form>}
        {batch.logs.length > 0 && <div className="table-wrap"><table><thead><tr><th>Date</th><th>What</th><th style={{ textAlign: 'right' }}>Amount</th><th style={{ textAlign: 'right' }}>Cost</th><th>Note</th><th /></tr></thead>
          <tbody>{batch.logs.map((x: any) => <tr key={x.id}><td>{formatDate(x.log_date)}</td><td>{LOG_KINDS[x.kind]}</td>
            <td style={{ textAlign: 'right' }}>{x.kind === 'feed' ? kg(x.qty) : x.kind === 'mortality' ? num(x.qty) : x.kind === 'sample' ? `${num(x.qty)} g` : '—'}</td>
            <td style={{ textAlign: 'right' }}>{num(x.cost) ? money(x.cost) : '—'}</td><td>{x.note || ''}</td>
            <td style={{ textAlign: 'right' }}>{growing && <button className="link" disabled={busy} onClick={() => removeLog(x.id)}>Remove</button>}</td></tr>)}</tbody></table></div>}
        {growing && (canPost ? (
          <form className="card stack" style={{ margin: 0 }} onSubmit={harvest}>
            <strong>Harvest into stock</strong>
            <div className="form-grid">
              <label>Weight harvested (kg)<input type="number" min="1" step="any" value={h.form.kg} onChange={h.set('kg')} required /></label>
              <label>Stock item<select value={h.form.item} onChange={h.set('item')} required><option value="">Choose</option>{items.map((i) => <option key={i.id} value={i.id}>{i.name}{i.unit ? ` (${i.unit})` : ''}</option>)}</select></label>
              <label>Date<input type="date" value={h.form.date} max={today()} onChange={h.set('date')} /></label>
            </div>
            <p className="muted" style={{ margin: 0 }}>Stock is counted in whole kilograms. Add the item under Inventory first if it is not listed.</p>
            <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}><button type="button" disabled={busy} onClick={lost}>Mark batch lost</button><button className="primary" disabled={busy}>Harvest</button></div>
          </form>
        ) : <p className="muted">An owner or admin records the harvest.</p>)}
      </div>
    </Modal>
  );
}
