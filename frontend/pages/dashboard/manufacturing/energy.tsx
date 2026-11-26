import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ManufacturingNav from '@/components/ManufacturingNav';
import { Attention, OverviewState } from '@/components/MfgKit';
import Stat from '@/components/ui/Stat';
import { SkeletonStats } from '@/components/Skeleton';
import ms from '@/styles/manufacturing.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import { cash, CsvImport, date, FormButton, opts, pct, qty, Table, Tabs, useAct, useOverview } from '@/components/ResKit';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import OnSiteConnector from '@/components/OnSiteConnector';

// Power and renewable energy: time-of-use and stepped tariffs, meter data import, power purchase agreements
// (capacity payments and indexation), curtailment and availability claims, and renewable certificates / carbon credits.
export default function Energy() {
  return <AppShell><EnergyApp /></AppShell>;
}

type Tab = 'tariffs' | 'import' | 'agreements' | 'outages' | 'certificates';
const TABS: [Tab, string][] = [['tariffs', 'Tariffs and billing'], ['import', 'Meter data import'], ['agreements', 'Agreements (PPAs)'], ['outages', 'Curtailment and claims'], ['certificates', 'Certificates and carbon']];
const MODES: [string, string][] = [['flat', 'One price'], ['tou', 'Time of use (by hour)'], ['tiered', 'Stepped (by volume)']];
const CAUSES: Record<string, string> = { curtailment: 'Grid told us to cut output', grid_outage: 'Grid was down', forced: 'Our breakdown', planned: 'Our planned maintenance' };
const CERT_KINDS: [string, string][] = [['REC', 'REC'], ['I-REC', 'I-REC'], ['GO', 'Guarantee of Origin'], ['REGO', 'REGO'], ['carbon_credit', 'Carbon credit (tCO2e)'], ['other', 'Other']];

function EnergyApp() {
  const router = useRouter();
  const [tab, setTab] = useState<Tab>('tariffs');
  const { data, error, reload } = useOverview('mfg', 'en_overview');
  useEffect(() => { const q = router.query.tab; if (typeof q === 'string' && TABS.some(([k]) => k === q)) setTab(q as Tab); }, [router.query.tab]);
  const d = data || {};
  return (
    <div className={`stack ${ms.page}`}>
      <ManufacturingNav />
      <div className="page-head"><div>
        <h1>Energy sales</h1>
        <p className="muted">Price power by time of day or volume, bring in meter data, bill capacity and indexed prices, claim for curtailment, and track certificates.</p>
      </div></div>
      {error ? <ErrorNotice title="Could not load this page" message={error} onRetry={reload} /> : <OverviewState data={data} reload={reload} />}
      {error ? null : !data ? <SkeletonStats count={3} /> : Object.keys(d).length > 0 && (() => {
        const unbilledMeters = (d.meters || []).filter((m: any) => Number(m.unbilled_quantity) > 0);
        const openClaims = (d.claims || []).filter((c: any) => c.status !== 'invoiced' && c.status !== 'cancelled');
        const unclaimed = (d.outages || []).filter((o: any) => !o.claim_id && (o.cause === 'curtailment' || o.cause === 'grid_outage'));
        const missingIndex = (d.ppas || []).filter((p: any) => p.index_method === 'index' && p.factor_today === null);
        const held = (d.certificates || []).filter((c: any) => c.status === 'held');
        return (
          <>
            <div className={ms.tiles}>
              <Stat label="Meters with unbilled usage" value={unbilledMeters.length} tone={unbilledMeters.length ? 'warn' : undefined}
                note={unbilledMeters.length ? 'Bill these buyers under Tariffs and billing' : 'Everything metered has been billed'} />
              <Stat label="Claims not yet invoiced" value={cash(openClaims.reduce((sum: number, c: any) => sum + Number(c.amount || 0), 0))}
                note={`${openClaims.length} ${openClaims.length === 1 ? 'claim' : 'claims'}`} tone={openClaims.length ? 'warn' : undefined} />
              <Stat label="Certificates held" value={held.length} note="Ready to sell or retire" />
            </div>
            <Attention items={[
              ...missingIndex.map((p: any) => ({ key: `i-${p.id}`, tag: 'Index value missing', text: <>{p.name} cannot be priced until this month’s {p.index_name || 'index'} value is added</>, onClick: () => setTab('agreements'), action: 'Add index value' })),
              ...openClaims.map((c: any) => ({ key: `c-${c.id}`, tag: 'Claim to invoice', text: <>{c.ppa} · {cash(c.amount)}</>, onClick: () => setTab('outages'), action: 'Invoice claim' })),
              ...(unclaimed.length ? [{ key: 'unclaimed', tag: 'Not yet claimed', text: <>{unclaimed.length} grid {unclaimed.length === 1 ? 'event' : 'events'} logged but not claimed</>, onClick: () => setTab('outages'), action: 'Make a claim' }] : [])
            ]} />
          </>
        );
      })()}
      {!error && <>
      <Tabs panelId="energy-panel" tabs={TABS} tab={tab} setTab={setTab} label="Energy sales" />
      <div role="tabpanel" id="energy-panel" aria-labelledby={`energy-panel-tab-${tab}`}>
        {tab === 'tariffs' && <Tariffs d={d} reload={reload} />}
        {tab === 'import' && <Import d={d} reload={reload} />}
        {tab === 'agreements' && <Agreements d={d} reload={reload} />}
        {tab === 'outages' && <Outages d={d} reload={reload} />}
        {tab === 'certificates' && <Certificates d={d} reload={reload} />}
      </div>
      </>}
    </div>
  );
}

type P = { d: any; reload: () => Promise<any> };

function Tariffs({ d, reload }: P) {
  const { busy, act } = useAct(reload);
  const [preview, setPreview] = useState<any>(null);
  const [buyer, setBuyer] = useState('');
  const buyers = Array.from(new Map((d.meters || []).map((m: any) => [m.customer_id, m.customer])).entries());
  return (
    <div className="stack">
      <p className="muted">Meters are added under Sites and production, Meters and billing. Here you choose how each one is priced.</p>
      <Table search="Search meters" title="Meters and how they are priced" rows={d.meters} empty="No meters yet. Add one under Sites and production, Meters and billing."
        cols={[
          ['Meter', (m) => <strong>{m.name}</strong>], ['Buyer', (m) => m.customer, undefined, true],
          ['Pricing', (m) => MODES.find(([k]) => k === m.tariff_mode)?.[1], undefined, true],
          ['Bands or steps', (m) => m.tariff_mode === 'flat' ? `${qty(m.tariff, 6)} per ${m.unit}` : (m.bands || []).map((b: any) => (
            <div key={b.id}>{b.name}: {m.tariff_mode === 'tou' ? `${b.start_hour}:00–${b.end_hour}:00 ${b.days === 'all' ? '' : b.days}` : `${qty(b.from_qty)} to ${b.to_qty === null ? 'and up' : qty(b.to_qty)}`} at {qty(b.rate, 6)}
              {' '}<button type="button" className="link" disabled={busy} aria-busy={busy || undefined} aria-label={`Remove ${b.name}`} onClick={() => act(() => rpc('mfg', 'en_band_remove', { p_id: b.id }), 'Removed', `Remove the ${b.name} band from ${m.name}?`)}>Remove</button></div>)), undefined, true],
          ['Unbilled', (m) => `${qty(m.unbilled_quantity)} ${m.unit}`, 'right'],
          ['', (m) => <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
            <FormButton small label="Pricing" title={`How ${m.name} is priced`} initial={{ tariff_mode: m.tariff_mode, ppa_id: m.ppa_id || '' }}
              fields={[{ key: 'tariff_mode', label: 'Pricing', type: 'select', options: MODES, required: true },
                { key: 'ppa_id', label: 'Agreement whose indexation applies (optional)', type: 'select', options: opts((d.ppas || []).filter((p: any) => p.customer_id === m.customer_id)) }]}
              onSubmit={(f) => act(() => rpc('mfg', 'en_meter_setup', { p_meter: m.id, p_data: { ...f, iot_device_id: m.iot_device_id, iot_metric: m.iot_metric, iot_kind: m.iot_kind } }), 'Saved')} />
            {m.tariff_mode !== 'flat' && <FormButton small label={m.tariff_mode === 'tou' ? 'Add time band' : 'Add price step'}
              fields={m.tariff_mode === 'tou'
                ? [{ key: 'name', label: 'Name, for example Peak', required: true }, { key: 'days', label: 'Days', type: 'select', options: [['all', 'Every day'], ['weekday', 'Monday to Friday'], ['weekend', 'Saturday and Sunday']], required: true },
                   { key: 'start_hour', label: 'From hour (0 to 23)', type: 'number', required: true }, { key: 'end_hour', label: 'Until hour (1 to 24)', type: 'number', required: true },
                   { key: 'rate', label: `Price per ${m.unit}`, type: 'number', required: true }]
                : [{ key: 'name', label: 'Name, for example First 10,000', required: true }, { key: 'from_qty', label: `From (${m.unit})`, type: 'number', required: true },
                   { key: 'to_qty', label: `Up to (${m.unit}), empty for the top step`, type: 'number' }, { key: 'rate', label: `Price per ${m.unit}`, type: 'number', required: true }]}
              onSubmit={(f) => act(() => rpc('mfg', 'en_band_save', { p_meter: m.id, p_data: f }), 'Saved')} />}
          </div>, 'right'],
        ]} />
      <div className="card stack">
        <h3 style={{ margin: 0 }}>Bill a buyer</h3>
        <p className="muted">One invoice for all unbilled usage on the buyer's meters, priced by each meter's bands or steps, with agreement indexation applied.</p>
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
          <label>Buyer<select value={buyer} onChange={(e) => { setBuyer(e.target.value); setPreview(null); }}><option value="">Choose</option>{buyers.map(([id, name]: any) => <option key={id} value={id}>{name}</option>)}</select></label>
          <button type="button" disabled={!buyer || busy} onClick={() => act(async () => setPreview(await rpc('mfg', 'en_bill_preview', { p_customer: buyer })))}>Preview</button>
          <button type="button" className="primary" disabled={!buyer || busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'en_invoice', { p_customer: buyer, p_due_days: 15 }), 'Invoice sent', 'Send the invoice for all unbilled usage?').then(() => setPreview(null))}>Send invoice</button>
        </div>
        {preview && <Table rows={preview.lines} empty="No unbilled usage." cols={[['Line', (l) => l.description], ['Quantity', (l) => qty(l.quantity), 'right', true], ['Price', (l) => qty(l.unit_price, 6), 'right', true], ['Amount', (l) => cash(num2(l.quantity) * num2(l.unit_price)), 'right']]}>
          <p><strong>Total {cash(preview.total)}</strong></p></Table>}
      </div>
    </div>
  );
}
const num2 = (v: any) => Number(v || 0);

function Import({ d, reload }: P) {
  const { busy, act } = useAct(reload);
  return (
    <div className="stack">
      <div className="card stack">
        <h3 style={{ margin: 0 }}>Upload meter data</h3>
        <p className="muted">Export a CSV from your AMR, SCADA or data logger. Use one of two layouts: usage per period (meter, at, quantity) or register readings (meter, date, reading). Rows already loaded are skipped.</p>
        <CsvImport label="Choose CSV file" columns="meter, at, quantity  —  or  —  meter, date, reading"
          onRows={async (rows) => { const r = await rpc('mfg', 'en_import', { p_rows: rows }); await reload(); return r; }} />
      </div>
      <Table search="Search meters" title="Live feed from a connected device" rows={d.meters}
        empty="No meters yet."
        cols={[
          ['Meter', (m) => m.name],
          ['Device', (m) => (d.devices || []).find((x: any) => x.id === m.iot_device_id)?.name || '—', undefined, true],
          ['Sends', (m) => m.iot_kind === 'interval' ? `Usage per period (${m.iot_metric})` : m.iot_kind === 'register' ? `Register reading (${m.iot_metric})` : '—', undefined, true],
          ['Latest period loaded', (m) => m.last_interval ? String(m.last_interval).replace('T', ' ').slice(0, 16) : '—'],
          ['', (m) => <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
            <FormButton small label="Connect" title={`Connect ${m.name} to a device`} initial={{ iot_device_id: m.iot_device_id || '', iot_metric: m.iot_metric || 'energy', iot_kind: m.iot_kind || 'interval' }}
              fields={[{ key: 'iot_device_id', label: 'Device (add it under Connected devices to get its key)', type: 'select', options: opts(d.devices) },
                { key: 'iot_metric', label: 'Metric name the system sends' }, { key: 'iot_kind', label: 'What the number is', type: 'select', options: [['interval', 'Usage in the period'], ['register', 'The meter register']], required: true }]}
              onSubmit={(f) => act(() => rpc('mfg', 'en_meter_setup', { p_meter: m.id, p_data: { ...f, tariff_mode: m.tariff_mode, ppa_id: m.ppa_id } }), 'Saved')} />
            {m.iot_device_id && <button className="link" disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'en_device_pull', { p_meter: m.id }), (r) => `${r.added} new readings`)}>Fetch now</button>}
          </div>, 'right'],
        ]} />
      <OnSiteConnector meters={d.meters || []} devices={d.devices || []} />
      <p className="muted">Other ways in: an AMR head-end or SCADA historian can post readings itself to the device’s web address with its key, or export a CSV and upload it above.</p>
    </div>
  );
}

function Agreements({ d, reload }: P) {
  const { busy, act } = useAct(reload);
  const [month, setMonth] = useState(today().slice(0, 7));
  const ppaFields = [
    { key: 'name', label: 'Agreement name', required: true }, { key: 'customer_id', label: 'Buyer (offtaker)', type: 'select', options: opts(d.customers), required: true },
    { key: 'site_id', label: 'Plant', type: 'select', options: opts(d.sites) },
    { key: 'start_date', label: 'Starts', type: 'date', required: true }, { key: 'end_date', label: 'Ends', type: 'date' },
    { key: 'energy_rate', label: 'Energy price', type: 'number' }, { key: 'energy_unit', label: 'Energy price is per', type: 'select', options: [['MWh', 'MWh'], ['kWh', 'kWh'], ['GWh', 'GWh']], required: true },
    { key: 'capacity_mw', label: 'Contracted capacity (MW)', type: 'number' }, { key: 'capacity_rate', label: 'Capacity payment per MW per month', type: 'number' },
    { key: 'availability_guarantee_pct', label: 'Guaranteed availability (%)', type: 'number', help: 'Capacity is paid in full at or above this; below it, pro rata.' },
    { key: 'deemed_rate', label: 'Price for deemed (curtailed) energy, if different', type: 'number' },
    { key: 'index_method', label: 'Price changes', type: 'select', options: [['none', 'Fixed price'], ['fixed', 'Fixed yearly escalation'], ['index', 'Linked to an index (for example CPI)']], required: true },
    { key: 'escalation_pct', label: 'Yearly escalation (%)', type: 'number' }, { key: 'index_name', label: 'Index name' },
    { key: 'base_index_value', label: 'Index value on the base date', type: 'number' }, { key: 'base_date', label: 'Base date', type: 'date' },
  ] as any;
  const indexes = Array.from(new Set((d.ppas || []).filter((p: any) => p.index_name).map((p: any) => p.index_name))) as string[];
  return (
    <div className="stack">
      <Table search="Search agreements" title="Power purchase agreements" rows={d.ppas} empty="No agreements yet."
        actions={<FormButton primary label="Add agreement" fields={ppaFields} initial={{ energy_unit: 'MWh', index_method: 'none' }} onSubmit={(f) => act(() => rpc('mfg', 'en_ppa_save', { p_data: f }), 'Agreement saved')} />}
        cols={[
          ['Agreement', (p) => <><strong>{p.name}</strong><div className="muted">{p.customer}{p.site ? ` · ${p.site}` : ''}</div></>],
          ['Energy price', (p) => `${qty(p.energy_rate, 4)} / ${p.energy_unit}`, 'right'],
          ['Capacity', (p) => p.capacity_mw > 0 ? `${qty(p.capacity_mw)} MW at ${qty(p.capacity_rate, 2)}` : '—', 'right', true],
          ['Indexation', (p) => p.index_method === 'none' ? 'Fixed' : p.index_method === 'fixed' ? `${qty(p.escalation_pct)}% a year` : p.index_name, undefined, true],
          ['Factor today', (p) => p.factor_today === null ? 'Index value missing' : `x${qty(p.factor_today, 4)}`, 'right', true],
          ['', (p) => <FormButton small label="Edit" fields={ppaFields} initial={p} onSubmit={(f) => act(() => rpc('mfg', 'en_ppa_save', { p_id: p.id, p_data: f }), 'Saved')} />, 'right'],
        ]} />
      <div className="card stack">
        <h3 style={{ margin: 0 }}>Capacity payments</h3>
        <p className="muted">Invoices contracted MW times the indexed monthly rate, reduced pro rata when availability falls below the guarantee.</p>
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
          <label>Month<input type="month" value={month} onChange={(e) => setMonth(e.target.value)} /></label>
          {(d.ppas || []).filter((p: any) => p.capacity_mw > 0).map((p: any) => (
            <button key={p.id} disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'en_capacity_invoice', { p_ppa: p.id, p_month: `${month}-01` }), (r) => `Invoiced ${cash(r.amount)} (availability ${qty(r.availability_pct, 2)}%)`)}>Invoice {p.name}</button>
          ))}
        </div>
        <Table search="Search capacity invoices" rows={d.capacity_bills} empty="No capacity invoiced yet." cols={[['Month', (b) => String(b.month).slice(0, 7)], ['Agreement', (b) => b.ppa], ['MW', (b) => qty(b.capacity_mw), 'right', true],
          ['Index factor', (b) => qty(b.index_factor, 4), 'right', true], ['Availability', (b) => pct(b.availability_pct), 'right', true], ['Amount', (b) => cash(b.amount), 'right']]} />
      </div>
      <Table search="Search index values" title="Index values" rows={d.index_values} empty="Add the published index value each month for index-linked agreements."
        actions={<FormButton label="Add index value" fields={[{ key: 'name', label: 'Index', type: indexes.length ? 'select' : 'text', options: indexes.map((x) => [x, x]), required: true },
          { key: 'period', label: 'Month it applies from', type: 'date', required: true }, { key: 'value', label: 'Value', type: 'number', required: true }]}
          onSubmit={(f) => act(() => rpc('mfg', 'en_index_save', { p_name: f.name, p_period: f.period, p_value: Number(f.value) }), 'Saved')} />}
        cols={[['Index', (v) => v.index_name], ['From', (v) => date(v.period)], ['Value', (v) => qty(v.value, 4), 'right']]} />
    </div>
  );
}

function Outages({ d, reload }: P) {
  const { busy, act } = useAct(reload);
  const [range, setRange] = useState({ from: today().slice(0, 8) + '01', to: today() });
  const fields = [
    { key: 'site_id', label: 'Plant', type: 'select', options: opts(d.sites), required: true },
    { key: 'cause', label: 'What happened', type: 'select', options: Object.entries(CAUSES), required: true },
    { key: 'started_at', label: 'Started', type: 'datetime-local', required: true }, { key: 'ended_at', label: 'Ended', type: 'datetime-local', required: true },
    { key: 'available_mw', label: 'MW the plant could have produced', type: 'number' },
    { key: 'lost_mwh', label: 'Energy lost (MWh), if measured', type: 'number', help: 'Leave empty to use MW x hours.' },
    { key: 'ppa_id', label: 'Agreement (if only one is affected)', type: 'select', options: opts(d.ppas) },
    { key: 'reference', label: 'Grid instruction or reference' }, { key: 'notes', label: 'Notes', type: 'textarea' },
  ] as any;
  return (
    <div className="stack">
      <Table search="Search events" title="Outages and curtailment" rows={d.outages} empty="Nothing logged."
        actions={<FormButton primary label="Log an event" fields={fields} onSubmit={(f) => act(() => rpc('mfg', 'en_outage_save', { p_data: f }), 'Logged')} />}
        cols={[['Plant', (o) => o.site], ['What', (o) => CAUSES[o.cause], undefined, true], ['Start', (o) => String(o.started_at).replace('T', ' ').slice(0, 16), undefined, true], ['Hours', (o) => qty(o.hours, 2), 'right', true],
          ['Energy lost (MWh)', (o) => qty(o.mwh), 'right'], ['Reference', (o) => o.reference || '—', undefined, true],
          ['', (o) => o.claim_id ? <span className="badge">Claimed</span> : <button className="link" disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'en_outage_remove', { p_id: o.id }), 'Removed', 'Remove this event?')}>Remove</button>, 'right']]} />
      <div className="card stack">
        <h3 style={{ margin: 0 }}>Make a claim</h3>
        <p className="muted">Adds up grid curtailment and grid outages in the period for the agreement's plant and prices the lost energy. Our own breakdowns and maintenance reduce availability instead.</p>
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
          <label>From<input type="date" value={range.from} onChange={(e) => setRange({ ...range, from: e.target.value })} /></label>
          <label>To<input type="date" value={range.to} onChange={(e) => setRange({ ...range, to: e.target.value })} /></label>
          {(d.ppas || []).map((p: any) => <button key={p.id} disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'en_claim_build', { p_ppa: p.id, p_from: range.from, p_to: range.to }), (r) => `Claim of ${cash(r.amount)} for ${qty(r.deemed_mwh)} MWh`)}>Claim under {p.name}</button>)}
        </div>
      </div>
      <Table search="Search claims" title="Claims" rows={d.claims} empty="No claims yet."
        cols={[['Agreement', (c) => c.ppa], ['Period', (c) => `${date(c.period_from)} to ${date(c.period_to)}`, undefined, true], ['Events', (c) => c.events, 'right', true], ['Deemed MWh', (c) => qty(c.deemed_mwh), 'right', true],
          ['Price', (c) => qty(c.rate, 4), 'right', true], ['Amount', (c) => cash(c.amount), 'right'], ['Availability', (c) => pct(c.availability_pct), 'right', true],
          ['', (c) => c.status === 'invoiced' ? <span className="badge success">Invoiced</span> : <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
            <button className="link" disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'en_claim_invoice', { p_claim: c.id }), 'Claim invoiced')}>Invoice</button>
            <button className="link" disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'en_claim_cancel', { p_claim: c.id }), 'Cancelled', 'Cancel this claim? The events go back to unclaimed.')}>Cancel</button></div>, 'right']]} />
    </div>
  );
}

function Certificates({ d, reload }: P) {
  const { act } = useAct(reload);
  return (
    <div className="stack">
      <Table title="Generation available for certificates" rows={d.eligible} empty="Log generation in MWh or kWh at your plants first."
        cols={[['Plant', (e) => e.site], ['Generated (MWh)', (e) => qty(e.generated_mwh), 'right', true], ['Certificates issued (MWh)', (e) => qty(e.certified_mwh), 'right', true],
          ['Not yet certified (MWh)', (e) => qty(Number(e.generated_mwh) - Number(e.certified_mwh)), 'right']]} />
      <Table search="Search certificates" title="Certificates and carbon credits" rows={d.certificates} empty="Nothing recorded yet."
        actions={<FormButton primary label="Record issued certificates" fields={[
          { key: 'kind', label: 'Type', type: 'select', options: CERT_KINDS, required: true }, { key: 'site_id', label: 'Plant', type: 'select', options: opts(d.sites) },
          { key: 'registry', label: 'Registry' }, { key: 'vintage_from', label: 'Generated from', type: 'date', required: true }, { key: 'vintage_to', label: 'Generated to', type: 'date', required: true },
          { key: 'quantity', label: 'How many (MWh, or tCO2e for carbon credits)', type: 'number', required: true },
          { key: 'serial_from', label: 'Serial from' }, { key: 'serial_to', label: 'Serial to' }] as any}
          onSubmit={(f) => act(() => rpc('mfg', 'en_cert_save', { p_data: f }), 'Recorded')} />}
        cols={[['Type', (c) => c.kind === 'carbon_credit' ? 'Carbon credit' : c.kind], ['Plant', (c) => c.site || '—', undefined, true], ['Vintage', (c) => `${date(c.vintage_from)} to ${date(c.vintage_to)}`, undefined, true],
          ['Registry', (c) => c.registry || '—', undefined, true], ['Quantity', (c) => `${qty(c.quantity)} ${c.unit}`, 'right'],
          ['Status', (c) => c.status === 'sold' ? `Sold to ${c.buyer} at ${qty(c.price, 2)}` : c.status === 'retired' ? `Retired for ${c.retired_for}` : 'Held'],
          ['', (c) => c.status !== 'held' ? null : <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
            <FormButton small label="Sell" fields={[{ key: 'customer', label: 'Buyer', type: 'select', options: opts(d.customers), required: true },
              { key: 'qty', label: `How many (up to ${c.quantity})`, type: 'number' }, { key: 'price', label: 'Price each', type: 'number', required: true }] as any}
              onSubmit={(f) => act(() => rpc('mfg', 'en_cert_sell', { p_cert: c.id, p_customer: f.customer, p_price: Number(f.price), p_qty: f.qty === '' ? null : Number(f.qty) }), 'Sold and invoiced')} />
            <FormButton small label="Retire" fields={[{ key: 'for', label: 'Retired on behalf of', required: true }, { key: 'qty', label: `How many (up to ${c.quantity})`, type: 'number' }] as any}
              onSubmit={(f) => act(() => rpc('mfg', 'en_cert_retire', { p_cert: c.id, p_for: f.for, p_qty: f.qty === '' ? null : Number(f.qty) }), 'Retired')} />
          </div>, 'right']]} />
    </div>
  );
}
