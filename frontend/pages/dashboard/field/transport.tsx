import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import Icon from '@/components/Icon';
import { SkeletonTable } from '@/components/Skeleton';
import s from '@/styles/field.module.css';
import { isoLocal, Tabs } from '@/components/FleetForms';
import { useRpc } from '@/components/RetailKit';
import { toast } from '@/components/Toast';
import { call, ConfirmButton, FormButton, Table } from '@/components/ToolKit';
import { formatDate, money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

// Transport pack: run sheets, freight documents (bill of lading, waybill, CMR) and freight invoices,
// driver hours with daily and weekly limits, and the quarterly IFTA fuel tax report.
export default function Transport() {
  return <AppShell><TransportApp /></AppShell>;
}

const TABS = [
  { key: 'runs', label: 'Run sheets' },
  { key: 'docs', label: 'Freight documents' },
  { key: 'hours', label: 'Driver hours' },
  { key: 'ifta', label: 'IFTA fuel tax' }
];

const DOC_NAMES: Record<string, string> = { bol: 'Bill of lading', waybill: 'Waybill', cmr: 'CMR consignment note' };

function TransportApp() {
  const [tab, setTab] = useState('runs');
  const { data, error, reload } = useRpc<any>('field', 'transport_overview');
  const tabs = TABS.map((x) => ({ ...x, count: !data ? undefined : x.key === 'runs' ? data.trips?.length : x.key === 'docs' ? data.docs?.length : undefined }));
  return (
    <div className="stack">
      <div className="no-print"><FieldNav /></div>
      <div className="page-head no-print"><div><h1>Transport</h1><p className="muted">Plan and print run sheets, issue bills of lading, waybills and CMR notes, invoice the freight, keep driver hours legal and file IFTA.</p></div></div>
      <div className="no-print"><Tabs tabs={tabs} value={tab} onChange={setTab} label="Transport" /></div>
      <ErrorNotice message={error} onRetry={reload} />
      {!data && !error && <SkeletonTable rows={4} columns={4} />}
      {data && tab === 'runs' && <Runs data={data} reload={reload} />}
      {data && tab === 'docs' && <Docs data={data} reload={reload} />}
      {data && tab === 'hours' && <Hours data={data} />}
      {data && tab === 'ifta' && <Ifta data={data} />}
    </div>
  );
}

const vehicleOptions = (data: any) => (data.vehicles || []).map((v: any) => ({ value: v.id, label: `${v.registration}${v.make_model ? ` · ${v.make_model}` : ''}` }));
const driverOptions = (data: any) => (data.drivers || []).map((d: any) => ({ value: d.id, label: d.name }));

function Runs({ data, reload }: { data: any; reload: () => void }) {
  const [trip, setTrip] = useState('');
  const [sheet, setSheet] = useState<any>(null);
  const [vehicle, setVehicle] = useState('');
  const [driver, setDriver] = useState('');
  const [loadError, setLoadError] = useState('');
  const { busy, run } = useSubmit();
  const load = async (id: string) => {
    setTrip(id); setSheet(null); setLoadError('');
    if (!id) return;
    try {
      const r = await call('field', 'run_sheet', { p_trip: id });
      setSheet(r);
      const t = data.trips.find((x: any) => x.id === id);
      setVehicle(t?.vehicle_id || ''); setDriver(t?.driver_id || '');
    } catch (err: any) { setLoadError(err.message); }
  };
  useEffect(() => { if (!trip && data.trips?.[0]) load(data.trips[0].id); /* eslint-disable-next-line react-hooks/exhaustive-deps */ }, [data]);
  const assign = () => run(async () => {
    try {
      const r = await call('field', 'assign_trip', { p_trip: trip, p_vehicle: vehicle, p_driver: driver || null });
      if (r.warnings?.length) toast.error('Assigned, but check this', { detail: r.warnings.join('; ') }); else toast.success('Vehicle and driver assigned');
      reload(); load(trip);
    } catch (err: any) { toast.error('Could not assign', { detail: err.message }); }
  });
  const optimise = () => run(async () => {
    try {
      const r = await call('field', 'optimise_trip_route', { p_trip: trip });
      toast.success(r.km_saved > 0 ? `New order saves about ${r.km_saved} km` : 'This order is already the shortest we found');
      load(trip);
    } catch (err: any) { toast.error('Could not order the route', { detail: err.message }); }
  });
  return (
    <div className="stack">
      <div className="card stack no-print">
        <div className="form-grid">
          <label>Trip
            <select value={trip} onChange={(e) => load(e.target.value)}>
              <option value="">Choose a trip</option>
              {(data.trips || []).map((t: any) => <option key={t.id} value={t.id}>{t.label}</option>)}
            </select>
          </label>
          <label>Vehicle
            <select value={vehicle} onChange={(e) => setVehicle(e.target.value)}>
              <option value="">Choose a vehicle</option>
              {vehicleOptions(data).map((o: any) => <option key={o.value} value={o.value}>{o.label}</option>)}
            </select>
          </label>
          <label>Driver
            <select value={driver} onChange={(e) => setDriver(e.target.value)}>
              <option value="">No driver yet</option>
              {driverOptions(data).map((o: any) => <option key={o.value} value={o.value}>{o.label}</option>)}
            </select>
          </label>
        </div>
        {!data.trips?.length && <p className="muted small">No trips yet. Add one on the Fleet page, then add its stops in Fleet tools.</p>}
        <ErrorNotice message={loadError} onRetry={() => load(trip)} />
        <div className="form-actions">
          <button className="primary" disabled={!trip || !vehicle || busy} aria-busy={busy} onClick={assign}>Assign vehicle and driver</button>
          <button disabled={!trip || busy} onClick={optimise}>Find the shortest stop order</button>
          <button disabled={!sheet} onClick={() => window.print()}>Print run sheet</button>
        </div>
        <p className="muted small">Stop order uses nearest-neighbour then 2-opt on the map positions, so no paid map service is needed. Edit stops in Fleet tools.</p>
      </div>
      {sheet && <RunSheet sheet={sheet} />}
    </div>
  );
}

function RunSheet({ sheet }: { sheet: any }) {
  const stops = sheet.stops || [];
  return (
    <div className="card stack">
      <div className="page-head"><div><h2>Run sheet</h2><p className="muted">{formatDate(sheet.trip_date)} · {sheet.origin || '?'} to {sheet.destination || '?'}</p></div>
        <strong className={s.num}>About {sheet.km} km</strong></div>
      <div className="form-grid">
        <div><span className="muted small">Vehicle</span><div>{sheet.vehicle}{sheet.make_model ? ` · ${sheet.make_model}` : ''}{sheet.trailer ? ` + trailer ${sheet.trailer}` : ''}</div></div>
        <div><span className="muted small">Driver</span><div>{sheet.driver || 'Not assigned'}{sheet.driver_phone ? ` · ${sheet.driver_phone}` : ''}</div></div>
        <div><span className="muted small">Customer</span><div>{sheet.customer || '-'}</div></div>
        <div><span className="muted small">Cargo</span><div>{sheet.cargo || '-'}</div></div>
      </div>
      {sheet.notes && <p><strong>Notes:</strong> {sheet.notes}</p>}
      <table className="table">
        <thead><tr><th>#</th><th>Stop</th><th>Address</th><th>Load</th><th>Arrived</th><th>Signature</th></tr></thead>
        <tbody>
          {stops.length === 0 && <tr><td colSpan={6} className="muted">No stops yet.</td></tr>}
          {stops.map((st: any) => {
            const loads = (sheet.loads || []).filter((l: any) => l.stop_id === st.id);
            return (
              <tr key={st.id}>
                <td>{st.seq}</td><td>{st.label}{st.is_depot ? ' (depot)' : ''}</td><td>{st.address || ''}</td>
                <td>{loads.map((l: any) => `${l.description}${l.pallets ? `, ${l.pallets} pal` : ''}`).join('; ')}</td>
                <td>{st.done_at ? new Date(st.done_at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }) : '______'}</td><td>__________</td>
              </tr>
            );
          })}
        </tbody>
      </table>
      {(sheet.loads || []).length > 0 && <p className="muted small">Total load: {(sheet.loads || []).reduce((a: number, l: any) => a + Number(l.weight_kg || 0), 0)} kg, {(sheet.loads || []).reduce((a: number, l: any) => a + Number(l.pallets || 0), 0)} pallets.</p>}
      <p className="muted small">Driver signature ____________________ &nbsp; Vehicle check done ☐ &nbsp; Start km ________ &nbsp; End km ________</p>
    </div>
  );
}

const parseGoods = (text: string) => text.split('\n').map((l) => l.trim()).filter(Boolean).map((l) => {
  const [description, packages, package_type, weight_kg, volume_m3, hazmat_class] = l.split(';').map((x) => x.trim());
  return { description, packages: Number(packages) || 0, package_type: package_type || 'pallet', weight_kg: Number(weight_kg) || 0, volume_m3: Number(volume_m3) || 0, hazmat_class: hazmat_class || '' };
});

function Docs({ data, reload }: { data: any; reload: () => void }) {
  const [doc, setDoc] = useState<any>(null);
  const [loadError, setLoadError] = useState('');
  const open = async (id: string) => {
    setLoadError('');
    try { setDoc(await call('field', 'freight_doc', { p_id: id })); } catch (err: any) { setLoadError(err.message); }
  };
  const tripOptions = (data.trips || []).map((t: any) => ({ value: t.id, label: t.label }));
  return (
    <div className="stack">
      <div className="card stack no-print">
        <div className="page-head"><strong>Freight documents</strong>
          <FormButton label="New document" title="New freight document" okText="Document issued" primary disabled={!tripOptions.length}
            onDone={(id) => { reload(); if (id) open(id); }}
            intro={<p className="muted small">Goods, one line each: description; packages; package type; weight kg; volume m3; hazard class (leave empty if none).</p>}
            fields={[
              { key: 'doc_type', label: 'Document', type: 'select', required: true, options: Object.entries(DOC_NAMES).map(([value, label]) => ({ value, label })) },
              { key: 'trip_id', label: 'Trip', type: 'select', required: true, options: tripOptions },
              { key: 'shipper_name', label: 'Shipper (sender)', required: true }, { key: 'shipper_address', label: 'Shipper address' },
              { key: 'consignee_name', label: 'Consignee (receiver)', required: true }, { key: 'consignee_address', label: 'Consignee address' },
              { key: 'notify_party', label: 'Notify party' }, { key: 'carrier_name', label: 'Carrier' },
              { key: 'place_of_loading', label: 'Place of loading' }, { key: 'place_of_delivery', label: 'Place of delivery' },
              { key: 'goods', label: 'Goods', type: 'textarea', required: true },
              { key: 'declared_value', label: 'Declared value', type: 'number' }, { key: 'currency', label: 'Currency' },
              { key: 'freight_terms', label: 'Freight terms', type: 'select', options: [{ value: 'prepaid', label: 'Prepaid' }, { value: 'collect', label: 'Collect' }, { value: 'third_party', label: 'Third party' }] },
              { key: 'special_instructions', label: 'Special instructions', type: 'textarea' }, { key: 'issued_on', label: 'Issued on', type: 'date' }]}
            initial={{ doc_type: 'bol', freight_terms: 'prepaid', trip_id: tripOptions[0]?.value || '' }}
            run={(v) => call('field', 'save_freight_doc', { p_id: null, p_data: { ...v, goods: parseGoods(String(v.goods || '')) } })} />
        </div>
        <Table search="Search documents" rows={data.docs} empty="No freight documents yet." cols={[['doc_number', 'Number'], ['doc_type', 'Type', (r) => DOC_NAMES[r.doc_type]],
          ['shipper_name', 'Shipper', undefined, true], ['consignee_name', 'Consignee'], ['issued_on', 'Issued', (r) => formatDate(r.issued_on), true],
          ['trip_status', 'Freight', (r) => (r.invoice_id ? 'Invoiced' : r.trip_status === 'done' ? 'Delivered' : 'Planned')]]}
          actions={(r) => <button className="small" onClick={() => open(r.id)}>Open</button>} />
        <ErrorNotice message={loadError} />
      </div>
      {doc && <FreightDoc doc={doc} onInvoiced={() => { reload(); open(doc.id); }} />}
    </div>
  );
}

function FreightDoc({ doc, onInvoiced }: { doc: any; onInvoiced: () => void }) {
  const goods = doc.goods || [];
  const total = (k: string) => goods.reduce((a: number, g: any) => a + Number(g[k] || 0), 0);
  const party = (title: string, name: string, address?: string) => (
    <div><span className="muted small">{title}</span><div><strong>{name || '-'}</strong></div>{address && <div className="small">{address}</div>}</div>
  );
  return (
    <div className="card stack">
      <div className="form-actions no-print">
        <button onClick={() => window.print()}>Print document</button>
        {!doc.invoice_id && doc.trip_status === 'done' && (
          <ConfirmButton small={false} label={`Invoice the freight (${money(doc.revenue)})`} confirm="Raise the freight invoice for this trip?" okText="Freight invoice raised"
            run={() => call('field', 'invoice_trip', { p_id: doc.trip_id, p_confirm: true })} onDone={onInvoiced} />
        )}
        {!doc.invoice_id && doc.trip_status !== 'done' && <p className="muted small">Mark the trip as done on the Fleet page to invoice the freight.</p>}
        {doc.invoice_id && <span className="muted">Freight invoiced</span>}
      </div>
      <div className="page-head"><div><h2>{DOC_NAMES[doc.doc_type]}</h2><p className="muted">{doc.doc_type === 'cmr' ? 'Convention on the Contract for the International Carriage of Goods by Road' : doc.company}</p></div>
        <strong className={s.num}>No. {doc.doc_number}</strong></div>
      <div className="form-grid">
        {party(doc.doc_type === 'cmr' ? '1. Sender' : 'Shipper', doc.shipper_name, doc.shipper_address)}
        {party(doc.doc_type === 'cmr' ? '2. Consignee' : 'Consignee', doc.consignee_name, doc.consignee_address)}
        {party(doc.doc_type === 'cmr' ? '16. Carrier' : 'Carrier', doc.carrier_name || doc.company, `Vehicle ${doc.vehicle}${doc.trailer ? `, trailer ${doc.trailer}` : ''}${doc.driver ? `, driver ${doc.driver}` : ''}`)}
        {doc.notify_party && party('Notify party', doc.notify_party)}
        {party(doc.doc_type === 'cmr' ? '4. Place of taking over' : 'Place of loading', doc.place_of_loading, formatDate(doc.trip_date))}
        {party(doc.doc_type === 'cmr' ? '3. Place of delivery' : 'Place of delivery', doc.place_of_delivery)}
      </div>
      <table className="table">
        <thead><tr><th>Description of goods</th><th>Packages</th><th>Type</th><th>Weight kg</th><th>Volume m3</th><th>Hazard class</th></tr></thead>
        <tbody>
          {goods.map((g: any, i: number) => <tr key={i}><td>{g.description}</td><td>{g.packages}</td><td>{g.package_type}</td><td>{g.weight_kg}</td><td>{g.volume_m3}</td><td>{g.hazmat_class || '-'}</td></tr>)}
          <tr><td><strong>Total</strong></td><td><strong>{total('packages')}</strong></td><td></td><td><strong>{total('weight_kg')}</strong></td><td><strong>{total('volume_m3')}</strong></td><td></td></tr>
        </tbody>
      </table>
      <div className="form-grid">
        <div><span className="muted small">Freight terms</span><div>{doc.freight_terms === 'third_party' ? 'Third party' : doc.freight_terms === 'collect' ? 'Collect' : 'Prepaid'}</div></div>
        <div><span className="muted small">Declared value</span><div>{doc.declared_value != null ? `${doc.declared_value} ${doc.currency || ''}` : '-'}</div></div>
        <div><span className="muted small">Issued</span><div>{formatDate(doc.issued_on)}</div></div>
      </div>
      {doc.special_instructions && <p><strong>Instructions:</strong> {doc.special_instructions}</p>}
      <div className="form-grid">
        <p className="small">Shipper signature<br /><br />____________________</p>
        <p className="small">Carrier / driver signature<br /><br />____________________</p>
        <p className="small">Received in good order by consignee<br /><br />____________________</p>
      </div>
    </div>
  );
}

function Hours({ data }: { data: any }) {
  const { data: h, error, reload } = useRpc<any>('field', 'driver_hours', { p_from: null, p_to: null });
  const lim = h?.limits || {};
  const days = (h?.days || []).map((d: any) => ({ ...d, warn: [
    d.drive_hours > lim.drive_day ? `driving ${d.drive_hours}h over ${lim.drive_day}h day limit` : '',
    d.duty_hours > lim.duty_day ? `on duty ${d.duty_hours}h over ${lim.duty_day}h day limit` : '',
    d.drive_7d > lim.drive_week ? `driving ${d.drive_7d}h in 7 days over ${lim.drive_week}h` : '',
    d.duty_7d > lim.duty_week ? `on duty ${d.duty_7d}h in 7 days over ${lim.duty_week}h` : ''].filter(Boolean).join('; ') }));
  const bad = days.filter((d: any) => d.warn);
  return (
    <div className="stack">
      {bad.length > 0 && (
        <div className={`${s.attention} ${s.attentionBad}`} role="note"><Icon name="warn" size={16} />
          <span><strong>Over the limit</strong> {bad.map((d: any) => `${d.driver} ${formatDate(d.on_day)}: ${d.warn}`).join(' · ')}</span></div>
      )}
      <div className="card stack">
        <div className="page-head"><strong>Driver hours, last 14 days</strong>
          <FormButton label="Log hours" title="Log driver hours" okText="Hours logged" primary onDone={reload}
            fields={[{ key: 'driver_id', label: 'Driver', type: 'select', required: true, options: driverOptions(data) },
              { key: 'vehicle_id', label: 'Vehicle', type: 'select', options: vehicleOptions(data) },
              { key: 'activity', label: 'Status', type: 'select', required: true, options: [{ value: 'driving', label: 'Driving' }, { value: 'on_duty', label: 'On duty, not driving' }, { value: 'rest', label: 'Rest / off duty' }] },
              { key: 'started_at', label: 'From', type: 'datetime-local', required: true }, { key: 'ended_at', label: 'To', type: 'datetime-local', required: true }]}
            initial={{ activity: 'driving' }}
            run={(v) => call('field', 'log_driver_hours', { p_data: { ...v, started_at: isoLocal(v.started_at), ended_at: isoLocal(v.ended_at) } })} />
        </div>
        <ErrorNotice message={error} onRetry={reload} />
        {h && <p className="muted small">Limits: driving {lim.drive_day}h a day and {lim.drive_week}h in 7 days; on duty {lim.duty_day}h a day and {lim.duty_week}h in 7 days. Change them in Fleet settings.</p>}
        {h && <Table search="Search days" rows={days} empty="No hours logged yet." cols={[['driver', 'Driver'], ['on_day', 'Day', (r) => formatDate(r.on_day)],
          ['drive_hours', 'Driving h'], ['duty_hours', 'On duty h'], ['rest_hours', 'Rest h', undefined, true], ['drive_7d', 'Driving 7 days', undefined, true], ['duty_7d', 'On duty 7 days', undefined, true],
          ['warn', 'Check', (r) => (r.warn ? <span className="error">{r.warn}</span> : 'OK')]]} />}
      </div>
      {h && (
        <div className="card stack"><strong>Log entries</strong>
          <Table search="Search entries" rows={h.entries} empty="No entries." cols={[['driver', 'Driver'], ['activity', 'Status'], ['started_at', 'From', (r) => new Date(r.started_at).toLocaleString()],
            ['ended_at', 'To', (r) => new Date(r.ended_at).toLocaleString(), true], ['hours', 'Hours'], ['vehicle', 'Vehicle', undefined, true], ['source', 'Source', undefined, true]]} />
        </div>
      )}
    </div>
  );
}

const currentQuarter = () => { const d = new Date(); return `${d.getFullYear()}-Q${Math.floor(d.getMonth() / 3) + 1}`; };

function Ifta({ data }: { data: any }) {
  const [quarter, setQuarter] = useState(currentQuarter());
  const { data: r, error, reload } = useRpc<any>('field', 'ifta_report', { p_quarter: quarter }, !/^\d{4}-Q[1-4]$/.test(quarter));
  const totalTax = (r?.rows || []).reduce((a: number, x: any) => a + Number(x.tax_due || 0), 0);
  return (
    <div className="stack">
      <div className="card stack">
        <div className="form-grid no-print">
          <label>Quarter<input value={quarter} onChange={(e) => setQuarter(e.target.value.toUpperCase())} placeholder="2026-Q4" /></label>
        </div>
        <div className="form-actions no-print">
          <FormButton label="Log miles by state" title="Miles driven in a jurisdiction" okText="Miles saved" onDone={reload}
            fields={[{ key: 'vehicle_id', label: 'Vehicle', type: 'select', required: true, options: vehicleOptions(data) },
              { key: 'trip_id', label: 'Trip', type: 'select', options: (data.trips || []).map((t: any) => ({ value: t.id, label: t.label })) },
              { key: 'travel_date', label: 'Date', type: 'date', required: true }, { key: 'jurisdiction', label: 'State or province code', required: true, hint: 'For example TX, OK, ON' },
              { key: 'miles', label: 'Miles', type: 'number', required: true }]}
            run={(v) => call('field', 'log_jurisdiction_miles', { p_data: v })} />
          <FormButton label="Log fuel purchase" title="Fuel bought" okText="Fuel saved" onDone={reload}
            fields={[{ key: 'vehicle_id', label: 'Vehicle', type: 'select', required: true, options: vehicleOptions(data) },
              { key: 'fill_date', label: 'Date', type: 'date', required: true }, { key: 'jurisdiction', label: 'State or province code', required: true },
              { key: 'station', label: 'Station' }, { key: 'odometer_km', label: 'Odometer (km)', type: 'number', required: true },
              { key: 'litres', label: 'Litres', type: 'number', required: true }, { key: 'cost', label: 'Cost', type: 'number' },
              { key: 'fuel_type', label: 'Fuel', type: 'select', options: [{ value: 'diesel', label: 'Diesel' }, { value: 'gasoline', label: 'Gasoline' }, { value: 'propane', label: 'Propane' }] }]}
            initial={{ fuel_type: 'diesel' }}
            run={(v) => call('field', 'log_ifta_fuel', { p_data: { ...v, full_tank: true } })} />
          <FormButton label="Set tax rate" title="IFTA tax rate for this quarter" okText="Rate saved" onDone={reload}
            intro={<p className="muted small">Copy the rate per gallon from the IFTA rate matrix for {quarter}.</p>}
            fields={[{ key: 'jurisdiction', label: 'State or province code', required: true }, { key: 'rate', label: 'Rate per gallon', type: 'number', required: true, step: '0.0001' }]}
            run={(v) => call('field', 'save_ifta_rate', { p_quarter: quarter, p_jurisdiction: v.jurisdiction, p_rate: Number(v.rate) })} />
          <button onClick={() => window.print()}>Print report</button>
        </div>
        <ErrorNotice message={error} onRetry={reload} />
        {r && (
          <>
            <h2>IFTA return {r.quarter}</h2>
            <p className={s.num}>{formatDate(r.from)} to {formatDate(r.to)} · {r.total_miles} miles · {r.total_gallons} gallons · {r.mpg ?? '-'} MPG · Net tax {totalTax >= 0 ? 'due' : 'credit'} {Math.abs(totalTax).toFixed(2)}</p>
            {r.untagged_fuel > 0 && <p className="error small">{r.untagged_fuel} fuel purchases have no jurisdiction and count as untaxed. Log fuel here to tag the state.</p>}
            <Table rows={r.rows} empty="No miles or fuel for this quarter yet." cols={[['jurisdiction', 'Jurisdiction'], ['miles', 'Miles'], ['taxable_gallons', 'Taxable gal'],
              ['paid_gallons', 'Tax-paid gal'], ['net_gallons', 'Net gal'], ['rate', 'Rate', (x) => (x.rate == null ? <span className="error">Set rate</span> : x.rate)],
              ['tax_due', 'Tax due / (credit)', (x) => (x.tax_due == null ? '-' : Number(x.tax_due) < 0 ? `(${Math.abs(x.tax_due).toFixed(2)})` : Number(x.tax_due).toFixed(2))]]} />
          </>
        )}
      </div>
      {r && (
        <div className="card stack no-print"><strong>Miles and fuel this quarter</strong>
          <Table search="Search miles" rows={r.miles} empty="No miles logged." cols={[['travel_date', 'Date', (x) => formatDate(x.travel_date)], ['vehicle', 'Vehicle'], ['jurisdiction', 'State'], ['miles', 'Miles']]} />
          <Table search="Search fuel" rows={r.fuel} empty="No fuel logged." cols={[['fill_date', 'Date', (x) => formatDate(x.fill_date)], ['vehicle', 'Vehicle'], ['jurisdiction', 'State', (x) => x.jurisdiction || 'Not set'],
            ['gallons', 'Gallons'], ['cost', 'Cost', (x) => money(x.cost), true], ['station', 'Station', undefined, true]]} />
        </div>
      )}
    </div>
  );
}
