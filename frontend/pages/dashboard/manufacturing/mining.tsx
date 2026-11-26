import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ManufacturingNav from '@/components/ManufacturingNav';
import { Attention, OverviewState } from '@/components/MfgKit';
import Stat from '@/components/ui/Stat';
import { SkeletonStats } from '@/components/Skeleton';
import ms from '@/styles/manufacturing.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import { CsvImport, date, Figures, FormButton, opts, pct, qty, Table, Tabs, useAct, useOverview } from '@/components/ResKit';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import WeighbridgeSerial from '@/components/WeighbridgeSerial';

// Mining and quarrying: grade control and mine-to-mill reconciliation, the explosives magazine register,
// the mine plan against actual, and weighbridge tickets. Reserves, royalty and HSE returns are on Reserves and returns.
export default function Mining() {
  return <AppShell><MiningApp /></AppShell>;
}

type Tab = 'grade' | 'explosives' | 'plan' | 'weighbridge';
const TABS: [Tab, string][] = [['grade', 'Grade control'], ['explosives', 'Explosives register'], ['plan', 'Mine plan'], ['weighbridge', 'Weighbridge']];
const DEST: Record<string, string> = { mill: 'Mill / plant', stockpile: 'Stockpile', waste: 'Waste dump' };
const MOVE_KINDS: [string, string][] = [['received', 'Received from supplier'], ['issued', 'Issued to a blast'], ['returned', 'Returned unused'], ['destroyed', 'Destroyed'], ['adjusted', 'Stock count adjustment']];

function MiningApp() {
  const router = useRouter();
  const [tab, setTab] = useState<Tab>('grade');
  const { data, error, reload } = useOverview('mfg', 'mn_overview');
  useEffect(() => { const q = router.query.tab; if (typeof q === 'string' && TABS.some(([k]) => k === q)) setTab(q as Tab); }, [router.query.tab]);
  const d = data || {};
  return (
    <div className={`stack ${ms.page}`}>
      <ManufacturingNav />
      <div className="page-head"><div>
        <h1>Mine operations</h1>
        <p className="muted">Where every load went and at what grade, what the mill got, explosives in and out, the plan against actual, and weighbridge tickets.</p>
      </div></div>
      {error ? <ErrorNotice title="Could not load this page" message={error} onRetry={reload} /> : <OverviewState data={data} reload={reload} />}
      {error ? null : !data ? <SkeletonStats count={3} /> : Object.keys(d).length > 0 && (() => {
        const negative = (d.magazines || []).flatMap((m: any) => (m.stock || []).filter((s: any) => Number(s.balance) < 0).map((s: any) => ({ ...s, magazine: m.name, id: `${m.id}-${s.product}` })));
        const mining = (d.blocks || []).filter((b: any) => b.status === 'mining');
        return (
          <>
            <div className={ms.tiles}>
              <Stat label="Blocks being mined" value={mining.length} note={`${(d.blocks || []).length} blocks in the model`} />
              <Stat label="Explosives magazines" value={(d.magazines || []).length} tone={negative.length ? 'bad' : undefined}
                note={negative.length ? `${negative.length} stock ${negative.length === 1 ? 'line is' : 'lines are'} below zero` : 'Every balance adds up'} />
              <Stat label="Weighbridge tickets" value={(d.tickets || []).length} note="Recorded loads" />
            </div>
            <Attention tone="danger" items={negative.map((s: any) => ({
              key: s.id, tag: 'Register does not add up', text: <>{s.magazine}: {s.product} shows {qty(s.balance)} {s.unit}. Count it and record an adjustment.</>, onClick: () => setTab('explosives'), action: 'Open register'
            }))} />
          </>
        );
      })()}
      {!error && <>
      <Tabs panelId="mining-panel" tabs={TABS} tab={tab} setTab={setTab} label="Mine operations" />
      <div role="tabpanel" id="mining-panel" aria-labelledby={`mining-panel-tab-${tab}`}>
        {tab === 'grade' && <Grade d={d} reload={reload} />}
        {tab === 'explosives' && <Explosives d={d} reload={reload} />}
        {tab === 'plan' && <Plan d={d} reload={reload} />}
        {tab === 'weighbridge' && <Weighbridge d={d} reload={reload} />}
      </div>
      </>}
    </div>
  );
}

type P = { d: any; reload: () => Promise<any> };
const mines = (d: any) => (d.sites || []).filter((s: any) => ['mine', 'quarry', 'other'].includes(s.kind));

function Grade({ d, reload }: P) {
  const { busy, act } = useAct(reload);
  const [site, setSite] = useState('');
  const [range, setRange] = useState({ from: today().slice(0, 8) + '01', to: today() });
  const [rec, setRec] = useState<any>(null);
  const blockFields = [{ key: 'site_id', label: 'Pit or quarry', type: 'select', options: opts(mines(d)), required: true }, { key: 'name', label: 'Block', required: true },
    { key: 'kind', label: 'Type', type: 'select', options: [['ore', 'Ore'], ['waste', 'Waste']], required: true }, { key: 'bench', label: 'Bench' },
    { key: 'model_tonnes', label: 'Tonnes in the model', type: 'number' }, { key: 'model_grade', label: 'Grade in the model', type: 'number' },
    { key: 'status', label: 'Status', type: 'select', options: [['planned', 'Planned'], ['mining', 'Being mined'], ['mined', 'Finished']], required: true }] as any;
  return (
    <div className="stack">
      <Table search="Search blocks" title="Grade-control blocks" rows={d.blocks} empty="Add the blocks you will mine with their model tonnes and grade."
        actions={<>
          <FormButton label="Add stockpile" fields={[{ key: 'site', label: 'Pit or quarry', type: 'select', options: opts(mines(d)), required: true }, { key: 'name', label: 'Stockpile', required: true }] as any}
            onSubmit={(f) => act(() => rpc('mfg', 'mn_stockpile_save', { p_site: f.site, p_name: f.name }), 'Saved')} />
          <FormButton label="Grade unit" fields={[{ key: 'site', label: 'Pit or quarry', type: 'select', options: opts(mines(d)), required: true }, { key: 'unit', label: 'Grade unit, for example g/t or %', required: true }] as any}
            onSubmit={(f) => act(() => rpc('mfg', 'mn_site_grade_unit', { p_site: f.site, p_unit: f.unit }), 'Saved')} />
          <FormButton primary label="Add block" fields={blockFields} initial={{ kind: 'ore', status: 'planned' }} onSubmit={(f) => act(() => rpc('mfg', 'mn_block_save', { p_data: f }), 'Saved')} />
        </>}
        cols={[['Block', (b) => <><strong>{b.name}</strong>{b.bench && <span className="muted"> · {b.bench}</span>}<div className="muted">{b.site}</div></>], ['Type', (b) => b.kind, undefined, true],
          ['Model', (b) => `${qty(b.model_tonnes)} t at ${qty(b.model_grade, 4)}`, 'right', true], ['Hauled', (b) => `${qty(b.hauled)} t`, 'right'], ['Status', (b) => b.status],
          ['', (b) => <FormButton small label="Edit" fields={blockFields} initial={b} onSubmit={(f) => act(() => rpc('mfg', 'mn_block_save', { p_id: b.id, p_data: f }), 'Saved')} />, 'right']]} />
      <Table title="Stockpiles" rows={d.stockpiles} empty="No stockpiles." cols={[['Stockpile', (p) => p.name], ['Site', (p) => p.site, undefined, true], ['Tonnes', (p) => qty(p.tonnes), 'right'], ['Grade', (p) => qty(p.grade, 4), 'right']]} />
      <Table search="Search loads" title="Loads hauled" rows={d.hauls} empty="No loads logged."
        actions={<>
          <FormButton primary label="Log loads" fields={[
            { key: 'haul_date', label: 'Date', type: 'date', required: true }, { key: 'block_id', label: 'From block', type: 'select', options: opts(d.blocks) },
            { key: 'from_stockpile_id', label: 'Or from stockpile', type: 'select', options: opts(d.stockpiles) },
            { key: 'destination', label: 'Went to', type: 'select', options: Object.entries(DEST), required: true }, { key: 'to_stockpile_id', label: 'Which stockpile', type: 'select', options: opts(d.stockpiles) },
            { key: 'loads', label: 'Truck loads', type: 'number' }, { key: 'tonnes', label: 'Tonnes', type: 'number', required: true },
            { key: 'grade', label: 'Grade-control grade (empty to use the block or stockpile grade)', type: 'number' }, { key: 'shift', label: 'Shift' }] as any}
            initial={{ haul_date: today(), destination: 'mill' }} onSubmit={(f) => act(() => rpc('mfg', 'mn_haul_log', { p_data: f }), 'Logged')} />
          <FormButton label="Log mill feed" fields={[{ key: 'site_id', label: 'Pit or quarry', type: 'select', options: opts(mines(d)), required: true }, { key: 'mill_date', label: 'Date', type: 'date', required: true },
            { key: 'tonnes', label: 'Tonnes milled', type: 'number', required: true }, { key: 'head_grade', label: 'Head grade (assayed)', type: 'number', required: true },
            { key: 'recovery_pct', label: 'Recovery (%)', type: 'number', required: true }, { key: 'metal_recovered', label: 'Metal recovered (empty to work it out)', type: 'number' }] as any}
            initial={{ mill_date: today() }} onSubmit={(f) => act(() => rpc('mfg', 'mn_mill_log', { p_data: f }), 'Saved')} />
        </>}
        cols={[['Date', (h) => date(h.haul_date)], ['From', (h) => h.block || h.from_pile], ['To', (h) => h.destination === 'stockpile' ? h.to_pile : DEST[h.destination], undefined, true],
          ['Tonnes', (h) => qty(h.tonnes), 'right'], ['Grade', (h) => qty(h.grade, 4), 'right', true],
          ['', (h) => <button className="link" disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'mn_haul_remove', { p_id: h.id }), 'Removed', 'Remove this load?')}>Remove</button>, 'right']]} />
      <div className="card stack">
        <h3 style={{ margin: 0 }}>Reconciliation</h3>
        <p className="muted">Compares the model with grade control on finished ore blocks (F1), and what was sent to the mill with what the mill measured (F2). A factor of 1 means they agree.</p>
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
          <label>Pit or quarry<select value={site} onChange={(e) => setSite(e.target.value)}><option value="">Choose</option>{mines(d).map((s: any) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
          <label>From<input type="date" value={range.from} onChange={(e) => setRange({ ...range, from: e.target.value })} /></label>
          <label>To<input type="date" value={range.to} onChange={(e) => setRange({ ...range, to: e.target.value })} /></label>
          <button type="button" disabled={!site || busy} aria-busy={busy || undefined} onClick={() => act(async () => setRec(await rpc('mfg', 'mn_reconcile', { p_site: site, p_from: range.from, p_to: range.to })))}>Reconcile</button>
        </div>
        {rec && <Figures data={rec} name="reconciliation" />}
      </div>
    </div>
  );
}

function Explosives({ d, reload }: P) {
  const { busy, act } = useAct(reload);
  const [register, setRegister] = useState<any>(null);
  const moveFields = [{ key: 'magazine_id', label: 'Magazine', type: 'select', options: opts(d.magazines), required: true }, { key: 'moved_on', label: 'Date', type: 'date', required: true },
    { key: 'kind', label: 'What happened', type: 'select', options: MOVE_KINDS, required: true }, { key: 'product', label: 'Product, for example ANFO, emulsion, detonators', required: true },
    { key: 'unit', label: 'Counted in', type: 'select', options: [['kg', 'kg'], ['each', 'each'], ['m', 'metres']], required: true },
    { key: 'quantity', label: 'Quantity (negative only for a count adjustment down)', type: 'number', required: true },
    { key: 'blast_id', label: 'Blast (for issues and returns)', type: 'select', options: (d.blasts || []).map((b: any) => [b.id, `${date(b.blasted_on)} ${b.location}`]) },
    { key: 'person', label: 'Handled by', required: true }, { key: 'reference', label: 'Delivery note or permit number' }] as any;
  return (
    <div className="stack">
      <Table title="Magazines and stock" rows={d.magazines} empty="Add your licensed magazines."
        actions={<FormButton primary label="Add magazine" fields={[{ key: 'name', label: 'Magazine', required: true }, { key: 'site_id', label: 'Site', type: 'select', options: opts(d.sites) },
          { key: 'licence_no', label: 'Licence number' }, { key: 'licence_expires', label: 'Licence expires', type: 'date' }, { key: 'capacity_kg', label: 'Licensed capacity (kg)', type: 'number' }] as any}
          onSubmit={(f) => act(() => rpc('mfg', 'mn_magazine_save', { p_data: f }), 'Saved')} />}
        cols={[['Magazine', (m) => <><strong>{m.name}</strong><div className="muted">{m.licence_no || 'No licence number'}{m.licence_expires ? ` · expires ${date(m.licence_expires)}` : ''}</div></>],
          ['Capacity', (m) => m.capacity_kg ? `${qty(m.capacity_kg)} kg` : '—', 'right', true],
          ['In stock', (m) => (m.stock || []).filter((s: any) => Number(s.balance) !== 0).map((s: any) => <div key={s.product}>{s.product}: {qty(s.balance)} {s.unit}</div>)],
          ['', (m) => <button className="link" disabled={busy} aria-busy={busy || undefined} onClick={() => act(async () => setRegister({ name: m.name, rows: await rpc('mfg', 'mn_explosive_register', { p_magazine: m.id, p_from: null, p_to: null }) }))}>Register</button>, 'right']]} />
      <Table search="Search blasts" title="Blasts" rows={d.blasts} empty="No blasts recorded."
        actions={<>
          <FormButton label="Record blast" fields={[{ key: 'site_id', label: 'Site', type: 'select', options: opts(mines(d)), required: true }, { key: 'blasted_on', label: 'Date', type: 'date', required: true },
            { key: 'location', label: 'Bench or location', required: true }, { key: 'shotfirer', label: 'Shotfirer', required: true }, { key: 'holes', label: 'Holes', type: 'number' },
            { key: 'tonnes_broken', label: 'Tonnes broken', type: 'number' }, { key: 'misfires', label: 'Misfires', type: 'number' }, { key: 'notes', label: 'Notes', type: 'textarea' }] as any}
            initial={{ blasted_on: today() }} onSubmit={(f) => act(() => rpc('mfg', 'mn_blast_save', { p_data: f }), 'Saved')} />
          <FormButton primary label="Record movement" fields={moveFields} initial={{ moved_on: today(), kind: 'received', unit: 'kg' }}
            onSubmit={(f) => act(() => rpc('mfg', 'mn_explosive_move', { p_data: f }), (r) => `Saved. Balance now ${qty(r.balance)}`)} />
        </>}
        cols={[['Date', (b) => date(b.blasted_on), undefined, true], ['Where', (b) => `${b.site} · ${b.location}`], ['Shotfirer', (b) => b.shotfirer, undefined, true], ['Holes', (b) => qty(b.holes), 'right', true],
          ['Explosive used (kg)', (b) => qty(b.explosive_kg), 'right'], ['Tonnes broken', (b) => qty(b.tonnes_broken), 'right', true], ['Powder factor (kg/t)', (b) => qty(b.powder_factor, 4), 'right', true],
          ['Misfires', (b) => b.misfires ? <span className="badge">{b.misfires}</span> : 0, 'right']]} />
      {register && <div className="card stack"><h3 style={{ margin: 0 }}>Register: {register.name}</h3><Figures data={{ movements: register.rows }} name={`register-${register.name}`} /></div>}
    </div>
  );
}

function Plan({ d, reload }: P) {
  const { busy, act } = useAct(reload);
  const [site, setSite] = useState('');
  const [range, setRange] = useState({ from: `${today().slice(0, 4)}-01-01`, to: today() });
  const [rows, setRows] = useState<any>(null);
  return (
    <div className="stack">
      <Table search="Search plan" title="Monthly plan" rows={d.plan} empty="Add the planned ore, waste, grade and mill feed for each month."
        actions={<FormButton primary label="Plan a month" fields={[{ key: 'site_id', label: 'Pit or quarry', type: 'select', options: opts(mines(d)), required: true },
          { key: 'month', label: 'Month (any day in it)', type: 'date', required: true }, { key: 'ore_tonnes', label: 'Ore tonnes', type: 'number' }, { key: 'waste_tonnes', label: 'Waste tonnes', type: 'number' },
          { key: 'grade', label: 'Ore grade', type: 'number' }, { key: 'mill_tonnes', label: 'Mill feed tonnes', type: 'number' }] as any}
          onSubmit={(f) => act(() => rpc('mfg', 'mn_plan_save', { p_data: f }), 'Saved')} />}
        cols={[['Month', (p) => String(p.month).slice(0, 7)], ['Site', (p) => p.site], ['Ore', (p) => qty(p.ore_tonnes), 'right'], ['Waste', (p) => qty(p.waste_tonnes), 'right', true],
          ['Strip ratio', (p) => qty(Number(p.waste_tonnes) / (Number(p.ore_tonnes) || 1), 2), 'right', true], ['Grade', (p) => qty(p.grade, 4), 'right', true], ['Mill feed', (p) => qty(p.mill_tonnes), 'right', true]]} />
      <div className="card stack">
        <h3 style={{ margin: 0 }}>Plan against actual</h3>
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
          <label>Pit or quarry<select value={site} onChange={(e) => setSite(e.target.value)}><option value="">Choose</option>{mines(d).map((s: any) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
          <label>From<input type="date" value={range.from} onChange={(e) => setRange({ ...range, from: e.target.value })} /></label>
          <label>To<input type="date" value={range.to} onChange={(e) => setRange({ ...range, to: e.target.value })} /></label>
          <button type="button" disabled={!site || busy} aria-busy={busy || undefined} onClick={() => act(async () => setRows(await rpc('mfg', 'mn_plan_vs_actual', { p_site: site, p_from: range.from, p_to: range.to })))}>Compare</button>
        </div>
        {rows && <Table rows={rows} cols={[['Month', (r) => String(r.month).slice(0, 7)], ['Ore plan', (r) => qty(r.plan_ore), 'right', true], ['Ore actual', (r) => qty(r.actual_ore), 'right'],
          ['% of plan', (r) => pct(r.ore_pct_of_plan), 'right'], ['Grade plan', (r) => qty(r.plan_grade, 4), 'right', true], ['Grade actual', (r) => qty(r.actual_grade, 4), 'right', true],
          ['Strip plan', (r) => qty(r.plan_strip, 2), 'right', true], ['Strip actual', (r) => qty(r.actual_strip, 2), 'right', true], ['Mill plan', (r) => qty(r.plan_mill), 'right', true], ['Mill actual', (r) => qty(r.actual_mill), 'right', true]]} />}
      </div>
      <p className="muted">Reserves and how many years they last are on the Reserves and returns page.</p>
    </div>
  );
}

function Weighbridge({ d, reload }: P) {
  const { busy, act } = useAct(reload);
  const [post, setPost] = useState({ site: '', from: today().slice(0, 8) + '01', to: today() });
  return (
    <div className="stack">
      <WeighbridgeSerial sites={d.sites || []} customers={d.customers || []} onSaved={reload} />
      <div className="card stack">
        <h3 style={{ margin: 0 }}>Bring in tickets</h3>
        <p className="muted">Export the day's tickets from the weighbridge software as CSV. Tickets already loaded are skipped.</p>
        <CsvImport label="Choose CSV file" columns="site, ticket_no, weighed_at, direction (out/in), vehicle, product, customer, gross_kg, tare_kg"
          onRows={async (rows) => { const r = await rpc('mfg', 'mn_weigh_import', { p_rows: rows }); await reload(); return r; }} />
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          <FormButton label="Type in a ticket" fields={[{ key: 'site_id', label: 'Site', type: 'select', options: opts(d.sites), required: true }, { key: 'ticket_no', label: 'Ticket number', required: true },
            { key: 'weighed_at', label: 'Weighed at', type: 'datetime-local' }, { key: 'direction', label: 'Direction', type: 'select', options: [['out', 'Going out (sold or dispatched)'], ['in', 'Coming in']], required: true },
            { key: 'vehicle', label: 'Vehicle' }, { key: 'product', label: 'Product' }, { key: 'customer_id', label: 'Customer', type: 'select', options: opts(d.customers) },
            { key: 'gross_kg', label: 'Gross (kg)', type: 'number', required: true }, { key: 'tare_kg', label: 'Tare (kg)', type: 'number' }] as any}
            initial={{ direction: 'out' }} onSubmit={(f) => act(() => rpc('mfg', 'mn_weigh_save', { p_data: f }), 'Saved')} />
          <FormButton label="Connect a weighbridge device" fields={[{ key: 'site', label: 'Site', type: 'select', options: opts(d.sites), required: true },
            { key: 'device', label: 'Device (add it under Connected devices to get its key)', type: 'select', options: opts(d.devices) }, { key: 'metric', label: 'Metric with the net weight in kg' }] as any}
            initial={{ metric: 'net_kg' }} onSubmit={(f) => act(() => rpc('mfg', 'mn_weigh_device', { p_site: f.site, p_device: f.device || null, p_metric: f.metric }), 'Saved')} />
          {(d.sites || []).filter((s: any) => s.wb_device_id).map((s: any) => (
            <button key={s.id} disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'mn_weigh_pull', { p_site: s.id }), (r) => `${r.added} new tickets from ${s.name}`)}>Fetch from {s.name}</button>))}
        </div>
      </div>
      <div className="card" style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
        <label>Site<select value={post.site} onChange={(e) => setPost({ ...post, site: e.target.value })}><option value="">Choose</option>{(d.sites || []).map((s: any) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
        <label>From<input type="date" value={post.from} onChange={(e) => setPost({ ...post, from: e.target.value })} /></label>
        <label>To<input type="date" value={post.to} onChange={(e) => setPost({ ...post, to: e.target.value })} /></label>
        <button className="primary" disabled={!post.site || busy} onClick={() => act(() => rpc('mfg', 'mn_weigh_post', { p_site: post.site, p_from: post.from, p_to: post.to }), (r) => `${qty(r.tonnes)} t added to production over ${r.days} days`)}>Add outbound tickets to production</button>
      </div>
      <Table search="Search tickets" title="Tickets" rows={d.tickets} empty="No tickets yet."
        cols={[['Ticket', (t) => t.ticket_no], ['Weighed', (t) => String(t.weighed_at).replace('T', ' ').slice(0, 16), undefined, true], ['Site', (t) => t.site, undefined, true], ['Direction', (t) => t.direction],
          ['Vehicle', (t) => t.vehicle || '—', undefined, true], ['Customer', (t) => t.customer || '—', undefined, true], ['Net (t)', (t) => qty(Number(t.net_kg) / 1000), 'right'], ['From', (t) => t.source, undefined, true],
          ['', (t) => t.production_id ? <span className="badge">In production</span> : <button className="link" disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'mn_weigh_remove', { p_id: t.id }), 'Removed', 'Remove this ticket?')}>Remove</button>, 'right']]} />
      <p className="muted">Three ways in: connect the indicator to this computer with its cable (above), have a networked indicator or the weighbridge software post weights to a connected device (the on-site connector in Energy → Import also reads Modbus TCP indicators), or upload a CSV.</p>
    </div>
  );
}
