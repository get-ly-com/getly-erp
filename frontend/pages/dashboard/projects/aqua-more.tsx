import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { useRouter } from 'next/router';
import EmptyState from '@/components/EmptyState';
import Segmented from '@/components/ui/Segmented';
import ps from '@/styles/projects.module.css';
import { CsvPicker, FeedLinks } from '@/components/IndFeeds';
import Modal from '@/components/Modal';
import ProjectsNav from '@/components/ProjectsNav';
import { LoadState, when } from '@/components/SectorKit';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Aquaculture, the rest: feed taken out of stock, water quality, fair value of fish in the water (IAS 41),
// size grading at harvest, and the hatchery (broodstock, spawning, stocking fry).
export default function AquaMore() {
  return <AppShell><AquaMoreApp /></AppShell>;
}

type View = 'feed' | 'water' | 'value' | 'harvest' | 'hatchery';
const num = (v: any) => Number(v || 0);
const kg = (v: any) => `${num(v).toLocaleString(undefined, { maximumFractionDigits: 2 })} kg`;
const PARAMS: [string, string][] = [['temp_c', 'Temperature °C'], ['do_mg_l', 'Oxygen mg/L'], ['ph', 'pH'], ['ammonia_mg_l', 'Ammonia mg/L'], ['nitrite_mg_l', 'Nitrite mg/L'], ['salinity_ppt', 'Salinity ppt'], ['turbidity_ntu', 'Turbidity NTU']];

function AquaMoreApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const router = useRouter();
  const [view, setViewState] = useState<View>('feed');
  useEffect(() => {
    const q = router.query.view;
    if (typeof q === 'string' && ['feed', 'water', 'value', 'harvest', 'hatchery'].includes(q)) setViewState(q as View);
  }, [router.query.view]);
  const setView = (next: View) => {
    setViewState(next);
    router.replace({ pathname: router.pathname, query: next === 'feed' ? {} : { view: next } }, undefined, { shallow: true });
  };
  const alerts = (data?.units || []).filter((u: any) => (u.last?.alerts || []).length > 0);
  const stale = (data?.units || []).filter((u: any) => !u.last || Date.now() - Date.parse(u.last.at) > 2 * 86400000);
  const growingNow = data ? growing(data) : [];
  const load = useCallback(async () => {
    try { setData(await rpc('projects', 'aqua_more')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Feed, water, value and hatchery</h1>
          <p className="muted">Take feed out of stock as you use it, watch water quality in every pond, value the fish in the water at market price, grade the harvest by size and run the hatchery.</p>
        </div>
        <Link href="/dashboard/projects/fishing?tab=aqua" className="button">Ponds and batches</Link>
      </div>
      <LoadState error={error} data={data} reload={load} what="Aquaculture">
        {data && <>
          {data.units.length > 0 && (
            <p className={ps.headline}>{growingNow.length} batch{growingNow.length === 1 ? '' : 'es'} growing in {data.units.length} pond{data.units.length === 1 ? '' : 's'} or cage{data.units.length === 1 ? '' : 's'}; {alerts.length ? `${alerts.length} with water outside the safe range` : 'water is in range everywhere'}.</p>
          )}
          {(alerts.length > 0 || stale.length > 0) && (
            <div className={`${ps.callout} ${alerts.length ? ps.calloutDanger : ''}`} role="status">
              <span><b>Needs attention:</b> {[
                ...(alerts.length ? [`check water in ${alerts.map((u: any) => u.name).join(', ')}`] : []),
                ...(stale.length ? [`no reading in 2 days for ${stale.length} pond${stale.length === 1 ? '' : 's'}`] : [])
              ].join('; ')}.</span>
              {view !== 'water' && <button type="button" className="small always" onClick={() => setView('water')}>Water quality</button>}
            </div>
          )}
          <Segmented label="Aquaculture tools" value={view} onChange={setView}
            options={[
              { value: 'feed', label: 'Feed' },
              { value: 'water', label: alerts.length ? `Water · ${alerts.length} alert${alerts.length === 1 ? '' : 's'}` : 'Water' },
              { value: 'value', label: 'Fair value' },
              { value: 'harvest', label: 'Graded harvest' },
              { value: 'hatchery', label: 'Hatchery' }
            ]} />
          {data.units.length === 0 ? <div className="card"><EmptyState icon="projects" title="Add a pond or cage first" line="Everything here hangs off your ponds, cages and batches." action={{ label: 'Go to ponds and batches', href: '/dashboard/projects/fishing?tab=aqua' }} /></div> : <>
            {view === 'feed' && <Feed data={data} onDone={load} />}
            {view === 'water' && <Water data={data} onDone={load} />}
            {view === 'value' && <FairValue data={data} onDone={load} />}
            {view === 'harvest' && <Harvest data={data} onDone={load} />}
            {view === 'hatchery' && <Hatchery data={data} onDone={load} />}
          </>}
        </>}
      </LoadState>
    </div>
  );
}

const growing = (data: any) => data.batches.filter((b: any) => b.status === 'growing');

// ---------- Feed from stock ----------
function Feed({ data, onDone }: { data: any; onDone: () => void }) {
  const batches = growing(data);
  const [f, setF] = useState({ batch: batches[0]?.id || '', item: data.items[0]?.id || '', units: '', date: today(), note: '' });
  const { busy, run } = useSubmit();
  const item = data.items.find((i: any) => i.id === f.item);
  if (batches.length === 0) return <div className="card"><EmptyState compact icon="projects" title="No growing batches" line="Stock a batch first." action={{ label: 'Stock a batch', href: '/dashboard/projects/fishing?tab=aqua' }} /></div>;
  if (data.items.length === 0) return <div className="card"><EmptyState compact icon="inventory" title="No feed in stock" line="Add your feed as a stock item in Inventory (set its weight per bag), receive it, then use it here." action={{ label: 'Open Inventory', onClick: () => { window.location.href = '/dashboard/inventory'; } }} /></div>;
  return (
    <div className="card stack">
      <p className="muted">Feed you use comes out of stock at its average cost and is added to the batch&rsquo;s feed log, so feed conversion and cost per kg stay right without typing the cost.</p>
      <form className="grid two" onSubmit={(e) => { e.preventDefault(); run(async () => {
        try {
          const r: any = await rpc('projects', 'aqua_feed_from_stock', { p_batch: f.batch, p_item: f.item, p_units: Number(f.units), p_date: f.date, p_note: f.note });
          toast.success(`${kg(r.feed_kg_logged)} of feed logged at ${money(r.feed_cost)}`); setF({ ...f, units: '', note: '' }); onDone();
        } catch (err: any) { toast.error(err.message); }
      }); }}>
        <label className="field"><span>Batch</span><select value={f.batch} onChange={(e) => setF({ ...f, batch: e.target.value })}>{batches.map((b: any) => <option key={b.id} value={b.id}>{b.unit}: {b.species}, stocked {formatDate(b.stocked_on)}</option>)}</select></label>
        <label className="field"><span>Feed stock item</span><select value={f.item} onChange={(e) => setF({ ...f, item: e.target.value })}>{data.items.map((i: any) => <option key={i.id} value={i.id}>{i.name} ({i.quantity} {i.unit || 'units'} in stock)</option>)}</select></label>
        <label className="field"><span>How many {item?.unit || 'units'}</span><input type="number" min="1" step="1" required value={f.units} onChange={(e) => setF({ ...f, units: e.target.value })} />
          <span className="muted small">{item?.weight_kg ? `Each is ${item.weight_kg} kg` : 'No weight per unit set, so each unit counts as 1 kg'}</span></label>
        <label className="field"><span>Date</span><input type="date" value={f.date} onChange={(e) => setF({ ...f, date: e.target.value })} /></label>
        <label className="field"><span>Note (optional)</span><input value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} /></label>
        <div style={{ display: 'flex', alignItems: 'flex-end', justifyContent: 'flex-end' }}><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Take out of stock'}</button></div>
      </form>
      <div className="table-wrap"><table><thead><tr><th scope="col">Batch</th><th scope="col" className="num">Feed so far</th><th scope="col" className="num">Feed conversion</th><th scope="col" className="num">Cost so far</th></tr></thead>
        <tbody>{batches.map((b: any) => <tr key={b.id}><td>{b.unit}: {b.species}</td><td className="num">{kg(b.feed_kg)}</td><td className="num">{b.fcr ?? '—'}</td><td className="num">{money(b.total_cost)}</td></tr>)}</tbody></table></div>
    </div>
  );
}

// ---------- Water quality ----------
function Water({ data, onDone }: { data: any; onDone: () => void }) {
  const [f, setF] = useState<Record<string, string>>({ unit: data.units[0]?.id || '', at: '' });
  const [limits, setLimits] = useState(false);
  const [pond, setPond] = useState('');
  const readings = data.readings.filter((r: any) => !pond || r.unit === pond);
  const { busy, run } = useSubmit();
  const add = (rowsIn: any[]) => run(async () => {
    try { const n = await rpc('projects', 'aqua_water_import', { p_rows: rowsIn }); toast.success(`${n} readings added`); onDone(); } catch (err: any) { toast.error(err.message); }
  });
  const label = (p: string) => PARAMS.find(([k]) => k === p)?.[1] || p;
  return (
    <div className="stack">
      <div className="card table-wrap">
        <table><caption className="sr-only">Latest water reading per pond. Values outside the safe range are marked with “!”.</caption><thead><tr><th scope="col">Pond or cage</th><th scope="col" className={ps.hideSm}>Last reading</th><th scope="col">Status</th>{PARAMS.map(([k, l]) => <th key={k} className={`num ${ps.hideSm}`}>{l}</th>)}</tr></thead>
          <tbody>{data.units.map((u: any) => {
            const r = u.last; const bad = new Set((r?.alerts || []).map((a: any) => a.param));
            return (
              <tr key={u.id}><td><strong>{u.name}</strong></td><td className={ps.hideSm}>{r ? when(r.at) : <span className="muted">None yet</span>}</td>
                <td>{!r ? <span className="muted">No reading</span> : bad.size ? <span className="badge danger">Check: {Array.from(bad).map((p: any) => label(p)).join(', ')}</span> : <span className="badge success">OK</span>}</td>
                {PARAMS.map(([k]) => <td key={k} className={`num ${ps.hideSm} ${bad.has(k) ? ps.late : ''}`}>{r?.[k] ?? '—'}{bad.has(k) ? ' !' : ''}</td>)}</tr>
            );
          })}</tbody></table>
      </div>
      <div className="card stack">
        <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}><strong>Add a reading by hand</strong>{data.can_manage && <button type="button" className="link" onClick={() => setLimits(true)}>Set safe ranges</button>}</div>
        <form className="grid two" onSubmit={(e) => { e.preventDefault(); add([{ ...f, unit_id: f.unit, at: f.at ? new Date(f.at).toISOString() : '' }]); }}>
          <label className="field"><span>Pond or cage</span><select value={f.unit} onChange={(e) => setF({ ...f, unit: e.target.value })}>{data.units.map((u: any) => <option key={u.id} value={u.id}>{u.name}</option>)}</select></label>
          <label className="field"><span>When</span><input type="datetime-local" value={f.at} onChange={(e) => setF({ ...f, at: e.target.value })} /></label>
          {PARAMS.map(([k, l]) => <label key={k} className="field"><span>{l}</span><input type="number" step="any" value={f[k] || ''} onChange={(e) => setF({ ...f, [k]: e.target.value })} /></label>)}
          <div style={{ display: 'flex', alignItems: 'flex-end', justifyContent: 'flex-end' }}><button disabled={busy} aria-busy={busy || undefined}>{busy ? 'Adding…' : 'Add reading'}</button></div>
        </form>
        <CsvPicker label="Or upload a logger export (CSV)" columns={`unit (pond name), at, ${PARAMS.map(([k]) => k).join(', ')}`} onRows={(r) => r.length && add(r)} />
      </div>
      {data.readings.length > 0 && (<>
        <label className="field"><span>Show readings for</span><select value={pond} onChange={(e) => setPond(e.target.value)}>
          <option value="">All ponds ({data.readings.length})</option>
          {Array.from(new Set<string>(data.readings.map((r: any) => r.unit))).map((u) => <option key={u} value={u}>{u} ({data.readings.filter((r: any) => r.unit === u).length})</option>)}
        </select></label>
        <p className="sr-only" role="status" aria-live="polite">{readings.length} readings shown</p>
        {readings.length === 0 && pond && <EmptyState compact icon="search" title="No readings for this pond" line="Pick another pond or show all." action={{ label: 'Show all ponds', onClick: () => setPond('') }} />}
        <div className="card table-wrap"><table><caption className="sr-only">Recent water readings</caption><thead><tr><th scope="col">When</th><th scope="col">Pond</th>{PARAMS.map(([k, l]) => <th key={k} className={`num ${ps.hideSm}`}>{l}</th>)}<th scope="col" className={ps.hideSm}>From</th></tr></thead>
          <tbody>{readings.slice(0, 60).map((r: any) => <tr key={r.id}><td>{when(r.at)}</td><td>{r.unit}</td>{PARAMS.map(([k]) => <td key={k} className={`num ${ps.hideSm}`}>{r[k] ?? '—'}</td>)}<td className={ps.hideSm}>{({ manual: 'By hand', csv: 'File', feed: 'Sensor' } as any)[r.source]}</td></tr>)}</tbody></table></div>
      </>)}
      <FeedLinks feed="water" canManage={data.can_manage} />
      {limits && <Limits data={data} onClose={() => setLimits(false)} onSaved={onDone} />}
    </div>
  );
}

function Limits({ data, onClose, onSaved }: { data: any; onClose: () => void; onSaved: () => void }) {
  const [l, setL] = useState<Record<string, { min: string; max: string }>>(Object.fromEntries(PARAMS.map(([k]) => [k, { min: data.limits[k]?.min ?? '', max: data.limits[k]?.max ?? '' }])));
  const { busy, run } = useSubmit();
  return (
    <Modal title="Safe ranges" onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
        try { await rpc('projects', 'aqua_water_limits_save', { p_limits: l }); toast.success('Saved'); onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
      }); }}>
        <p className="muted small">Readings outside these ranges are flagged. Leave both empty to stop checking a reading.</p>
        {PARAMS.map(([k, label]) => (
          <div key={k} className="grid two"><label className="field"><span>{label}, lowest</span><input type="number" step="any" value={l[k].min} onChange={(e) => setL({ ...l, [k]: { ...l[k], min: e.target.value } })} /></label>
            <label className="field"><span>highest</span><input type="number" step="any" value={l[k].max} onChange={(e) => setL({ ...l, [k]: { ...l[k], max: e.target.value } })} /></label></div>
        ))}
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Savingâ€¦' : 'Save'}</button></div>
      </form>
    </Modal>
  );
}

// ---------- Fair value (IAS 41) ----------
function FairValue({ data, onDone }: { data: any; onDone: () => void }) {
  const batches = growing(data);
  const [f, setF] = useState({ batch: batches[0]?.id || '', price: '', cts: '5', date: today() });
  const [preview, setPreview] = useState<any>(null);
  const { busy, run } = useSubmit();
  const go = (post: boolean) => run(async () => {
    if (post && !(await confirmDialog(`Post ${money(preview?.fair_value)} as the fair value to your books? The change of ${money(preview?.change)} goes to profit and loss.`))) return;
    try {
      const r: any = await rpc('projects', 'aqua_fair_value_run', { p_batch: f.batch, p_date: f.date, p_price: Number(f.price), p_cts_pct: Number(f.cts), p_post: post });
      if (post) { toast.success(`Fair value posted: ${money(r.fair_value)} (change ${money(r.change)})`); setPreview(null); onDone(); } else setPreview(r);
    } catch (err: any) { toast.error(err.message); }
  });
  if (!data.can_manage) return <div className="card"><EmptyState compact icon="money" title="Owners and admins only" line="Valuing fish in the water posts to your books." /></div>;
  if (batches.length === 0) return <div className="card"><EmptyState compact icon="projects" title="No growing batches" line="Stock a batch first." /></div>;
  const b = batches.find((x: any) => x.id === f.batch);
  return (
    <div className="stack">
      <div className="card stack">
        <p className="muted">Fish still growing are a living asset. At each month end, value them at what they would sell for today (weight in the water × market price per kg, less the cost of getting them to market). The rise or fall goes to your profit and loss, and the batch goes into stock at that value when harvested.</p>
        <div className="grid two">
          <label className="field"><span>Batch</span><select value={f.batch} onChange={(e) => { setF({ ...f, batch: e.target.value }); setPreview(null); }}>{batches.map((x: any) => <option key={x.id} value={x.id}>{x.unit}: {x.species} ({kg(x.biomass_kg)} in the water)</option>)}</select></label>
          <label className="field"><span>Valuation date</span><input type="date" value={f.date} onChange={(e) => setF({ ...f, date: e.target.value })} /></label>
          <label className="field"><span>Market price per kg</span><input type="number" min="0" step="any" value={f.price} onChange={(e) => { setF({ ...f, price: e.target.value }); setPreview(null); }} /></label>
          <label className="field"><span>Costs to sell (% of value)</span><input type="number" min="0" max="99" step="any" value={f.cts} onChange={(e) => { setF({ ...f, cts: e.target.value }); setPreview(null); }} /><span className="muted small">Harvesting, transport and market fees</span></label>
        </div>
        {preview && <p aria-live="polite">Value today <strong>{money(preview.fair_value)}</strong> for {kg(preview.biomass_kg)}. Last value {money(preview.carrying_before)}, so the change is <strong>{money(preview.change)}</strong>.</p>}
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}><button type="button" disabled={busy || !f.price} onClick={() => go(false)}>Work it out</button><button type="button" className="primary" disabled={busy || !preview} aria-busy={busy || undefined} onClick={() => go(true)}>{busy ? 'Working…' : 'Post to the books'}</button></div>
      </div>
      {b && b.valuations.length > 0 && (
        <div className="card table-wrap"><table><thead><tr><th scope="col">Date</th><th scope="col" className={`num ${ps.hideSm}`}>Weight</th><th scope="col" className={`num ${ps.hideSm}`}>Price/kg</th><th scope="col" className={`num ${ps.hideSm}`}>Costs to sell</th><th scope="col" className="num">Fair value</th><th scope="col" className="num">Change</th></tr></thead>
          <tbody>{b.valuations.map((v: any) => <tr key={v.id}><td>{formatDate(v.valued_on)}{v.at_harvest && <span className="muted"> (harvest)</span>}</td><td className={`num ${ps.hideSm}`}>{kg(v.biomass_kg)}</td><td className={`num ${ps.hideSm}`}>{money(v.price_per_kg)}</td><td className={`num ${ps.hideSm}`}>{num(v.costs_to_sell_pct)}%</td><td className="num">{money(v.fair_value)}</td><td className="num">{money(v.change)}</td></tr>)}</tbody></table></div>
      )}
    </div>
  );
}

// ---------- Graded harvest ----------
function Harvest({ data, onDone }: { data: any; onDone: () => void }) {
  const batches = growing(data);
  const [batch, setBatch] = useState(batches[0]?.id || '');
  const [date, setDate] = useState(today());
  const [price, setPrice] = useState('');
  const [grades, setGrades] = useState<any[]>([{ grade: 'Large', kg: '', item_id: '', count: '', price_per_kg: '' }, { grade: 'Medium', kg: '', item_id: '', count: '', price_per_kg: '' }, { grade: 'Small', kg: '', item_id: '', count: '', price_per_kg: '' }]);
  const { busy, run } = useSubmit();
  const b = batches.find((x: any) => x.id === batch);
  const used = grades.filter((g) => num(g.kg) > 0);
  const setG = (i: number, k: string, v: string) => setGrades(grades.map((g, j) => (j === i ? { ...g, [k]: v } : g)));
  const harvested = data.batches.filter((x: any) => x.grades.length > 0);
  return (
    <div className="stack">
      {!data.can_manage ? <div className="card"><EmptyState compact icon="money" title="Owners and admins only" line="Harvest posts stock to your books." /></div> : batches.length === 0 ? <div className="card"><EmptyState compact icon="projects" title="No growing batches" line="Stock a batch first." /></div> : (
        <div className="card stack">
          <p className="muted">Split the harvest into size classes. Each class goes into its own stock item. The batch&rsquo;s value is shared out by weight, or by each class&rsquo;s market price if you enter one.</p>
          <div className="grid two">
            <label className="field"><span>Batch</span><select value={batch} onChange={(e) => setBatch(e.target.value)}>{batches.map((x: any) => <option key={x.id} value={x.id}>{x.unit}: {x.species}</option>)}</select></label>
            <label className="field"><span>Harvest date</span><input type="date" value={date} onChange={(e) => setDate(e.target.value)} /></label>
            {b?.valuations?.length > 0 && <label className="field"><span>Market price per kg today (fair value batches)</span><input type="number" step="any" value={price} onChange={(e) => setPrice(e.target.value)} placeholder={`Last: ${b.valuations[0].price_per_kg}`} /></label>}
          </div>
          <div className="table-wrap"><table><thead><tr><th scope="col">Size class</th><th scope="col">kg</th><th scope="col">Fish count</th><th scope="col">Into stock item</th><th scope="col">Price/kg (optional)</th><th /></tr></thead>
            <tbody>{grades.map((g, i) => (
              <tr key={i}><td><input value={g.grade} onChange={(e) => setG(i, 'grade', e.target.value)} /></td>
                <td><input type="number" min="0" step="any" value={g.kg} onChange={(e) => setG(i, 'kg', e.target.value)} style={{ width: 90 }} /></td>
                <td><input type="number" min="0" step="1" value={g.count} onChange={(e) => setG(i, 'count', e.target.value)} style={{ width: 90 }} /></td>
                <td><select value={g.item_id} onChange={(e) => setG(i, 'item_id', e.target.value)}><option value="">Choose…</option>{data.items.map((it: any) => <option key={it.id} value={it.id}>{it.name}</option>)}</select></td>
                <td><input type="number" min="0" step="any" value={g.price_per_kg} onChange={(e) => setG(i, 'price_per_kg', e.target.value)} style={{ width: 90 }} /></td>
                <td><button className="link" onClick={() => setGrades(grades.filter((_, j) => j !== i))}>Remove</button></td></tr>
            ))}</tbody></table></div>
          <div style={{ display: 'flex', gap: 8, justifyContent: 'space-between' }}>
            <button onClick={() => setGrades([...grades, { grade: '', kg: '', item_id: '', count: '', price_per_kg: '' }])}>Add a size class</button>
            <button className="primary" disabled={busy || used.length === 0} onClick={() => run(async () => {
              try {
                const r: any = await rpc('projects', 'aqua_harvest_graded', { p_batch: batch, p_grades: used, p_date: date, p_price: price ? Number(price) : null });
                toast.success(`Harvested ${kg(used.reduce((n, g) => n + num(g.kg), 0))} into stock, ${money(r.value)}${r.at_fair_value ? ' at fair value' : ' at cost'}`); onDone();
              } catch (err: any) { toast.error(err.message); }
            })}>Harvest {kg(used.reduce((n, g) => n + num(g.kg), 0))}</button>
          </div>
        </div>
      )}
      {harvested.map((x: any) => (
        <div className="card table-wrap" key={x.id}><strong>{x.unit}: {x.species}, harvested</strong>
          <table><thead><tr><th scope="col">Size class</th><th scope="col" className="num">kg</th><th scope="col" className="num">Fish</th><th scope="col">Stock item</th><th scope="col" className="num">Value</th><th scope="col" className="num">Per kg</th></tr></thead>
            <tbody>{x.grades.map((g: any, i: number) => <tr key={i}><td>{g.grade}</td><td className="num">{kg(g.kg)}</td><td className="num">{g.fish_count ?? '—'}</td><td>{g.item}</td><td className="num">{money(g.value)}</td><td className="num">{money(g.cost_per_kg)}</td></tr>)}</tbody></table></div>
      ))}
    </div>
  );
}

// ---------- Hatchery ----------
function Hatchery({ data, onDone }: { data: any; onDone: () => void }) {
  const [fish, setFish] = useState<any>(null);
  const [spawn, setSpawn] = useState<any>(null);
  const [stock, setStock] = useState<any>(null);
  const active = data.broodstock.filter((b: any) => b.status === 'active');
  return (
    <div className="stack">
      <div style={{ display: 'flex', gap: 'var(--s-2)', justifyContent: 'flex-end', flexWrap: 'wrap' }}><button type="button" onClick={() => setFish({ sex: 'female', status: 'active' })}>Add a broodfish</button><button type="button" className="primary" disabled={active.length === 0} onClick={() => setSpawn({ spawned_on: today(), females: [], males: [] })}>Record a spawning</button></div>
      {data.broodstock.length === 0 ? <div className="card"><EmptyState compact icon="projects" title="No broodstock yet" line="Register each parent fish with its tag, then record spawnings and stock the fry into ponds." action={{ label: 'Add a broodfish', onClick: () => setFish({ sex: 'female', status: 'active' }) }} /></div> : (
        <div className="card table-wrap"><table><thead><tr><th scope="col">Tag</th><th scope="col">Species</th><th scope="col" className={ps.hideSm}>Sex</th><th scope="col" className={ps.hideSm}>Tank</th><th scope="col" className={`num ${ps.hideSm}`}>Weight</th><th scope="col" className={ps.hideSm}>Source</th><th scope="col">Status</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>{data.broodstock.map((b: any) => <tr key={b.id}><td><strong>{b.tag}</strong></td><td>{b.species}</td><td className={ps.hideSm}>{b.sex}</td><td className={ps.hideSm}>{b.unit || '—'}</td><td className={`num ${ps.hideSm}`}>{b.weight_g ? `${b.weight_g} g` : '—'}</td><td className={ps.hideSm}>{b.source || '—'}</td><td>{b.status}</td><td className="num"><button type="button" className="link" onClick={() => setFish(b)} aria-label={`Edit ${b.tag}`}>Edit</button></td></tr>)}</tbody></table></div>
      )}
      {data.spawns.length > 0 && (
        <div className="card table-wrap"><table><thead><tr><th scope="col">Date</th><th scope="col">Species</th><th scope="col" className={ps.hideSm}>Females</th><th scope="col" className={ps.hideSm}>Males</th><th scope="col" className={`num ${ps.hideSm}`}>Eggs</th><th scope="col" className={`num ${ps.hideSm}`}>Hatched</th><th scope="col" className="num">Fry</th><th scope="col" className="num">Stocked out</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>{data.spawns.map((s: any) => <tr key={s.id}><td>{formatDate(s.spawned_on)}</td><td>{s.species}</td><td className={ps.hideSm}>{s.female_tags || '—'}</td><td className={ps.hideSm}>{s.male_tags || '—'}</td><td className={`num ${ps.hideSm}`}>{s.eggs ?? '—'}</td><td className={`num ${ps.hideSm}`}>{s.hatched ?? '—'}</td><td className="num">{s.fry_count ?? '—'}</td><td className="num">{s.moved}</td>
            <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}><button type="button" className="link" onClick={() => setSpawn({ ...s, females: s.females, males: s.males })} aria-label={`Edit spawning of ${formatDate(s.spawned_on)}`}>Edit</button>{' '}<button type="button" className="link" aria-label={`Stock fry from ${formatDate(s.spawned_on)}`} disabled={!s.fry_count || num(s.moved) >= num(s.fry_count)} onClick={() => setStock(s)}>Stock fry</button></td></tr>)}</tbody></table></div>
      )}
      {fish && <BroodForm row={fish} units={data.units} onClose={() => setFish(null)} onSaved={onDone} />}
      {spawn && <SpawnForm row={spawn} brood={active} onClose={() => setSpawn(null)} onSaved={onDone} />}
      {stock && <StockFry spawn={stock} units={data.units} onClose={() => setStock(null)} onSaved={onDone} />}
    </div>
  );
}

function BroodForm({ row, units, onClose, onSaved }: { row: any; units: any[]; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ tag: row.tag || '', species: row.species || '', sex: row.sex || 'unknown', unit_id: row.unit_id || '', source: row.source || '', acquired_on: row.acquired_on || '', weight_g: row.weight_g ?? '', status: row.status || 'active', notes: row.notes || '' });
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setF({ ...f, [k]: e.target.value });
  return (
    <Modal title={row.id ? `Broodfish ${row.tag}` : 'Add a broodfish'} onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
        try { await rpc('projects', 'aqua_brood_save', { p_data: f, p_id: row.id || null }); toast.success('Saved'); onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
      }); }}>
        <div className="grid two">
          <label className="field"><span>Tag or PIT number</span><input required value={f.tag} onChange={set('tag')} /></label>
          <label className="field"><span>Species</span><input required value={f.species} onChange={set('species')} /></label>
          <label className="field"><span>Sex</span><select value={f.sex} onChange={set('sex')}><option value="female">Female</option><option value="male">Male</option><option value="unknown">Not known</option></select></label>
          <label className="field"><span>Tank or pond</span><select value={f.unit_id} onChange={set('unit_id')}><option value="">—</option>{units.map((u) => <option key={u.id} value={u.id}>{u.name}</option>)}</select></label>
          <label className="field"><span>Where it came from</span><input value={f.source} onChange={set('source')} /></label>
          <label className="field"><span>Date acquired</span><input type="date" value={f.acquired_on} onChange={set('acquired_on')} /></label>
          <label className="field"><span>Weight (g)</span><input type="number" step="any" value={f.weight_g} onChange={set('weight_g')} /></label>
          <label className="field"><span>Status</span><select value={f.status} onChange={set('status')}><option value="active">In use</option><option value="retired">Retired</option><option value="dead">Died</option></select></label>
        </div>
        <label className="field"><span>Notes</span><textarea value={f.notes} onChange={set('notes')} /></label>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Savingâ€¦' : 'Save'}</button></div>
      </form>
    </Modal>
  );
}

function SpawnForm({ row, brood, onClose, onSaved }: { row: any; brood: any[]; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState<any>({ spawned_on: row.spawned_on || today(), species: row.species || brood[0]?.species || '', females: row.females || [], males: row.males || [], eggs: row.eggs ?? '', fertilised_pct: row.fertilised_pct ?? '', hatched: row.hatched ?? '', fry_count: row.fry_count ?? '', cost: row.cost ?? '', notes: row.notes || '' });
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setF({ ...f, [k]: e.target.value });
  const toggle = (k: 'females' | 'males', id: string) => setF({ ...f, [k]: f[k].includes(id) ? f[k].filter((x: string) => x !== id) : [...f[k], id] });
  return (
    <Modal title={row.id ? 'Edit spawning' : 'Record a spawning'} onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
        try { await rpc('projects', 'aqua_spawn_save', { p_data: f, p_id: row.id || null }); toast.success('Saved'); onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
      }); }}>
        <div className="grid two">
          <label className="field"><span>Date</span><input type="date" required value={f.spawned_on} onChange={set('spawned_on')} /></label>
          <label className="field"><span>Species</span><input required value={f.species} onChange={set('species')} /></label>
        </div>
        <div className="grid two">
          <div className="field"><span>Females</span>{brood.filter((b) => b.sex !== 'male').map((b) => <label key={b.id} style={{ display: 'flex', gap: 6 }}><input type="checkbox" checked={f.females.includes(b.id)} onChange={() => toggle('females', b.id)} />{b.tag}</label>)}</div>
          <div className="field"><span>Males</span>{brood.filter((b) => b.sex !== 'female').map((b) => <label key={b.id} style={{ display: 'flex', gap: 6 }}><input type="checkbox" checked={f.males.includes(b.id)} onChange={() => toggle('males', b.id)} />{b.tag}</label>)}</div>
        </div>
        <div className="grid two">
          <label className="field"><span>Eggs</span><input type="number" min="0" value={f.eggs} onChange={set('eggs')} /></label>
          <label className="field"><span>Fertilised %</span><input type="number" min="0" max="100" step="any" value={f.fertilised_pct} onChange={set('fertilised_pct')} /></label>
          <label className="field"><span>Hatched</span><input type="number" min="0" value={f.hatched} onChange={set('hatched')} /></label>
          <label className="field"><span>Fry ready to stock</span><input type="number" min="0" value={f.fry_count} onChange={set('fry_count')} /></label>
          <label className="field"><span>Hatchery cost</span><input type="number" min="0" step="any" value={f.cost} onChange={set('cost')} /><span className="muted small">Shared across the batches the fry go into</span></label>
        </div>
        <label className="field"><span>Notes</span><textarea value={f.notes} onChange={set('notes')} /></label>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Savingâ€¦' : 'Save'}</button></div>
      </form>
    </Modal>
  );
}

function StockFry({ spawn, units, onClose, onSaved }: { spawn: any; units: any[]; onClose: () => void; onSaved: () => void }) {
  const left = num(spawn.fry_count) - num(spawn.moved);
  const [f, setF] = useState({ unit: units[0]?.id || '', count: String(left), avg: '', date: today() });
  const { busy, run } = useSubmit();
  return (
    <Modal title="Stock fry into a pond" onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
        try { await rpc('projects', 'aqua_spawn_to_batch', { p_spawn: spawn.id, p_unit: f.unit, p_count: Number(f.count), p_avg_g: Number(f.avg || 0), p_date: f.date }); toast.success('New batch stocked'); onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
      }); }}>
        <p className="muted">{left.toLocaleString()} fry left from the spawning of {formatDate(spawn.spawned_on)}.</p>
        <label className="field"><span>Pond or cage</span><select value={f.unit} onChange={(e) => setF({ ...f, unit: e.target.value })}>{units.map((u) => <option key={u.id} value={u.id}>{u.name}</option>)}</select></label>
        <div className="grid two">
          <label className="field"><span>How many</span><input type="number" min="1" max={left} required value={f.count} onChange={(e) => setF({ ...f, count: e.target.value })} /></label>
          <label className="field"><span>Average weight (g)</span><input type="number" min="0" step="any" value={f.avg} onChange={(e) => setF({ ...f, avg: e.target.value })} /></label>
          <label className="field"><span>Date</span><input type="date" value={f.date} onChange={(e) => setF({ ...f, date: e.target.value })} /></label>
        </div>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Stocking…' : 'Stock'}</button></div>
      </form>
    </Modal>
  );
}
