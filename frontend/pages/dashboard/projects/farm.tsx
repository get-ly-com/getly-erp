import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import { BarChart } from '@/components/ui/DataViz';
import ps from '@/styles/projects.module.css';
import Modal from '@/components/Modal';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Farm: crop cycles per field (planting to harvest, costs and yield) and the livestock register.
export default function Farm() {
  return <AppShell><FarmApp /></AppShell>;
}

type Tab = 'crops' | 'livestock';
const num = (v: any) => Number(v || 0);

function FarmApp() {
  const router = useRouter();
  const [tab, setTabState] = useState<Tab>('crops');
  useEffect(() => { if (router.query.tab === 'livestock' || router.query.tab === 'crops') setTabState(router.query.tab); }, [router.query.tab]);
  const setTab = (next: Tab) => {
    setTabState(next);
    router.replace({ pathname: router.pathname, query: next === 'crops' ? {} : { tab: next } }, undefined, { shallow: true });
  };
  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Farm</h1>
          <p className="muted">Each crop from planting to harvest with what it cost, and every animal from birth to sale.</p>
        </div>
        <div className="actions"><Link href="/dashboard/projects/farm-season" className="button">Season plan and field log</Link></div>
      </div>
      <Segmented label="Farm section" value={tab} onChange={setTab}
        options={[{ value: 'crops', label: 'Crop cycles' }, { value: 'livestock', label: 'Livestock' }]} />
      {tab === 'crops' ? <Crops /> : <Livestock />}
    </div>
  );
}

// ---------- Crop cycles ----------

const CROP_STATUS: Record<string, string> = { planned: 'Planned', planted: 'Planted', growing: 'Growing', harvested: 'Harvested', failed: 'Failed' };

function Crops() {
  const [list, setList] = useState<any[] | null>(null);
  const [editing, setEditing] = useState<any>(null);
  const [costFor, setCostFor] = useState<any>(null);
  const [error, setError] = useState('');
  const [show, setShow] = useState<'active' | 'harvested' | 'failed' | 'all'>('active');
  const [search, setSearch] = useState('');
  const load = () => rpc('projects', 'crop_cycles_list').then((d: any) => { setList(d); setError(''); }).catch((err) => { setError(err.message); setList([]); });
  useEffect(() => { load(); }, []);

  const active = (list || []).filter((c) => !['harvested', 'failed'].includes(c.status));
  const spent = (list || []).reduce((s, c) => s + num(c.total_cost), 0);
  const overdue = active.filter((c) => c.expected_harvest && c.expected_harvest < today());
  const countOf = (key: string) => (key === 'all' ? (list || []).length : key === 'active' ? active.length : (list || []).filter((c) => c.status === key).length);
  const words = search.trim().toLowerCase();
  const shown = (show === 'all' ? list || [] : show === 'active' ? active : (list || []).filter((c) => c.status === show))
    .filter((c) => !words || `${c.field_name} ${c.crop} ${c.variety || ''} ${c.season || ''}`.toLowerCase().includes(words));
  const clear = () => { setShow('all'); setSearch(''); };

  return (
    <div className="stack">
      <ErrorNotice message={error} onRetry={load} />
      {list && list.length > 0 && (
        <p className={ps.headline}>{active.length} crop{active.length === 1 ? '' : 's'} in the ground, <span className="num">{money(spent)}</span> spent across all cycles.</p>
      )}
      {overdue.length > 0 && (
        <div className={ps.callout} role="status">
          <span><b>Harvest is overdue</b> for {overdue.slice(0, 3).map((c) => `${c.crop} in ${c.field_name}`).join(', ')}{overdue.length > 3 ? ` and ${overdue.length - 3} more` : ''}. Record the harvest or move the date.</span>
        </div>
      )}
      <div className={ps.toolbar}>
        {list && list.length > 0 && (
          <>
            <input type="search" aria-label="Search crop cycles" placeholder="Field, crop or season" value={search} onChange={(e) => setSearch(e.target.value)} />
            <Segmented label="Show crop cycles" size="sm" value={show} onChange={setShow}
              options={(['active', 'harvested', 'failed', 'all'] as const).map((key) => ({ value: key, label: `${key === 'active' ? 'Active' : key === 'all' ? 'All' : CROP_STATUS[key]} ${countOf(key)}` }))} />
            {(show !== 'active' || search) && <button type="button" className="small ghost always" onClick={() => { setShow('active'); setSearch(''); }}>Clear filters</button>}
          </>
        )}
        <button type="button" className="primary" style={{ marginLeft: 'auto' }} onClick={() => setEditing({ status: 'planned', area_unit: 'acre', yield_unit: 'kg' })}>New crop cycle</button>
      </div>
      {!list ? <SkeletonTable rows={4} columns={7} /> : list.length === 0 ? (
        error ? null : <div className="card"><EmptyState icon="projects" title="No crop cycles yet" line="Start one for each field and season. Add seed, fertiliser and labour costs as you go, then the yield at harvest."
          action={{ label: 'New crop cycle', onClick: () => setEditing({ status: 'planned', area_unit: 'acre', yield_unit: 'kg' }) }} /></div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="No crop cycles match" action={{ label: 'Clear filters', onClick: clear }} /></div>
      ) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted">In the ground</span><strong>{active.length}</strong></div>
            <div className="card"><span className="muted">Total costs</span><strong>{money(spent)}</strong></div>
            <div className="card"><span className="muted">Harvested</span><strong>{list.filter((c) => c.status === 'harvested').length}</strong></div>
          </div>
          {shown.length > 1 && (
            <div className="card">
              <BarChart label="Costs by crop cycle" rows={shown.slice(0, 12).map((c) => ({ key: c.id, label: `${c.crop} · ${c.field_name}`, value: num(c.total_cost) }))}
                fmt={(n) => money(n)} summary={<>Costs of the {Math.min(12, shown.length)} cycles shown. Hover or use arrow keys for each value; the table below has them all.</>} />
            </div>
          )}
          <div className="card table-wrap">
            <table>
              <thead><tr><th scope="col">Field</th><th scope="col">Crop</th><th scope="col" className={ps.hideSm}>Season</th><th scope="col" className={ps.hideSm}>Planted</th><th scope="col" className={ps.hideSm}>Harvest</th><th scope="col" className="num">Costs</th><th scope="col" className={`num ${ps.hideSm}`}>Yield</th><th scope="col" className={`num ${ps.hideSm}`}>Cost per unit</th><th scope="col">Status</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{shown.map((c) => {
                const late = !['harvested', 'failed'].includes(c.status) && c.expected_harvest && c.expected_harvest < today();
                const perUnit = num(c.yield_qty) > 0 ? num(c.total_cost) / num(c.yield_qty) : null;
                return (
                  <tr key={c.id}>
                    <td><strong>{c.field_name}</strong>{c.area && <span className="muted"> · {num(c.area)} {c.area_unit}</span>}</td>
                    <td>{c.crop}{c.variety && <span className="muted"> ({c.variety})</span>}</td>
                    <td className={ps.hideSm}>{c.season || '—'}</td>
                    <td className={ps.hideSm}>{c.planted_on ? formatDate(c.planted_on) : '—'}</td>
                    <td className={ps.hideSm}>{c.harvested_on ? formatDate(c.harvested_on) : c.expected_harvest ? <span className={late ? ps.late : 'muted'}>{late ? 'Overdue · ' : 'Expected '}{formatDate(c.expected_harvest)}</span> : '—'}</td>
                    <td className="num">{money(c.total_cost)}</td>
                    <td className={`num ${ps.hideSm}`}>{c.yield_qty ? `${num(c.yield_qty)} ${c.yield_unit}` : '—'}</td>
                    <td className={`num ${ps.hideSm}`}>{perUnit === null ? '—' : `${money(perUnit)}/${c.yield_unit}`}</td>
                    <td><span className={`badge ${c.status === 'harvested' ? 'success' : c.status === 'failed' ? 'danger' : ''}`}>{CROP_STATUS[c.status]}</span></td>
                    <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}><button type="button" className="link" onClick={() => setCostFor(c)} aria-label={`Costs for ${c.crop} in ${c.field_name}`}>Costs</button>{' '}<button type="button" className="link" onClick={() => setEditing(c)} aria-label={`Edit ${c.crop} in ${c.field_name}`}>Edit</button></td>
                  </tr>
                );
              })}</tbody>
            </table>
          </div>
        </>
      )}
      {editing && <CropForm row={editing} onClose={() => setEditing(null)} onSaved={load} />}
      {costFor && <CropCosts cycle={(list || []).find((c) => c.id === costFor.id) || costFor} onClose={() => setCostFor(null)} onChanged={load} />}
    </div>
  );
}

function CropForm({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => Promise<any> }) {
  const fields = ['field_name', 'area', 'area_unit', 'crop', 'variety', 'season', 'planted_on', 'expected_harvest', 'harvested_on', 'yield_qty', 'yield_unit', 'sale_value', 'status', 'notes', 'project_id'];
  const [form, setForm] = useState<Record<string, string>>(Object.fromEntries(fields.map((f) => [f, row[f] == null ? '' : String(row[f])])));
  const [projects, setProjects] = useState<any[]>([]);
  useEffect(() => { rpc<any[]>('projects', 'list_projects').then((d) => setProjects([...(d || [])].sort((a, b) => String(a.name).localeCompare(String(b.name))))).catch(() => undefined); }, []);
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'crop_cycle_save', { p_id: row.id || null, p_data: form });
        toast.success('Crop cycle saved');
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? 'Edit crop cycle' : 'New crop cycle'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Field or plot<input value={form.field_name} onChange={set('field_name')} required maxLength={120} placeholder="North field" /></label>
          <label>Season<input value={form.season} onChange={set('season')} maxLength={60} placeholder="Rabi 2026" /></label>
        </div>
        <div className="form-grid">
          <label>Area<input type="number" min="0" step="any" value={form.area} onChange={set('area')} /></label>
          <label>Unit<select value={form.area_unit} onChange={set('area_unit')}>{['acre', 'hectare', 'kanal', 'feddan', 'm2'].map((u) => <option key={u}>{u}</option>)}</select></label>
        </div>
        <div className="form-grid">
          <label>Crop<input value={form.crop} onChange={set('crop')} required maxLength={120} placeholder="Wheat" /></label>
          <label>Variety<input value={form.variety} onChange={set('variety')} maxLength={120} /></label>
        </div>
        <div className="form-grid">
          <label>Planted on<input type="date" value={form.planted_on} onChange={set('planted_on')} /></label>
          <label>Expected harvest<input type="date" value={form.expected_harvest} onChange={set('expected_harvest')} /></label>
        </div>
        <div className="form-grid">
          <label>Status<select value={form.status} onChange={set('status')}>{Object.entries(CROP_STATUS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Harvested on<input type="date" value={form.harvested_on} onChange={set('harvested_on')} /></label>
        </div>
        <div className="form-grid">
          <label>Yield<input type="number" min="0" step="any" value={form.yield_qty} onChange={set('yield_qty')} /></label>
          <label>Yield unit<select value={form.yield_unit} onChange={set('yield_unit')}>{['kg', 'tonne', 'maund', 'bag', 'crate', 'litre'].map((u) => <option key={u}>{u}</option>)}</select></label>
        </div>
        <div className="form-grid">
          <label>Sold for<input type="number" min="0" step="0.01" value={form.sale_value} onChange={set('sale_value')} /></label>
          <label>Project<select value={form.project_id} onChange={set('project_id')}><option value="">None</option>{projects.map((p) => <option key={p.id} value={p.id}>{p.number} {p.name}</option>)}</select></label>
        </div>
        <label>Notes<textarea rows={2} value={form.notes} onChange={set('notes')} /></label>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Savingâ€¦' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}

function CropCosts({ cycle, onClose, onChanged }: { cycle: any; onClose: () => void; onChanged: () => Promise<any> }) {
  const [form, setForm] = useState({ category: 'seed', amount: '', date: today(), memo: '' });
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const add = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'crop_cost_add', { p_cycle: cycle.id, p_amount: Number(form.amount), p_category: form.category, p_date: form.date, p_memo: form.memo });
        setForm({ ...form, amount: '', memo: '' });
        await onChanged();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  const remove = (cost: any) => run(async () => {
    if (!(await confirmDialog(`Remove the ${cost.category} cost of ${money(cost.amount)}?`))) return;
    try { await rpc('projects', 'crop_cost_remove', { p_cost: cost.id }); await onChanged(); } catch (err: any) { toast.error(err.message); }
  });
  const net = num(cycle.sale_value) - num(cycle.total_cost);
  return (
    <Modal title={`Costs: ${cycle.crop}, ${cycle.field_name}`} onClose={onClose}>
      <div className="stack">
        {cycle.costs.length === 0 ? <p className="muted">No costs yet.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th scope="col">Date</th><th scope="col">What</th><th scope="col">Note</th><th scope="col" className="num">Amount</th><th /></tr></thead>
              <tbody>
                {cycle.costs.map((k: any) => <tr key={k.id}><td>{formatDate(k.cost_date)}</td><td>{k.category}</td><td>{k.memo || ''}</td><td className="num">{money(k.amount)}</td><td className="num"><button className="link" disabled={busy} onClick={() => remove(k)}>Remove</button></td></tr>)}
                <tr><td colSpan={3}><strong>Total</strong></td><td className="num"><strong>{money(cycle.total_cost)}</strong></td><td /></tr>
              </tbody>
            </table>
          </div>
        )}
        {cycle.sale_value != null && <p style={{ margin: 0 }}>Sold for {money(cycle.sale_value)}, so this cycle {net >= 0 ? 'made' : 'lost'} <strong>{money(Math.abs(net))}</strong>.</p>}
        <form className="stack" onSubmit={add}>
          <div className="form-grid">
            <label>What<select value={form.category} onChange={set('category')}>{['seed', 'fertiliser', 'pesticide', 'water', 'labour', 'machinery', 'fuel', 'land rent', 'transport', 'other'].map((c) => <option key={c}>{c}</option>)}</select></label>
            <label>Amount<input type="number" min="0" step="0.01" value={form.amount} onChange={set('amount')} required /></label>
          </div>
          <div className="form-grid">
            <label>Date<input type="date" value={form.date} onChange={set('date')} /></label>
            <label>Note<input value={form.memo} onChange={set('memo')} maxLength={300} /></label>
          </div>
          <div style={{ display: 'flex', justifyContent: 'flex-end' }}><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Adding…' : 'Add cost'}</button></div>
        </form>
      </div>
    </Modal>
  );
}

// ---------- Livestock ----------

const ANIMAL_STATUS: Record<string, string> = { alive: 'On farm', sold: 'Sold', dead: 'Died' };
const EVENT_KIND: Record<string, string> = { birth: 'Birth', health: 'Health check', vaccination: 'Vaccination', treatment: 'Treatment', weight: 'Weight', sale: 'Sold', death: 'Died', note: 'Note' };

function Livestock() {
  const [data, setData] = useState<any>(null);
  const [editing, setEditing] = useState<any>(null);
  const [eventFor, setEventFor] = useState<any>(null);
  const [filter, setFilter] = useState('alive');
  const [search, setSearch] = useState('');
  const [error, setError] = useState('');
  const load = () => rpc('projects', 'livestock_list').then((d: any) => { setData(d); setError(''); }).catch((err) => { setError(err.message); setData({ animals: [], herds: [] }); });
  const all: any[] = data?.animals || [];
  const countOf = (key: string) => (key === 'all' ? all.length : all.filter((a) => a.status === key).length);
  useEffect(() => { load(); }, []);

  const animals: any[] = (data?.animals || []).filter((a: any) => (filter === 'all' || a.status === filter)
    && (!search.trim() || `${a.tag} ${a.name || ''} ${a.herd || ''} ${a.species}`.toLowerCase().includes(search.trim().toLowerCase())));

  return (
    <div className="stack">
      <div style={{ display: 'flex', gap: 8, justifyContent: 'space-between', flexWrap: 'wrap' }}>
        <div className={ps.toolbar} style={{ flex: '1 1 auto' }}>
          <input type="search" placeholder="Tag, name or herd" value={search} onChange={(e) => setSearch(e.target.value)} aria-label="Search animals" />
          <Segmented label="Show animals" size="sm" value={filter} onChange={setFilter}
            options={[{ value: 'alive', label: `On farm ${countOf('alive')}` }, { value: 'sold', label: `Sold ${countOf('sold')}` }, { value: 'dead', label: `Died ${countOf('dead')}` }, { value: 'all', label: `All ${countOf('all')}` }]} />
          {(filter !== 'alive' || search) && <button type="button" className="small ghost always" onClick={() => { setFilter('alive'); setSearch(''); }}>Clear filters</button>}
        </div>
        <button type="button" className="primary" onClick={() => setEditing({ sex: 'female' })}>Add animal</button>
      </div>
      <ErrorNotice message={error} onRetry={load} />
      {data && all.length > 0 && <p className={ps.headline}>{countOf('alive')} animal{countOf('alive') === 1 ? '' : 's'} on the farm in {data.herds.length} herd{data.herds.length === 1 ? '' : 's'}.</p>}
      {data && all.filter((a) => a.status === 'alive' && !a.last_weight).length > 0 && (
        <p className={ps.callout} role="status"><b>{all.filter((a) => a.status === 'alive' && !a.last_weight).length} animals on the farm have no weight recorded.</b> Weigh them so growth and sale value can be tracked.</p>
      )}
      {!data ? <SkeletonTable rows={5} columns={7} /> : data.animals.length === 0 ? (
        error ? null : <div className="card"><EmptyState icon="item" title="No animals yet" line="Add each animal with its ear tag. Births, health events, sales and deaths then build its history."
          action={{ label: 'Add animal', onClick: () => setEditing({ sex: 'female' }) }} /></div>
      ) : animals.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="No animals match" action={{ label: 'Clear filters', onClick: () => { setFilter('all'); setSearch(''); } }} /></div>
      ) : (
        <>
          {data.herds.length > 0 && <div className="stats">{data.herds.map((h: any) => <div className="card" key={h.herd}><span className="muted">{h.herd}</span><strong>{h.alive}</strong></div>)}</div>}
          <div className="card table-wrap">
            <table>
              <thead><tr><th scope="col">Tag</th><th scope="col">Species</th><th scope="col" className={ps.hideSm}>Sex</th><th scope="col" className={ps.hideSm}>Herd</th><th scope="col" className={ps.hideSm}>Born</th><th scope="col" className={ps.hideSm}>Mother</th><th scope="col" className={`num ${ps.hideSm}`}>Last weight</th><th scope="col">Status</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{animals.map((a) => (
                <tr key={a.id}>
                  <td><strong>{a.tag}</strong>{a.name && <span className="muted"> {a.name}</span>}</td>
                  <td>{a.species}{a.breed && <span className="muted"> · {a.breed}</span>}</td>
                  <td className={ps.hideSm}>{a.sex === 'female' ? 'Female' : a.sex === 'male' ? 'Male' : '—'}</td>
                  <td className={ps.hideSm}>{a.herd || '—'}</td>
                  <td className={ps.hideSm}>{a.born_on ? formatDate(a.born_on) : '—'}</td>
                  <td className={ps.hideSm}>{a.mother_tag || '—'}</td>
                  <td className={`num ${ps.hideSm}`}>{a.last_weight ? `${num(a.last_weight)} kg` : '—'}</td>
                  <td><span className={`badge ${a.status === 'alive' ? 'success' : a.status === 'dead' ? 'danger' : ''}`}>{ANIMAL_STATUS[a.status]}</span>{a.status === 'sold' && a.sale_price && <span className="muted"> {money(a.sale_price)}{a.buyer && ` to ${a.buyer}`}</span>}</td>
                  <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}><button type="button" className="link" onClick={() => setEventFor(a)} aria-label={`History of ${a.tag}`}>History</button>{' '}<button type="button" className="link" onClick={() => setEditing(a)} aria-label={`Edit ${a.tag}`}>Edit</button></td>
                </tr>
              ))}</tbody>
            </table>
          </div>
        </>
      )}
      {editing && <AnimalForm row={editing} animals={data?.animals || []} onClose={() => setEditing(null)} onSaved={load} />}
      {eventFor && <AnimalHistory animal={(data?.animals || []).find((a: any) => a.id === eventFor.id) || eventFor} onClose={() => setEventFor(null)} onChanged={load} />}
    </div>
  );
}

function AnimalForm({ row, animals, onClose, onSaved }: { row: any; animals: any[]; onClose: () => void; onSaved: () => Promise<any> }) {
  const fields = ['tag', 'name', 'species', 'breed', 'sex', 'herd', 'born_on', 'mother_id', 'acquired_on', 'notes'];
  const [form, setForm] = useState<Record<string, string>>(Object.fromEntries(fields.map((f) => [f, row[f] == null ? '' : String(row[f])])));
  const [bought, setBought] = useState(Boolean(row.acquired_on));
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const mothers = animals.filter((a) => a.sex === 'female' && a.id !== row.id && (!form.species || a.species.toLowerCase() === form.species.toLowerCase()));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'animal_save', { p_id: row.id || null, p_data: { ...form, acquired_on: bought ? form.acquired_on : '' } });
        toast.success(row.id ? 'Animal saved' : 'Animal added');
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? `Edit ${row.tag}` : 'Add animal'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Ear tag<input value={form.tag} onChange={set('tag')} required maxLength={60} /></label>
          <label>Name<input value={form.name} onChange={set('name')} maxLength={60} /></label>
        </div>
        <div className="form-grid">
          <label>Species<input value={form.species} onChange={set('species')} required maxLength={60} list="species" placeholder="Cattle" /></label>
          <label>Breed<input value={form.breed} onChange={set('breed')} maxLength={60} /></label>
        </div>
        <datalist id="species">{['Cattle', 'Buffalo', 'Goat', 'Sheep', 'Camel', 'Poultry', 'Horse', 'Pig'].map((s) => <option key={s} value={s} />)}</datalist>
        <div className="form-grid">
          <label>Sex<select value={form.sex} onChange={set('sex')}><option value="female">Female</option><option value="male">Male</option><option value="unknown">Not known</option></select></label>
          <label>Herd or pen<input value={form.herd} onChange={set('herd')} maxLength={60} /></label>
        </div>
        <label className="checkbox"><input type="checkbox" checked={bought} onChange={(e) => setBought(e.target.checked)} /> Bought in (not born on this farm)</label>
        <div className="form-grid">
          <label>Born on<input type="date" value={form.born_on} onChange={set('born_on')} /></label>
          {bought
            ? <label>Bought on<input type="date" value={form.acquired_on} onChange={set('acquired_on')} /></label>
            : <label>Mother<select value={form.mother_id} onChange={set('mother_id')}><option value="">Not recorded</option>{mothers.map((m) => <option key={m.id} value={m.id}>{m.tag}{m.name ? ` ${m.name}` : ''}</option>)}</select></label>}
        </div>
        <label>Notes<textarea rows={2} value={form.notes} onChange={set('notes')} /></label>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Savingâ€¦' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}

function AnimalHistory({ animal, onClose, onChanged }: { animal: any; onClose: () => void; onChanged: () => Promise<any> }) {
  const [events, setEvents] = useState<any[] | null>(null);
  const [contacts, setContacts] = useState<any[]>([]);
  const [form, setForm] = useState({ kind: 'health', date: today(), details: '', weight: '', cost: '', buyer: '' });
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const load = () => rpc('projects', 'animal_events_list', { p_animal: animal.id }).then(setEvents).catch(() => setEvents([]));
  useEffect(() => { load(); }, [animal.id]);
  useEffect(() => { if (form.kind === 'sale' && contacts.length === 0) rows('crm', 'contacts', (q) => q.select('id,name').order('name').limit(1000)).then(setContacts).catch(() => undefined); }, [form.kind]);
  const alive = animal.status === 'alive';
  const add = async (e: FormEvent) => {
    e.preventDefault();
    if ((form.kind === 'sale' || form.kind === 'death') && !(await confirmDialog(`Mark ${animal.tag} as ${form.kind === 'sale' ? 'sold' : 'died'}? It leaves the herd count.`))) return;
    run(async () => {
      try {
        await rpc('projects', 'animal_event_add', {
          p_animal: animal.id, p_kind: form.kind, p_date: form.date, p_details: form.details,
          p_weight: form.weight ? Number(form.weight) : null, p_cost: form.cost ? Number(form.cost) : null, p_buyer: form.buyer || null
        });
        toast.success('Saved');
        setForm({ ...form, details: '', weight: '', cost: '' });
        await load();
        await onChanged();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  const kinds = ['health', 'vaccination', 'treatment', 'weight', 'note', ...(alive ? ['sale', 'death'] : [])];
  return (
    <Modal title={`${animal.tag}${animal.name ? ` ${animal.name}` : ''}: history`} onClose={onClose}>
      <div className="stack">
        {!events ? <SkeletonTable rows={3} columns={3} /> : events.length === 0 ? <p className="muted">Nothing recorded yet.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th scope="col">Date</th><th scope="col">What</th><th scope="col">Detail</th><th scope="col" className="num">Cost</th></tr></thead>
              <tbody>{events.map((e) => <tr key={e.id}><td>{formatDate(e.event_date)}</td><td>{EVENT_KIND[e.kind]}</td><td>{[e.details, e.weight && `${num(e.weight)} kg`].filter(Boolean).join(' · ') || '—'}</td><td className="num">{e.cost ? money(e.cost) : ''}</td></tr>)}</tbody>
            </table>
          </div>
        )}
        <form className="stack" onSubmit={add}>
          <div className="form-grid">
            <label>What happened<select value={form.kind} onChange={set('kind')}>{kinds.map((k) => <option key={k} value={k}>{EVENT_KIND[k]}</option>)}</select></label>
            <label>Date<input type="date" value={form.date} onChange={set('date')} required /></label>
          </div>
          <label>{form.kind === 'death' ? 'Cause' : 'Detail'}<input value={form.details} onChange={set('details')} maxLength={500} placeholder={form.kind === 'vaccination' ? 'Vaccine and dose' : ''} /></label>
          <div className="form-grid">
            {form.kind === 'weight' && <label>Weight (kg)<input type="number" min="0" step="0.1" value={form.weight} onChange={set('weight')} required /></label>}
            {form.kind !== 'death' && form.kind !== 'weight' && <label>{form.kind === 'sale' ? 'Sale price' : 'Cost'}<input type="number" min="0" step="0.01" value={form.cost} onChange={set('cost')} /></label>}
            {form.kind === 'sale' && <label>Buyer<select value={form.buyer} onChange={set('buyer')}><option value="">Not recorded</option>{contacts.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>}
          </div>
          <div style={{ display: 'flex', justifyContent: 'flex-end' }}><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Savingâ€¦' : 'Save'}</button></div>
        </form>
        {!alive && <p className="muted" style={{ margin: 0 }}>This animal is marked {ANIMAL_STATUS[animal.status].toLowerCase()}{animal.status === 'dead' && animal.died_on ? ` on ${formatDate(animal.died_on)}` : animal.sold_on ? ` on ${formatDate(animal.sold_on)}` : ''}.</p>}
      </div>
    </Modal>
  );
}
