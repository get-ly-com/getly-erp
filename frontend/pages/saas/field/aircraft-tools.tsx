import { useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import Icon from '@/components/Icon';
import { SkeletonTable } from '@/components/Skeleton';
import s from '@/styles/field.module.css';
import { Tabs } from '@/components/FleetForms';
import { useRpc } from '@/components/RetailKit';
import { toast } from '@/components/Toast';
import { call, ConfirmButton, CsvImport, FormButton, Table } from '@/components/ToolKit';
import useSubmit from '@/lib/useSubmit';

export default function AircraftTools() {
  return <AppShell><AircraftToolsApp /></AppShell>;
}

const TABS = [
  { key: 'limits', label: 'Duty limit rules' },
  { key: 'parts', label: 'Parts and components' },
  { key: 'ads', label: 'Airworthiness directives' },
  { key: 'costs', label: 'Maintenance costs' },
  { key: 'wb', label: 'Weight and balance' },
  { key: 'pax', label: 'Passengers and tickets' },
  { key: 'bsp', label: 'BSP statement' }
];

function AircraftToolsApp() {
  const [tab, setTab] = useState('limits');
  const { data, error, reload } = useRpc<any>('field', 'air_tools');
  const overdueAds = (data?.ads || []).filter((r: any) => r.overdue && r.status !== 'complied' && r.status !== 'not_applicable');
  const lowParts = (data?.parts || []).filter((r: any) => r.low);
  const tabs = TABS.map((x) => ({
    ...x,
    count: !data ? undefined : ({ parts: (data.parts || []).length, ads: (data.ads || []).length, costs: (data.maint_costs || []).length, wb: (data.plans || []).length, pax: (data.passengers || []).length } as Record<string, number>)[x.key],
    flag: (x.key === 'ads' && overdueAds.length > 0) || (x.key === 'parts' && lowParts.length > 0)
  }));
  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head"><div><h1>Aircraft tools</h1><p className="muted">Duty rules by regulator, parts and life-limited components, directives, weight and balance, maintenance costs in the books, passengers and BSP checks.</p></div></div>
      {data && (overdueAds.length > 0 || lowParts.length > 0) && (
        <div className={`${s.attention} ${overdueAds.length ? s.attentionBad : ''}`} role="note" aria-label="Needs attention">
          <Icon name="warn" size={16} />
          <span>
            <strong>Needs attention</strong>
            {[overdueAds.length ? `${overdueAds.length} airworthiness ${overdueAds.length === 1 ? 'directive is' : 'directives are'} overdue` : '',
              lowParts.length ? `${lowParts.length} ${lowParts.length === 1 ? 'part is' : 'parts are'} running low` : ''].filter(Boolean).join(' · ')}
          </span>
          {overdueAds.length > 0 && tab !== 'ads' && <button type="button" className="small" onClick={() => setTab('ads')}>See directives</button>}
          {lowParts.length > 0 && tab !== 'parts' && <button type="button" className="small" onClick={() => setTab('parts')}>See parts</button>}
        </div>
      )}
      <Tabs tabs={tabs} value={tab} onChange={setTab} label="Aircraft tools" />
      <ErrorNotice message={error} onRetry={reload} />
      {!data && !error && <SkeletonTable rows={4} columns={4} />}
      {data && tab === 'limits' && <Limits data={data} reload={reload} />}
      {data && tab === 'parts' && <Parts data={data} reload={reload} />}
      {data && tab === 'ads' && <Ads data={data} reload={reload} />}
      {data && tab === 'costs' && <Costs data={data} reload={reload} />}
      {data && tab === 'wb' && <WeightBalance data={data} reload={reload} />}
      {data && tab === 'pax' && <Passengers data={data} reload={reload} />}
      {data && tab === 'bsp' && <Bsp data={data} reload={reload} />}
    </div>
  );
}

function Limits({ data, reload }: { data: any; reload: () => void }) {
  const l = data.limits || {};
  return (
    <div className="stack">
      <div className="card stack">
        <p className="muted small">Pick your regulator to load its headline flight and duty limits. Every crew duty you log is checked against them, and going over needs a written reason. Your approved operations manual still decides; adjust the numbers on the Aircraft page if your scheme differs.</p>
        <Table rows={data.presets} empty="" cols={[['name', 'Regulator'], ['note', 'What it sets']]}
          actions={(p) => data.can_manage && (
            <ConfirmButton label={data.regulator === p.code ? 'In use' : 'Use these'} okText="Limits set" confirm={`Use the ${p.name} limits for all crew duty checks?`}
              run={() => call('field', 'air_apply_ftl_preset', { p_code: p.code })} onDone={reload} />
          )} />
      </div>
      <div className="card"><strong>Limits now in use</strong>
        <Table rows={[l]} empty="No limits set." cols={[['max_duty_hours_day', 'Duty hours a day'], ['max_flight_hours_day', 'Flight hours a duty'], ['max_duty_hours_7d', 'Duty hours in 7 days', undefined, true],
          ['max_flight_hours_28d', 'Flight hours in 28 days', undefined, true], ['max_flight_hours_year', 'Flight hours in 12 months', undefined, true], ['min_rest_hours', 'Minimum rest']]} />
      </div>
    </div>
  );
}

function Parts({ data, reload }: { data: any; reload: () => void }) {
  return (
    <div className="stack">
      <div className="card stack">
        <div className="page-head"><strong>Parts in stock</strong>
          <FormButton label="Receive parts" title="Receive parts into stock" okText="Stock updated" primary onDone={reload}
            fields={[{ key: 'part_no', label: 'Part number', required: true }, { key: 'description', label: 'What it is', required: true }, { key: 'qty', label: 'Quantity', type: 'number', required: true },
              { key: 'unit_cost', label: 'Cost each', type: 'number' }, { key: 'min_qty', label: 'Warn when stock is down to', type: 'number' }, { key: 'location', label: 'Shelf or store' }]}
            run={(v) => call('field', 'air_save_part', { p_data: v })} />
        </div>
        <Table search="Search parts" rows={data.parts} empty="No parts yet." cols={[['part_no', 'Part number', undefined, true], ['description', 'Part'], ['qty', 'In stock'], ['unit_cost', 'Cost each', undefined, true], ['location', 'Where', undefined, true], ['low', 'Running low']]} />
      </div>
      <div className="card stack">
        <div className="page-head"><strong>Life-limited components fitted</strong>
          <FormButton label="Fit a component" title="Fit a component" okText="Component fitted" onDone={reload}
            intro={<p className="muted small">Choosing a part from stock takes one out of stock and puts its cost on the maintenance log. A component already in the same position is marked removed.</p>}
            fields={[{ key: 'aircraft_id', label: 'Aircraft', type: 'select', required: true, options: data.aircraft }, { key: 'part_id', label: 'From stock', type: 'select', options: data.parts },
              { key: 'part_no', label: 'Or part number (not from stock)' }, { key: 'serial_no', label: 'Serial number' }, { key: 'position', label: 'Position, like Left engine' },
              { key: 'hours_at_install', label: 'Hours it already had', type: 'number' }, { key: 'cycles_at_install', label: 'Cycles it already had', type: 'number' },
              { key: 'life_hours', label: 'Life limit (hours)', type: 'number' }, { key: 'life_cycles', label: 'Life limit (cycles)', type: 'number' }, { key: 'life_months', label: 'Life limit (months)', type: 'number' },
              { key: 'cost', label: 'Cost (if not from stock)', type: 'number' }]}
            run={(v) => call('field', 'air_install_component', { p_aircraft: v.aircraft_id, p_data: v })} />
        </div>
        <Table search="Search components" rows={data.components} empty="No components tracked yet." cols={[['registration', 'Aircraft'], ['position', 'Position', undefined, true], ['part_no', 'Part', undefined, true], ['serial_no', 'Serial', undefined, true],
          ['hours_since_new', 'Hours since new', undefined, true], ['hours_left', 'Hours left'], ['cycles_left', 'Cycles left', undefined, true], ['expires_on', 'Life ends', undefined, true], ['remaining_pct', '% life left']]} />
      </div>
    </div>
  );
}

function Ads({ data, reload }: { data: any; reload: () => void }) {
  return (
    <div className="card stack">
      <div className="page-head"><strong>Airworthiness directives</strong>
        <FormButton label="Add a directive" title="Add an airworthiness directive" okText="Directive saved" primary onDone={reload}
          fields={[{ key: 'aircraft_id', label: 'Aircraft', type: 'select', required: true, options: data.aircraft }, { key: 'ad_number', label: 'Directive number', required: true },
            { key: 'title', label: 'What it requires', required: true }, { key: 'due_on', label: 'Due by date', type: 'date' }, { key: 'due_hours', label: 'Due by aircraft hours', type: 'number' },
            { key: 'every_hours', label: 'Repeats every (hours)', type: 'number' }, { key: 'every_months', label: 'Repeats every (months)', type: 'number' },
            { key: 'status', label: 'Status', type: 'select', required: true, options: [{ value: 'open', label: 'Open' }, { value: 'not_applicable', label: 'Does not apply' }] }]}
          initial={{ status: 'open' }} run={(v) => call('field', 'air_save_ad', { p_aircraft: v.aircraft_id, p_data: v })} />
      </div>
      <Table search="Search directives" rows={data.ads} empty="No directives recorded." cols={[['registration', 'Aircraft', undefined, true], ['ad_number', 'Number'], ['title', 'Requires', undefined, true], ['status', 'Status'],
        ['due_on', 'Due date', undefined, true], ['hours_left', 'Hours left', undefined, true], ['overdue', 'Overdue'], ['last_done_on', 'Last done', undefined, true]]}
        actions={(d) => d.status !== 'complied' && (
          <FormButton label="Signed off" title={`Sign off ${d.ad_number}`} okText="Signed off" onDone={reload}
            fields={[{ key: 'date', label: 'Done on', type: 'date', required: true }, { key: 'cost', label: 'Cost', type: 'number' }, { key: 'notes', label: 'Notes', type: 'textarea' }]}
            initial={{ date: new Date().toISOString().slice(0, 10) }}
            run={(v) => call('field', 'air_comply_ad', { p_ad: d.id, p_date: v.date, p_cost: v.cost || 0, p_notes: v.notes })} />
        )} />
    </div>
  );
}

function Costs({ data, reload }: { data: any; reload: () => void }) {
  return (
    <div className="card stack">
      <strong>Maintenance costs</strong>
      <p className="muted small">Put each cost in the books: with a supplier it becomes a bill to pay; without one it is recorded as paid.</p>
      <Table search="Search maintenance costs" rows={data.maint_costs} empty="No maintenance costs yet." cols={[['done_on', 'Date', undefined, true], ['registration', 'Aircraft', undefined, true], ['title', 'Work'], ['cost', 'Cost'], ['in_books', 'In the books']]}
        actions={(m) => !m.in_books && (
          <FormButton label="Put in the books" title="Put this cost in the books" okText="Posted" onDone={reload}
            fields={[{ key: 'vendor', label: 'Supplier (leave empty if already paid)', type: 'select', options: data.vendors }, { key: 'account', label: 'Expense account', type: 'select', options: data.expense_accounts }]}
            run={(v) => call('field', 'air_post_maint_cost', { p_log: m.id, p_vendor: v.vendor || null, p_account: v.account || null })} />
        )} />
    </div>
  );
}

function WeightBalance({ data, reload }: { data: any; reload: () => void }) {
  const [air, setAir] = useState(data.aircraft[0]?.id || '');
  const a = data.aircraft.find((x: any) => x.id === air);
  const [loads, setLoads] = useState<Record<string, string>>({});
  const [trip, setTrip] = useState({ distance_nm: '', fuel_kg: '', from_place: '', to_place: '', charter_id: '' });
  const [result, setResult] = useState<any>(null);
  const { busy, run } = useSubmit();
  const plan = (save: boolean) => run(async () => {
    try {
      const r = await call('field', 'air_plan_flight', { p_aircraft: air, p_save: save,
        p_data: { ...trip, loads: Object.entries(loads).filter(([, kg]) => kg).map(([station_id, kg]) => ({ station_id, kg })) } });
      setResult(r); if (save) { toast.success('Flight plan saved'); reload(); }
    } catch (err: any) { toast.error('Could not work it out', { detail: err.message }); }
  });
  return (
    <div className="stack">
      <div className="card stack">
        <div className="form-grid">
          <label>Aircraft<select value={air} onChange={(e) => { setAir(e.target.value); setLoads({}); setResult(null); }}>{data.aircraft.map((x: any) => <option key={x.id} value={x.id}>{x.registration}</option>)}</select></label>
        </div>
        {a && (
          <FormButton label="Set weights and stations" title={`Weight and balance for ${a.registration}`} okText="Saved" onDone={reload}
            intro={<p className="muted small">From the aircraft&apos;s weight and balance report. Arms are in metres from the datum. Stations: one per line as name; arm; maximum kg.</p>}
            fields={[{ key: 'empty_weight_kg', label: 'Empty weight (kg)', type: 'number', required: true }, { key: 'empty_arm_m', label: 'Empty arm (m)', type: 'number', required: true },
              { key: 'mtow_kg', label: 'Maximum take-off weight (kg)', type: 'number' }, { key: 'cg_fwd_m', label: 'Forward limit (m)', type: 'number' }, { key: 'cg_aft_m', label: 'Aft limit (m)', type: 'number' },
              { key: 'fuel_arm_m', label: 'Fuel arm (m)', type: 'number' }, { key: 'fuel_burn_kg_h', label: 'Fuel burn (kg an hour)', type: 'number' }, { key: 'cruise_kts', label: 'Cruise speed (knots)', type: 'number' },
              { key: 'stations', label: 'Loading stations', type: 'textarea' }]}
            initial={{ ...a, stations: (a.stations || []).map((s: any) => [s.name, s.arm_m, s.max_kg ?? ''].join('; ')).join('\n') }}
            run={(v) => call('field', 'air_save_wb', { p_aircraft: a.id, p_data: v,
              p_stations: String(v.stations || '').split('\n').map((x) => x.trim()).filter(Boolean).map((x) => { const [name, arm_m, max_kg] = x.split(';').map((y) => y.trim()); return { name, arm_m, max_kg }; }) })} />
        )}
      </div>
      {a && (
        <div className="card stack">
          <strong>Plan a flight</strong>
          <div className="form-grid">
            {(a.stations || []).map((s: any) => (
              <label key={s.id}>{s.name} (kg)<input type="number" min={0} value={loads[s.id] || ''} onChange={(e) => setLoads({ ...loads, [s.id]: e.target.value })} /></label>
            ))}
            <label>Fuel on board (kg)<input type="number" min={0} value={trip.fuel_kg} onChange={(e) => setTrip({ ...trip, fuel_kg: e.target.value })} /></label>
            <label>Distance (nautical miles)<input type="number" min={0} value={trip.distance_nm} onChange={(e) => setTrip({ ...trip, distance_nm: e.target.value })} /></label>
            <label>From<input value={trip.from_place} onChange={(e) => setTrip({ ...trip, from_place: e.target.value })} /></label>
            <label>To<input value={trip.to_place} onChange={(e) => setTrip({ ...trip, to_place: e.target.value })} /></label>
            <label>Charter<select value={trip.charter_id} onChange={(e) => setTrip({ ...trip, charter_id: e.target.value })}><option value="">None</option>{data.charters.map((c: any) => <option key={c.value} value={c.value}>{c.label}</option>)}</select></label>
          </div>
          <div className="form-actions"><button disabled={busy} onClick={() => plan(false)}>Check</button><button className="primary" disabled={busy} onClick={() => plan(true)}>Check and save</button></div>
          {result && (
            <p className={result.within_limits ? '' : 'error'}>
              Take-off {result.takeoff_kg} kg, centre of gravity {result.cg_m} m. Landing {result.landing_kg} kg at {result.landing_cg_m} m.
              {result.est_hours != null && ` About ${result.est_hours} hours, ${result.trip_fuel_kg ?? '?'} kg trip fuel.`}
              {result.within_limits ? ' Within limits.' : ` ${result.problems.join('; ')}.`}
            </p>
          )}
        </div>
      )}
      <div className="card"><strong>Saved flight plans</strong>
        <Table search="Search load plans" rows={data.plans} empty="None yet." cols={[['created_at', 'Made', undefined, true], ['registration', 'Aircraft'], ['from_place', 'From', undefined, true], ['to_place', 'To'], ['takeoff_kg', 'Take-off kg', undefined, true], ['cg_m', 'CG m', undefined, true], ['within_limits', 'Within limits'], ['problems', 'Problems', undefined, true]]} />
      </div>
    </div>
  );
}

function Passengers({ data, reload }: { data: any; reload: () => void }) {
  return (
    <div className="stack">
      <div className="card stack">
        <div className="page-head"><strong>Passengers</strong>
          <FormButton label="Add a passenger" title="Add a passenger" okText="Passenger added" primary onDone={reload}
            fields={[{ key: 'charter_id', label: 'Charter', type: 'select', required: true, options: data.charters }, { key: 'name', label: 'Name as on passport', required: true },
              { key: 'seat', label: 'Seat' }, { key: 'weight_kg', label: 'Body weight (kg)', type: 'number' }, { key: 'bag_kg', label: 'Bags (kg)', type: 'number' },
              { key: 'fare', label: 'Fare', type: 'number' }, { key: 'pnr', label: 'Booking reference' }]}
            run={(v) => call('field', 'air_add_passenger', { p_charter: v.charter_id, p_data: v })} />
        </div>
        <p className="muted small">E-tickets made here carry Get-ly&apos;s own numbers. They are not IATA tickets.</p>
        <Table search="Search passengers" rows={data.passengers} empty="No passengers yet." cols={[['charter', 'Charter', undefined, true], ['name', 'Passenger'], ['seat', 'Seat', undefined, true], ['fare', 'Fare'], ['pnr', 'Booking ref', undefined, true], ['ticket_number', 'Ticket', undefined, true], ['status', 'Status'], ['source', 'From', undefined, true]]}
          actions={(p) => !p.ticket_number && <ConfirmButton label="Issue e-ticket" okText="Ticket issued" run={() => call('field', 'air_issue_ticket', { p_passenger: p.id })} onDone={reload} />} />
      </div>
      <CsvImport label="Import bookings from your reservation system" onDone={reload}
        hint="Export bookings as CSV with the charter number, passenger name, and optionally seat, fare, booking reference and ticket number. Bookings already here are skipped."
        aliases={{ charter_number: ['charter', 'charter no', 'flight', 'trip'], name: ['passenger', 'passenger name', 'pax'], seat: [], fare: ['price', 'amount'], pnr: ['booking reference', 'record locator', 'locator'], ticket_number: ['ticket', 'ticket no', 'eticket'] }}
        send={(rows) => call('field', 'air_import_bookings', { p_rows: rows })} />
    </div>
  );
}

function Bsp({ data, reload }: { data: any; reload: () => void }) {
  const [period, setPeriod] = useState('');
  const [check, setCheck] = useState<any>(null);
  return (
    <div className="stack">
      <div className="card stack">
        <label>Billing period, like 2026-11-1<input value={period} onChange={(e) => setPeriod(e.target.value)} list="bsp-periods" /></label>
        <datalist id="bsp-periods">{data.bsp_periods.map((p: string) => <option key={p} value={p} />)}</datalist>
        {period && <ConfirmButton label="Show this period" okText="Loaded" run={() => call('field', 'air_bsp_check', { p_period: period })} onDone={setCheck} />}
      </div>
      {period && (
        <CsvImport label="Import the BSP billing statement" onDone={(r) => { setCheck(r); reload(); }}
          hint="The billing analysis from BSPlink saved as CSV: ticket number, fare, tax, commission and net. Each line is matched to the tickets in Get-ly."
          aliases={{ ticket_number: ['ticket', 'document number', 'ticket no', 'doc number'], fare: ['fare amount', 'gross fare'], tax: ['taxes', 'tax amount'], commission: ['comm', 'std comm'], net: ['net amount', 'balance payable', 'net remit'] }}
          send={(rows) => call('field', 'air_import_bsp', { p_period: period, p_rows: rows })} />
      )}
      {check && (
        <div className="card"><strong>Period {check.period}: net {check.total_net}</strong>
          <Table search="Search tickets" rows={check.lines} empty="No lines." cols={[['ticket_number', 'Ticket'], ['passenger', 'Passenger', undefined, true], ['fare', 'BSP fare', undefined, true], ['our_fare', 'Our fare', undefined, true], ['net', 'Net'], ['result', 'Check']]} />
        </div>
      )}
    </div>
  );
}
