import { useEffect, useState } from 'react';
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

export default function FleetTools() {
  return <AppShell><FleetToolsApp /></AppShell>;
}

const TABS = [
  { key: 'routes', label: 'Multi-drop routes' },
  { key: 'loads', label: 'Loads and trailers' },
  { key: 'fuel', label: 'Fuel cards' },
  { key: 'trackers', label: 'Trackers' },
  { key: 'tacho', label: 'Tachograph' }
];

function FleetToolsApp() {
  const [tab, setTab] = useState('routes');
  const { data, error, reload } = useRpc<any>('field', 'fleet_tools');
  const problems = (data?.tacho || []).filter((r: any) => r.problem);
  const todayIso = new Date().toISOString().slice(0, 10);
  const inspections = (data?.trailers || []).filter((r: any) => r.next_inspection && String(r.next_inspection) < todayIso);
  const tabs = TABS.map((x) => ({
    ...x,
    count: !data ? undefined : x.key === 'routes' ? data.trips?.length : x.key === 'loads' ? data.trailers?.length : x.key === 'fuel' ? data.fuel_imports?.length : x.key === 'trackers' ? data.readings?.length : data.tacho?.length,
    flag: (x.key === 'tacho' && problems.length > 0) || (x.key === 'loads' && inspections.length > 0)
  }));
  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head"><div><h1>Fleet tools</h1><p className="muted">Plan multi-drop routes, load trailers, import fuel card statements, and bring in tracker and tachograph data.</p></div></div>
      {data && (problems.length > 0 || inspections.length > 0) && (
        <div className={`${s.attention} ${s.attentionBad}`} role="note" aria-label="Needs attention">
          <Icon name="warn" size={16} />
          <span>
            <strong>Needs attention</strong>
            {[problems.length ? `${problems.length} tachograph ${problems.length === 1 ? 'day breaks' : 'days break'} your driving limits` : '',
              inspections.length ? `${inspections.map((r: any) => r.code).join(', ')} ${inspections.length === 1 ? 'is' : 'are'} past the trailer inspection date` : ''].filter(Boolean).join(' · ')}
          </span>
          {problems.length > 0 && tab !== 'tacho' && <button type="button" className="small" onClick={() => setTab('tacho')}>See tachograph</button>}
          {inspections.length > 0 && tab !== 'loads' && <button type="button" className="small" onClick={() => setTab('loads')}>See trailers</button>}
        </div>
      )}
      <Tabs tabs={tabs} value={tab} onChange={setTab} label="Fleet tools" />
      <ErrorNotice message={error} onRetry={reload} />
      {!data && !error && <SkeletonTable rows={4} columns={4} />}
      {data && tab === 'routes' && <Routes data={data} reload={reload} />}
      {data && tab === 'loads' && <Loads data={data} reload={reload} />}
      {data && tab === 'fuel' && <Fuel data={data} reload={reload} />}
      {data && tab === 'trackers' && <Trackers data={data} reload={reload} />}
      {data && tab === 'tacho' && <Tacho data={data} reload={reload} />}
    </div>
  );
}

const tripOptions = (data: any) => (data.trips || []).map((t: any) => ({ value: t.id, label: t.label }));

function TripPicker({ data, value, onChange }: { data: any; value: string; onChange: (v: string) => void }) {
  return (
    <label>Trip
      <select value={value} onChange={(e) => onChange(e.target.value)}>
        <option value="">Choose a planned trip</option>
        {tripOptions(data).map((o: any) => <option key={o.value} value={o.value}>{o.label}</option>)}
      </select>
    </label>
  );
}

function Routes({ data, reload }: { data: any; reload: () => void }) {
  const [trip, setTrip] = useState('');
  const [route, setRoute] = useState<any>(null);
  const [text, setText] = useState('');
  const { busy, run } = useSubmit();
  const [loadError, setLoadError] = useState('');
  const load = async (id: string) => {
    setTrip(id); setRoute(null); setLoadError('');
    if (!id) return;
    try {
      const r = await call('field', 'trip_route', { p_trip: id });
      setRoute(r);
      setText((r.stops || []).map((st: any) => [st.label, st.address || '', st.lat ?? '', st.lng ?? ''].join('; ')).join('\n'));
    } catch (err: any) { setLoadError(err.message); }
  };
  const save = () => run(async () => {
    try {
      const stops = text.split('\n').map((l) => l.trim()).filter(Boolean).map((l, i) => {
        const [label, address, lat, lng] = l.split(';').map((x) => x.trim());
        return { label, address, lat, lng, is_depot: i === 0 };
      });
      setRoute(await call('field', 'save_trip_stops', { p_trip: trip, p_stops: stops }));
      toast.success('Stops saved');
    } catch (err: any) { toast.error('Could not save the stops', { detail: err.message }); }
  });
  const optimise = () => run(async () => {
    try {
      const r = await call('field', 'optimise_trip_route', { p_trip: trip });
      setRoute(r);
      toast.success(r.km_saved > 0 ? `New order saves about ${r.km_saved} km` : 'This order is already the shortest we found');
    } catch (err: any) { toast.error('Could not order the route', { detail: err.message }); }
  });
  useEffect(() => { if (!trip && data.trips?.[0]) load(data.trips[0].id); /* eslint-disable-next-line react-hooks/exhaustive-deps */ }, [data]);
  return (
    <div className="stack">
      <div className="card stack">
        <TripPicker data={data} value={trip} onChange={load} />
        <label>Stops, one per line: name; address; latitude; longitude. The first line is where the truck starts.
          <textarea rows={6} value={text} onChange={(e) => setText(e.target.value)} placeholder={'Depot; Unit 4 Park Road; 51.5072; -0.1276\nShop A; High Street; 51.52; -0.10'} />
        </label>
        <ErrorNotice message={loadError} onRetry={() => load(trip)} />
        {!data.trips?.length && <p className="muted small">No planned trips yet. Add one on the Fleet page first.</p>}
        <div className="form-actions">
          <button className="primary" disabled={!trip || busy} aria-busy={busy} onClick={save}>{busy ? 'Working…' : 'Save stops'}</button>
          <button disabled={!trip || busy} onClick={optimise}>Find the shortest order</button>
        </div>
        <p className="muted small">Distances are straight lines between the map positions, so real road distances are longer. Copy positions from any map app.</p>
      </div>
      {route && (
        <div className="card stack">
          <strong className={s.num} role="status" aria-live="polite">Route: about {route.km} km · {(route.stops || []).filter((st: any) => st.done_at).length} of {(route.stops || []).length} stops delivered</strong>
          <Table search="Search stops" rows={route.stops} empty="No stops yet." cols={[['seq', 'Order'], ['label', 'Stop'], ['address', 'Address', undefined, true], ['done_at', 'Delivered']]}
            actions={(st) => <ConfirmButton label={st.done_at ? 'Undo' : 'Delivered'} okText="Updated" run={() => call('field', 'stop_done', { p_stop: st.id, p_done: !st.done_at })} onDone={() => load(trip)} />} />
        </div>
      )}
    </div>
  );
}

function Loads({ data, reload }: { data: any; reload: () => void }) {
  const [trip, setTrip] = useState('');
  const [check, setCheck] = useState<any>(null);
  const [trailer, setTrailer] = useState('');
  const [text, setText] = useState('');
  const { busy, run } = useSubmit();
  const trailers = (data.trailers || []).map((t: any) => ({ value: t.id, label: `${t.code}${t.max_payload_kg ? ` (${t.max_payload_kg} kg)` : ''}` }));
  const vehicles = data.vehicles || [];
  const [loadError, setLoadError] = useState('');
  const load = async (id: string) => {
    setTrip(id); setCheck(null); setLoadError('');
    if (!id) return;
    let r: any;
    try { r = await call('field', 'load_check', { p_trip: id }); } catch (err: any) { setLoadError(err.message); return; }
    setCheck(r);
    setTrailer(data.trips.find((t: any) => t.id === id)?.trailer ? data.trailers.find((x: any) => x.code === data.trips.find((t: any) => t.id === id).trailer)?.id || '' : '');
    setText((r.items || []).map((i: any) => [i.description, i.weight_kg, i.volume_m3, i.pallets].join('; ')).join('\n'));
  };
  const save = () => run(async () => {
    try {
      const items = text.split('\n').map((l) => l.trim()).filter(Boolean).map((l) => {
        const [description, weight_kg, volume_m3, pallets] = l.split(';').map((x) => x.trim());
        return { description, weight_kg, volume_m3, pallets };
      });
      const r = await call('field', 'plan_load', { p_trip: trip, p_trailer: trailer || null, p_items: items });
      setCheck(r); reload();
      if (r.fits) toast.success('The load fits'); else toast.error('The load is over a limit', { detail: r.warnings.join('; ') });
    } catch (err: any) { toast.error('Could not save the load', { detail: err.message }); }
  });
  return (
    <div className="stack">
      <div className="card stack">
        <div className="form-grid">
          <TripPicker data={data} value={trip} onChange={load} />
          <label>Trailer
            <select value={trailer} onChange={(e) => setTrailer(e.target.value)}>
              <option value="">No trailer (truck only)</option>
              {trailers.map((o: any) => <option key={o.value} value={o.value}>{o.label}</option>)}
            </select>
          </label>
        </div>
        <label>What goes on, one item per line: description; weight kg; volume m3; pallets
          <textarea rows={5} value={text} onChange={(e) => setText(e.target.value)} placeholder={'Cement bags; 800; 1.2; 2\nTiles; 400; 0.6; 1'} />
        </label>
        <ErrorNotice message={loadError} onRetry={() => load(trip)} />
        <div className="form-actions"><button className="primary" disabled={!trip || busy} aria-busy={busy} onClick={save}>{busy ? 'Checking…' : 'Save and check the load'}</button></div>
        {check && (
          <p className={check.fits ? 'muted' : 'error'} role="status" aria-live="polite">
            <strong>{check.fits ? 'Fits: ' : 'Over a limit: '}</strong>
            {check.weight_kg} kg{check.weight_pct != null ? ` (${check.weight_pct}% of the limit)` : ''}, {check.volume_m3} m3, {check.pallets} pallets.
            {check.fits ? ' It fits.' : ` ${check.warnings.join('; ')}.`}
          </p>
        )}
      </div>
      <div className="card stack">
        <div className="page-head"><strong>Trailers</strong>
          <FormButton label="Add a trailer" title="Add a trailer" okText="Trailer saved" onDone={reload}
            fields={[{ key: 'code', label: 'Trailer number', required: true },
              { key: 'kind', label: 'Type', type: 'select', required: true, options: ['box', 'curtain', 'flatbed', 'reefer', 'tanker', 'container', 'other'].map((v) => ({ value: v, label: v[0].toUpperCase() + v.slice(1) })) },
              { key: 'max_payload_kg', label: 'Most it can carry (kg)', type: 'number' }, { key: 'max_volume_m3', label: 'Space (m3)', type: 'number' },
              { key: 'max_pallets', label: 'Pallets', type: 'number' }, { key: 'location', label: 'Where it is now' }, { key: 'next_inspection', label: 'Next inspection', type: 'date' }]}
            initial={{ kind: 'box' }} run={(v) => call('field', 'save_trailer', { p_id: null, p_data: v })} />
        </div>
        <Table search="Search trailers" rows={data.trailers} empty="No trailers yet." cols={[['code', 'Trailer'], ['kind', 'Type', undefined, true], ['status', 'Status'], ['truck', 'Hooked to'], ['location', 'Where', undefined, true],
          ['max_payload_kg', 'Max kg', undefined, true], ['next_inspection', 'Next inspection', undefined, true]]}
          actions={(t) => (
            <FormButton label="Move" title={`Move trailer ${t.code}`} okText="Saved" onDone={reload}
              fields={[{ key: 'event', label: 'What happened', type: 'select', required: true, options: [{ value: 'hooked', label: 'Hooked to a truck' }, { value: 'dropped', label: 'Dropped off' }, { value: 'moved', label: 'Moved' }, { value: 'repair', label: 'Sent for repair' }, { value: 'back', label: 'Back in service' }] },
                { key: 'vehicle_id', label: 'Truck', type: 'select', options: vehicles }, { key: 'trip_id', label: 'For trip', type: 'select', options: tripOptions(data) }, { key: 'location', label: 'Where' }]}
              run={(v) => call('field', 'move_trailer', { p_trailer: t.id, p_event: v.event, p_vehicle: v.vehicle_id || null, p_location: v.location, p_trip: v.trip_id || null })} />
          )} />
      </div>
    </div>
  );
}

function Fuel({ data, reload }: { data: any; reload: () => void }) {
  const [post, setPost] = useState(true);
  const [acct, setAcct] = useState(data.fuel_account_id || '');
  const { busy, run } = useSubmit();
  const saveAcct = () => run(async () => {
    try { await call('field', 'save_fuel_account', { p_account: acct || null }); toast.success('Fuel account saved'); reload(); } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });
  return (
    <div className="stack">
      <div className="card stack">
        <strong>Where fuel goes in the books</strong>
        <div className="form-grid">
          <label>Expense account for fuel
            <select value={acct} disabled={!data.can_manage} onChange={(e) => setAcct(e.target.value)}>
              <option value="">General Expenses (default)</option>
              {data.expense_accounts.map((a: any) => <option key={a.value} value={a.value}>{a.label}</option>)}
            </select>
          </label>
        </div>
        {data.can_manage && <div className="form-actions"><button disabled={busy} onClick={saveAcct}>Save</button></div>}
      </div>
      <label style={{ flexDirection: 'row', gap: 8, alignItems: 'center' }}><input type="checkbox" checked={post} onChange={(e) => setPost(e.target.checked)} /> Also record each fill-up as a paid expense</label>
      <CsvImport label="Import a fuel card statement" onDone={reload}
        hint="A CSV from your fuel card company with columns for date, registration, litres and amount. Odometer, station and card number are used when there. Lines already imported are skipped."
        aliases={{ date: ['transaction date', 'trans date', 'fill date'], registration: ['reg', 'vehicle', 'plate', 'vehicle registration'], litres: ['liters', 'quantity', 'volume'],
          amount: ['cost', 'total', 'gross', 'value'], odometer_km: ['odometer', 'mileage', 'km'], station: ['site', 'location', 'merchant'], card: ['card number', 'card no'] }}
        send={(rows) => call('field', 'import_fuel_card', { p_rows: rows, p_post: post, p_account: acct || null })} />
      <div className="card"><strong>Imported fill-ups</strong>
        <Table search="Search fuel lines" rows={data.fuel_imports} empty="Nothing imported yet." cols={[['fill_date', 'Date', undefined, true], ['registration', 'Vehicle'], ['litres', 'Litres', undefined, true], ['cost', 'Cost'], ['card_ref', 'Card', undefined, true], ['station', 'Station', undefined, true], ['in_books', 'In the books']]} />
      </div>
    </div>
  );
}

function Trackers({ data, reload }: { data: any; reload: () => void }) {
  const [key, setKey] = useState('');
  const url = `${process.env.NEXT_PUBLIC_SUPABASE_URL}/rest/v1/rpc/telematics_push`;
  return (
    <div className="stack">
      <div className="card stack">
        <strong>Send readings from your tracker platform</strong>
        <p className="muted small">Ask your tracker company to send readings to this address (POST, header <code>Content-Profile: field</code> and <code>apikey</code> set to the public key, body <code>{'{"p_key": "your key", "p_rows": [{"registration": "AB12 CDE", "read_at": "2026-11-14T08:00:00Z", "odometer_km": 120345, "lat": 51.5, "lng": -0.12}]}'}</code>). Odometers update the vehicle automatically.</p>
        <code className="small">{url}</code>
        {data.can_manage && (
          <ConfirmButton label={data.has_feed_key ? 'Show a new key (the old one stops working)' : 'Make a key'} okText="Key ready"
            confirm={data.has_feed_key ? 'Make a new key? The tracker platform will need the new one.' : undefined}
            run={() => call('field', 'fleet_feed_token', { p_new: data.has_feed_key })} onDone={(k) => { setKey(k); reload(); }} />
        )}
        {key && <p>Your key: <code>{key}</code>. Copy it now; it is not shown again in full.</p>}
      </div>
      <CsvImport label="Or import a tracker export" onDone={reload} hint="A CSV with registration, time, and odometer and/or position."
        aliases={{ registration: ['reg', 'vehicle', 'plate'], read_at: ['time', 'timestamp', 'date time', 'datetime'], odometer_km: ['odometer', 'mileage', 'km'],
          lat: ['latitude'], lng: ['longitude', 'lon'], speed_kmh: ['speed'], engine_hours: ['engine hours'], driving_minutes: ['driving minutes'] }}
        send={(rows) => call('field', 'import_telematics', { p_rows: rows })} />
      <div className="card"><strong>Latest readings</strong>
        <Table search="Search readings" rows={data.readings} empty="No readings yet." cols={[['read_at', 'Time'], ['registration', 'Vehicle'], ['odometer_km', 'Odometer'], ['speed_kmh', 'Speed', undefined, true], ['lat', 'Lat', undefined, true], ['lng', 'Lng', undefined, true], ['source', 'From', undefined, true]]} />
      </div>
    </div>
  );
}

function Tacho({ data, reload }: { data: any; reload: () => void }) {
  return (
    <div className="stack">
      <CsvImport label="Import tachograph activity" onDone={reload}
        hint="Export driver activities as CSV from your tachograph analysis software: driver name (as in Get-ly), registration, activity (drive, work, available, rest), start and end time."
        aliases={{ driver: ['driver name', 'name'], registration: ['reg', 'vehicle', 'plate'], activity: ['activity type', 'type'], start: ['start time', 'from', 'begin'], end: ['end time', 'to', 'finish'] }}
        send={(rows) => call('field', 'import_tacho', { p_rows: rows })} />
      <div className="card"><strong>Last 4 weeks, checked against your driving limits</strong>
        <Table search="Search tachograph days" rows={data.tacho} empty="No tachograph data yet." cols={[['on_day', 'Day', undefined, true], ['driver', 'Driver'], ['drive_hours', 'Driving'], ['work_hours', 'Other work', undefined, true], ['rest_hours', 'Rest', undefined, true], ['problem', 'Problem']]} />
      </div>
    </div>
  );
}
