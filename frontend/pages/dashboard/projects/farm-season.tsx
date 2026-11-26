import Link from 'next/link';
import { FormEvent, Fragment, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ps from '@/styles/projects.module.css';
import Modal from '@/components/Modal';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Season plan: every field's crop for the season with its activity log (planting, spraying with product
// and rate, fertiliser, irrigation, scouting, harvest). Costs land on the crop cycle; harvest sets the yield.
export default function FarmSeason() {
  return <AppShell><SeasonApp /></AppShell>;
}

const KIND: Record<string, string> = { planting: 'Planting', spraying: 'Spraying', fertiliser: 'Fertiliser', irrigation: 'Irrigation', scouting: 'Scouting', harvest: 'Harvest', other: 'Other' };
const num = (v: any) => Number(v || 0);

function SeasonApp() {
  const [season, setSeason] = useState('');
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [logFor, setLogFor] = useState<{ cycle: any; row: any } | null>(null);
  const [open, setOpen] = useState<string>('');
  const { busy, run } = useSubmit();
  const load = () => rpc('projects', 'crop_season_plan', { p_season: season || null })
    .then((d: any) => { setData(d); setError(''); }).catch((err) => { setError(err.message); setData({ seasons: [], cycles: [] }); });
  useEffect(() => { load(); }, [season]);

  const cycles: any[] = data?.cycles || [];
  const planned = cycles.flatMap((c) => c.activities.filter((a: any) => !a.done_on).map((a: any) => ({ ...a, field: c.field_name, crop: c.crop })));
  const due = planned.filter((a) => a.planned_on && a.planned_on <= today());
  const area = cycles.reduce((n, c) => n + num(c.area), 0);
  const spent = cycles.reduce((n, c) => n + num(c.costs), 0);

  const remove = async (a: any) => {
    if (!(await confirmDialog(`Remove this ${KIND[a.kind].toLowerCase()} entry? Its cost line is removed too.`))) return;
    run(async () => {
      try { await rpc('projects', 'crop_activity_remove', { p_id: a.id }); toast.success('Activity removed'); await load(); }
      catch (err: any) { toast.error(err.message); }
    });
  };

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Season plan and field log</h1>
          <p className="muted">What each field is growing this season and everything done to it: seed, sprays with the product and rate, fertiliser, water and the harvest. <Link href="/dashboard/projects/farm">Back to crop cycles</Link>.</p>
        </div>
        <label>Season<select value={season} onChange={(e) => setSeason(e.target.value)}><option value="">All seasons</option>{(data?.seasons || []).map((s: string) => <option key={s}>{s}</option>)}</select></label>
      </div>
      {error && <ErrorNotice title="Season plan didn’t load" message={error} onRetry={load} />}
      {!data ? <SkeletonTable rows={4} columns={6} /> : cycles.length === 0 ? (
        <div className="card"><EmptyState icon="projects" title="No fields planned yet" line="Add a crop cycle for each field and season on the Farm page, then log what is done to it here."
          action={{ label: 'Open Farm', href: '/dashboard/projects/farm' }} /></div>
      ) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted small">Fields</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{cycles.length}</strong><span className="muted small">{area.toLocaleString()} {cycles[0]?.area_unit || 'acre'} under crop</span></div>
            <div className="card"><span className="muted small">Spent this season</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{money(spent)}</strong></div>
            <div className="card"><span className="muted small">Planned jobs</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{planned.length}</strong>{due.length > 0 && <span className="badge warn">{due.length} due now</span>}</div>
          </div>
          <div className="card table-wrap">
            <table>
              <thead><tr><th scope="col">Field</th><th scope="col">Crop</th><th scope="col" className={ps.hideSm}>Season</th><th scope="col" className={ps.hideSm}>Planted</th><th scope="col" className="num">Costs</th><th scope="col" className="num">Yield</th><th scope="col" className={`num ${ps.hideSm}`}>Per {cycles[0]?.area_unit || 'acre'}</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{cycles.map((c) => (
                <Fragment key={c.id}>
                  <tr>
                    <td><button type="button" className="link" aria-expanded={open === c.id} onClick={() => setOpen(open === c.id ? '' : c.id)}><strong>{c.field_name}</strong></button>{c.area && <div className="muted small">{num(c.area)} {c.area_unit}</div>}</td>
                    <td>{c.crop}{c.variety && <div className="muted small">{c.variety}</div>}</td>
                    <td className={ps.hideSm}>{c.season || '—'}</td>
                    <td className={ps.hideSm}>{c.planted_on ? formatDate(c.planted_on) : '—'}</td>
                    <td className="num">{money(c.costs)}</td>
                    <td className="num">{c.yield_qty ? `${num(c.yield_qty)} ${c.yield_unit}` : '—'}</td>
                    <td className={`num ${ps.hideSm}`}>{c.yield_per_area ? num(c.yield_per_area) : '—'}</td>
                    <td className="num"><button type="button" className="link" onClick={() => setLogFor({ cycle: c, row: { kind: 'spraying', done_on: today() } })}>Log activity</button></td>
                  </tr>
                  {open === c.id && (
                    <tr><td colSpan={8}>
                      {c.activities.length === 0 ? <p className="muted">Nothing logged on this field yet.</p> : (
                        <table>
                          <thead><tr><th scope="col">Date</th><th scope="col">Activity</th><th scope="col">Product and rate</th><th scope="col" className={ps.hideSm}>Area</th><th scope="col" className={ps.hideSm}>By</th><th scope="col" className="num">Cost</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
                          <tbody>{c.activities.map((a: any) => (
                            <tr key={a.id}>
                              <td>{a.done_on ? formatDate(a.done_on) : <span className="badge">Planned {a.planned_on ? formatDate(a.planned_on) : ''}</span>}</td>
                              <td>{KIND[a.kind]}{a.kind === 'harvest' && a.quantity && <div className="muted small">{num(a.quantity)} {a.quantity_unit}</div>}</td>
                              <td className="wrap">{a.product || '—'}{a.rate != null && <div className="muted small">{num(a.rate)} {a.rate_unit}{a.reentry_hours ? ` · re-entry ${a.reentry_hours} h` : ''}</div>}</td>
                              <td className={ps.hideSm}>{a.area_done ? num(a.area_done) : '—'}</td>
                              <td className={ps.hideSm}>{a.operator || '—'}{a.weather && <div className="muted small">{a.weather}</div>}</td>
                              <td className="num">{a.cost ? money(a.cost) : '—'}</td>
                              <td className="num"><button type="button" className="link" onClick={() => setLogFor({ cycle: c, row: a })}>Edit</button> <button type="button" className="link" disabled={busy} onClick={() => remove(a)}>Remove</button></td>
                            </tr>
                          ))}</tbody>
                        </table>
                      )}
                    </td></tr>
                  )}
                </Fragment>
              ))}</tbody>
            </table>
          </div>
        </>
      )}
      {logFor && <ActivityForm cycle={logFor.cycle} row={logFor.row} onClose={() => setLogFor(null)} onSaved={load} />}
    </div>
  );
}

function ActivityForm({ cycle, row, onClose, onSaved }: { cycle: any; row: any; onClose: () => void; onSaved: () => Promise<any> }) {
  const fields = ['kind', 'planned_on', 'done_on', 'product', 'rate', 'rate_unit', 'area_done', 'quantity', 'quantity_unit', 'operator', 'weather', 'reentry_hours', 'cost', 'notes'];
  const [form, setForm] = useState<Record<string, string>>(Object.fromEntries(fields.map((f) => [f, row[f] == null ? '' : String(row[f])])));
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const chemical = form.kind === 'spraying' || form.kind === 'fertiliser';
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'crop_activity_save', { p_cycle: cycle.id, p_id: row.id || null, p_data: form });
        toast.success(form.kind === 'harvest' && form.done_on ? 'Harvest logged' : 'Activity saved', { detail: form.kind === 'harvest' && form.done_on ? `${cycle.field_name} yield updated.` : undefined });
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={`${row.id ? 'Edit' : 'Log'} activity: ${cycle.field_name}`} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Activity<select value={form.kind} onChange={set('kind')}>{Object.entries(KIND).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Operator<input value={form.operator} onChange={set('operator')} maxLength={120} placeholder="Rashid Ali" /></label>
        </div>
        <div className="form-grid">
          <label>Planned for<input type="date" value={form.planned_on} onChange={set('planned_on')} /></label>
          <label>Done on<input type="date" value={form.done_on} onChange={set('done_on')} /></label>
        </div>
        {form.kind !== 'harvest' && (
          <div className="form-grid">
            <label>Product{chemical ? '' : ' (optional)'}<input value={form.product} onChange={set('product')} required={chemical} maxLength={160} placeholder={form.kind === 'spraying' ? 'Axial 100EC' : form.kind === 'fertiliser' ? 'Urea 46% N' : 'Certified seed'} /></label>
            <label>Rate<input type="number" min="0" step="any" value={form.rate} onChange={set('rate')} required={chemical} /></label>
            <label>Rate unit<input value={form.rate_unit} onChange={set('rate_unit')} maxLength={40} placeholder="ml/acre" list="rate-units" /></label>
          </div>
        )}
        <datalist id="rate-units">{['ml/acre', 'L/acre', 'g/acre', 'kg/acre', 'bag (50 kg)/acre', 'L/ha', 'kg/ha', 'mm'].map((u) => <option key={u} value={u} />)}</datalist>
        {form.kind === 'harvest' && (
          <div className="form-grid">
            <label>Yield<input type="number" min="0" step="any" value={form.quantity} onChange={set('quantity')} required={!!form.done_on} /></label>
            <label>Unit<select value={form.quantity_unit || cycle.yield_unit || 'kg'} onChange={set('quantity_unit')}>{['kg', 'tonne', 'maund', 'maund (40 kg)', 'bag', 'crate', 'litre'].map((u) => <option key={u}>{u}</option>)}</select></label>
          </div>
        )}
        <div className="form-grid">
          <label>Area covered ({cycle.area_unit})<input type="number" min="0" step="any" value={form.area_done} onChange={set('area_done')} /></label>
          <label>Cost<input type="number" min="0" step="0.01" value={form.cost} onChange={set('cost')} /></label>
        </div>
        {form.kind === 'spraying' && (
          <div className="form-grid">
            <label>Weather and wind<input value={form.weather} onChange={set('weather')} maxLength={120} placeholder="Calm, 4 km/h, 19°C" /></label>
            <label>Re-entry interval (hours)<input type="number" min="0" step="1" value={form.reentry_hours} onChange={set('reentry_hours')} /></label>
          </div>
        )}
        <label>Notes<textarea rows={2} value={form.notes} onChange={set('notes')} /></label>
        <p className="muted small">A cost is added to the crop cycle once the job is done. A harvest sets the field’s yield.</p>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}
