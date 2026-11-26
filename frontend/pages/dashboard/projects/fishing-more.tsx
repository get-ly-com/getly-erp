import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { useRouter } from 'next/router';
import EmptyState from '@/components/EmptyState';
import Segmented from '@/components/ui/Segmented';
import { CompareBars } from '@/components/ui/DataViz';
import ps from '@/styles/projects.module.css';
import { CsvPicker, FeedLinks } from '@/components/IndFeeds';
import Modal from '@/components/Modal';
import ProjectsNav from '@/components/ProjectsNav';
import { LoadState, when } from '@/components/SectorKit';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc, rpcMaybe } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Fishing, the rest: quotas by species, catch certificates and lot tracing, fish market sale sheets,
// vessel tracking and paying crew shares through the payroll run.
export default function FishingMore() {
  return <AppShell><FishingMoreApp /></AppShell>;
}

type View = 'quotas' | 'trace' | 'market' | 'tracking' | 'payroll';
const num = (v: any) => Number(v || 0);
const kg = (v: any) => `${num(v).toLocaleString(undefined, { maximumFractionDigits: 2 })} kg`;

function FishingMoreApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const router = useRouter();
  const [view, setViewState] = useState<View>('quotas');
  useEffect(() => {
    const q = router.query.view;
    if (typeof q === 'string' && ['quotas', 'trace', 'market', 'tracking', 'payroll'].includes(q)) setViewState(q as View);
  }, [router.query.view]);
  const setView = (next: View) => {
    setViewState(next);
    router.replace({ pathname: router.pathname, query: next === 'quotas' ? {} : { view: next } }, undefined, { shallow: true });
  };
  const tight = (data?.quotas || []).filter((q: any) => num(q.used_pct) >= 80);
  const silent = (data?.vessels || []).filter((v: any) => !num(v.positions_today));
  const unpaid = (data?.trips || []).filter((t: any) => t.status === 'settled' && t.crew.some((c: any) => !c.payroll_run_id));
  const load = useCallback(async () => {
    try { setData(await rpc('projects', 'fishing_more')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Quotas, certificates and tracking</h1>
          <p className="muted">Keep each species inside its quota, give buyers a catch certificate they can trace back to the boat, load the fish market&rsquo;s sale sheet, follow where your vessels are and pay crew shares with the monthly payroll.</p>
        </div>
        <Link href="/dashboard/projects/fishing" className="button">Vessels and trips</Link>
      </div>
      <LoadState error={error} data={data} reload={load} what="Fishing">
        {data && <>
          {data.vessels.length > 0 && (
            <p className={ps.headline}>
              {data.quotas.length ? `${tight.length} of ${data.quotas.length} quotas are 80% used or more` : 'No quotas set'}; {data.certificates.length} catch certificate{data.certificates.length === 1 ? '' : 's'} issued.
            </p>
          )}
          {(tight.length > 0 || unpaid.length > 0) && (
            <p className={`${ps.callout} ${tight.some((q: any) => num(q.used_pct) >= 100) ? ps.calloutDanger : ''}`} role="status">
              <b>Needs attention:</b>{' '}
              {[
                ...tight.map((q: any) => `${q.species}${q.vessel ? ` (${q.vessel})` : ''} at ${num(q.used_pct)}% of quota`),
                ...(unpaid.length ? [`${unpaid.length} settled trip${unpaid.length === 1 ? ' has' : 's have'} crew not on a pay run`] : [])
              ].join('; ')}.
            </p>
          )}
          <Segmented label="Fishing tools" value={view} onChange={setView}
            options={[
              { value: 'quotas', label: `Quotas ${data.quotas.length}` },
              { value: 'trace', label: 'Certificates' },
              { value: 'market', label: 'Market import' },
              { value: 'tracking', label: silent.length ? `Tracking · ${silent.length} silent` : 'Tracking' },
              { value: 'payroll', label: 'Crew payroll' }
            ]} />
          {data.vessels.length === 0 ? <div className="card"><EmptyState icon="projects" title="Add a vessel first" line="Quotas, certificates and tracking all hang off your vessels and trips." action={{ label: 'Go to vessels and trips', href: '/dashboard/projects/fishing' }} /></div> : <>
            {view === 'quotas' && <Quotas data={data} onDone={load} />}
            {view === 'trace' && <Trace data={data} onDone={load} />}
            {view === 'market' && <Market data={data} onDone={load} />}
            {view === 'tracking' && <Tracking data={data} onDone={load} />}
            {view === 'payroll' && <CrewPayroll data={data} onDone={load} />}
          </>}
        </>}
      </LoadState>
    </div>
  );
}

// ---------- Quotas ----------
function Quotas({ data, onDone }: { data: any; onDone: () => void }) {
  const [edit, setEdit] = useState<any>(null);
  const { busy, run } = useSubmit();
  const remove = (id: string) => run(async () => {
    if (!(await confirmDialog('Remove this quota? Catch already logged stays, but it no longer counts against a limit.'))) return;
    try { await rpc('projects', 'fish_quota_remove', { p_id: id }); toast.success('Quota removed'); onDone(); } catch (err: any) { toast.error(err.message); }
  });
  return (
    <div className="stack">
      {data.can_manage && <div style={{ display: 'flex', justifyContent: 'flex-end' }}><button type="button" className="primary" onClick={() => setEdit({ period_start: `${new Date().getFullYear()}-01-01`, period_end: `${new Date().getFullYear()}-12-31` })}>Add a quota</button></div>}
      {data.quotas.length === 0 ? <div className="card"><EmptyState compact icon="projects" title="No quotas yet" line="Enter each species' allowance for the season, for one boat or the whole fleet. Every catch you log counts against it."
        action={data.can_manage ? { label: 'Add a quota', onClick: () => setEdit({ period_start: `${new Date().getFullYear()}-01-01`, period_end: `${new Date().getFullYear()}-12-31` }) } : undefined} /></div> : (
        <>
        <div className="card">
          <CompareBars rows={data.quotas.slice(0, 8).map((q: any) => ({ label: `${q.species} · ${q.vessel || 'Fleet'}`, pct: num(q.used_pct), tone: num(q.used_pct) >= 100 ? 'danger' : num(q.used_pct) >= 80 ? 'warn' : 'good' }))}
            note="Share of each quota already caught. The table below has the weights." />
        </div>
        <div className="card table-wrap">
          <table><thead><tr><th scope="col">Species</th><th scope="col" className={ps.hideSm}>Vessel</th><th scope="col" className={ps.hideSm}>Period</th><th scope="col" className={`num ${ps.hideSm}`}>Quota</th><th scope="col" className={`num ${ps.hideSm}`}>Caught</th><th scope="col" className="num">Left</th><th scope="col">Used</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{data.quotas.map((q: any) => {
              const pct = num(q.used_pct);
              return (
                <tr key={q.id}><td><strong>{q.species}</strong>{q.reference && <div className="muted small">{q.reference}</div>}</td><td className={ps.hideSm}>{q.vessel || 'Whole fleet'}</td>
                  <td className={ps.hideSm}>{formatDate(q.period_start)} to {formatDate(q.period_end)}</td><td className={`num ${ps.hideSm}`}>{kg(q.quota_kg)}</td><td className={`num ${ps.hideSm}`}>{kg(q.used_kg)}</td>
                  <td className="num">{kg(q.left_kg)}</td>
                  <td><span className={`badge ${pct >= 100 ? 'danger' : pct >= 80 ? 'warning' : 'success'}`}>{pct}%{pct >= 100 ? ' · over' : pct >= 80 ? ' · near' : ''}</span></td>
                  <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}>{data.can_manage && <><button type="button" className="link" onClick={() => setEdit(q)} aria-label={`Edit ${q.species} quota`}>Edit</button>{' '}<button type="button" className="link" disabled={busy} onClick={() => remove(q.id)} aria-label={`Remove ${q.species} quota`}>Remove</button></>}</td></tr>
              );
            })}</tbody></table>
        </div>
        </>
      )}
      {edit && <QuotaForm row={edit} vessels={data.vessels} onClose={() => setEdit(null)} onSaved={onDone} />}
    </div>
  );
}

function QuotaForm({ row, vessels, onClose, onSaved }: { row: any; vessels: any[]; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ species: row.species || '', vessel_id: row.vessel_id || '', period_start: row.period_start || '', period_end: row.period_end || '', quota_kg: row.quota_kg ? String(row.quota_kg) : '', reference: row.reference || '' });
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setF({ ...f, [k]: e.target.value });
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try { await rpc('projects', 'fish_quota_save', { p_data: f, p_id: row.id || null }); toast.success('Quota saved'); onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
  }); };
  return (
    <Modal title={row.id ? 'Edit quota' : 'Add a quota'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <label className="field"><span>Species</span><input required value={f.species} onChange={set('species')} placeholder="Spell it the way you log the catch" /></label>
        <label className="field"><span>Vessel</span><select value={f.vessel_id} onChange={set('vessel_id')}><option value="">Whole fleet</option>{vessels.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}</select></label>
        <div className="grid two"><label className="field"><span>From</span><input type="date" required value={f.period_start} onChange={set('period_start')} /></label><label className="field"><span>To</span><input type="date" required value={f.period_end} onChange={set('period_end')} /></label></div>
        <label className="field"><span>Quota (kg)</span><input type="number" min="0" step="0.01" required value={f.quota_kg} onChange={set('quota_kg')} /></label>
        <label className="field"><span>Licence or permit number (optional)</span><input value={f.reference} onChange={set('reference')} /></label>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Savingâ€¦' : 'Save'}</button></div>
      </form>
    </Modal>
  );
}

// ---------- Certificates and tracing ----------
function Trace({ data, onDone }: { data: any; onDone: () => void }) {
  const trips = data.trips.filter((t: any) => t.catch.length > 0);
  const [tripId, setTripId] = useState(trips[0]?.id || '');
  const [line, setLine] = useState<any>(null);
  const [issue, setIssue] = useState(false);
  const [lot, setLot] = useState('');
  const [found, setFound] = useState<any>(null);
  const [cert, setCert] = useState<any>(null);
  const trip = trips.find((t: any) => t.id === tripId);
  const lookUp = async (e: FormEvent) => {
    e.preventDefault();
    try { setFound(await rpc('projects', 'fish_trace', { p_lot: lot })); } catch (err: any) { setFound(null); toast.error(err.message); }
  };
  const openCert = async (id: string) => { try { setCert(await rpcMaybe('projects', 'fish_certificate_get', { p_id: id })); } catch (err: any) { toast.error(err.message); } };
  return (
    <div className="stack">
      <form className="card" style={{ display: 'flex', gap: 8, alignItems: 'flex-end', flexWrap: 'wrap' }} onSubmit={lookUp}>
        <label className="field" style={{ flex: 1, minWidth: 200 }}><span>Trace a lot</span><input value={lot} onChange={(e) => setLot(e.target.value)} placeholder="Lot code from a box or certificate" /></label>
        <button type="submit">Trace</button>
      </form>
      {found && (
        <div className="card" aria-live="polite">
          <strong>Lot {found.lot_code}: {found.species}, {kg(found.weight_kg)}</strong>
          <p>Caught by <strong>{found.vessel}</strong>{found.registration && ` (${found.registration})`} on the trip of {formatDate(found.departed_on)} to {found.returned_on ? formatDate(found.returned_on) : 'now'}{found.landing_port && `, landed at ${found.landing_port}`}.</p>
          <p className="muted">Area: {found.catch_area || 'not recorded'} · Gear: {found.gear || 'not recorded'} · Buyer: {found.buyer || 'not recorded'} · {found.track.length} tracked positions on this trip</p>
          {found.certificates.length > 0 && <p>Certificates: {found.certificates.map((c: any) => <button type="button" key={c.id} className="link" onClick={() => openCert(c.id)}>No. {c.number} to {c.buyer} </button>)}</p>}
        </div>
      )}
      {trips.length === 0 ? <div className="card"><EmptyState compact icon="projects" title="No catch logged yet" line="Log catch on a trip, then give each line its lot, catch area and gear here." /></div> : (
        <div className="card stack">
          <div style={{ display: 'flex', gap: 8, alignItems: 'flex-end', flexWrap: 'wrap' }}>
            <label className="field" style={{ flex: 1, minWidth: 200 }}><span>Trip</span>
              <select value={tripId} onChange={(e) => setTripId(e.target.value)}>{trips.map((t: any) => <option key={t.id} value={t.id}>{t.vessel}, {formatDate(t.departed_on)}</option>)}</select></label>
            <button type="button" className="primary" disabled={!trip || trip.status === 'at_sea'} onClick={() => setIssue(true)}>Issue a catch certificate</button>
          </div>
          {trip?.status === 'at_sea' && <p className="muted small">Enter the landing date on the trip before issuing a certificate.</p>}
          {trip && (
            <div className="table-wrap"><table><thead><tr><th scope="col">Species</th><th scope="col" className="num">Weight</th><th scope="col">Lot</th><th scope="col" className={ps.hideSm}>Catch area</th><th scope="col" className={ps.hideSm}>Gear</th><th scope="col" className={ps.hideSm}>Buyer</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{trip.catch.map((c: any) => (
                <tr key={c.id}><td>{c.species}</td><td className="num">{kg(c.weight_kg)}</td><td>{c.lot_code || <span className="muted">none yet</span>}</td>
                  <td className={ps.hideSm}>{c.catch_area || '—'}</td><td className={ps.hideSm}>{c.gear || '—'}</td><td className={ps.hideSm}>{c.buyer || '—'}</td>
                  <td className="num"><button type="button" className="link" onClick={() => setLine(c)} aria-label={`Edit trace for ${c.species}`}>Edit</button></td></tr>
              ))}</tbody></table></div>
          )}
        </div>
      )}
      {data.certificates.length > 0 && (
        <div className="card table-wrap"><table><thead><tr><th scope="col">No.</th><th scope="col">Buyer</th><th scope="col" className={ps.hideSm}>Vessel</th><th scope="col" className={ps.hideSm}>Trip</th><th scope="col" className={`num ${ps.hideSm}`}>Weight</th><th scope="col" className={ps.hideSm}>Issued</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>{data.certificates.map((c: any) => (
            <tr key={c.id}><td>{c.number}</td><td>{c.buyer}</td><td className={ps.hideSm}>{c.vessel}</td><td className={ps.hideSm}>{formatDate(c.departed_on)}</td><td className={`num ${ps.hideSm}`}>{kg(c.total_kg)}</td><td className={ps.hideSm}>{formatDate(c.issued_on)}</td>
              <td className="num"><button type="button" className="link" onClick={() => openCert(c.id)} aria-label={`View and print certificate ${c.number}`}>View and print</button></td></tr>
          ))}</tbody></table></div>
      )}
      {line && <TraceForm line={line} onClose={() => setLine(null)} onSaved={onDone} />}
      {issue && trip && <IssueCert trip={trip} onClose={() => setIssue(false)} onIssued={(c) => { onDone(); setCert(c); }} />}
      {cert && <Certificate cert={cert} onClose={() => setCert(null)} />}
    </div>
  );
}

function TraceForm({ line, onClose, onSaved }: { line: any; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ lot_code: line.lot_code || '', catch_area: line.catch_area || '', gear: line.gear || '', buyer: line.buyer || '' });
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setF({ ...f, [k]: e.target.value });
  return (
    <Modal title={`${line.species}, ${kg(line.weight_kg)}`} onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
        try { await rpc('projects', 'fish_catch_trace', { p_catch: line.id, p_data: f }); toast.success('Saved'); onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
      }); }}>
        <label className="field"><span>Lot code</span><input value={f.lot_code} onChange={set('lot_code')} placeholder="Leave empty and one is made for you" /></label>
        <label className="field"><span>Catch area</span><input value={f.catch_area} onChange={set('catch_area')} placeholder="e.g. FAO 51 or your fishing zone" /></label>
        <label className="field"><span>Fishing gear</span><input value={f.gear} onChange={set('gear')} placeholder="e.g. Longline, gillnet, trawl" /></label>
        <label className="field"><span>Buyer</span><input value={f.buyer} onChange={set('buyer')} /></label>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Savingâ€¦' : 'Save'}</button></div>
      </form>
    </Modal>
  );
}

function IssueCert({ trip, onClose, onIssued }: { trip: any; onClose: () => void; onIssued: (c: any) => void }) {
  const [buyer, setBuyer] = useState('');
  const [notes, setNotes] = useState('');
  const [picked, setPicked] = useState<string[]>(trip.catch.map((c: any) => c.id));
  const { busy, run } = useSubmit();
  return (
    <Modal title="Issue a catch certificate" onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); run(async () => {
        try { const c = await rpc('projects', 'fish_certificate_issue', { p_trip: trip.id, p_catch: picked, p_buyer: buyer, p_notes: notes }); toast.success(`Certificate ${c.number} issued`); onClose(); onIssued(c); } catch (err: any) { toast.error(err.message); }
      }); }}>
        <label className="field"><span>Issued to (buyer)</span><input required value={buyer} onChange={(e) => setBuyer(e.target.value)} /></label>
        <div className="field"><span>Catch on this certificate</span>
          {trip.catch.map((c: any) => (
            <label key={c.id} style={{ display: 'flex', gap: 8 }}><input type="checkbox" checked={picked.includes(c.id)} onChange={(e) => setPicked(e.target.checked ? [...picked, c.id] : picked.filter((x) => x !== c.id))} />{c.species}, {kg(c.weight_kg)}{c.lot_code && ` (lot ${c.lot_code})`}</label>
          ))}
        </div>
        <label className="field"><span>Notes (optional)</span><textarea value={notes} onChange={(e) => setNotes(e.target.value)} /></label>
        <p className="muted small">Lines without a lot code get one now, so every box can be traced.</p>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || picked.length === 0} aria-busy={busy || undefined}>{busy ? 'Issuing…' : 'Issue'}</button></div>
      </form>
    </Modal>
  );
}

function Certificate({ cert, onClose }: { cert: any; onClose: () => void }) {
  return (
    <Modal title={`Catch certificate No. ${cert.number}`} onClose={onClose}>
      <div className="stack print-area">
        <div><strong>{cert.company}</strong><div className="muted">Catch certificate No. {cert.number}, issued {formatDate(cert.issued_on)}</div></div>
        <p>Issued to <strong>{cert.buyer}</strong>. Caught by <strong>{cert.vessel}</strong>{cert.registration && `, registration ${cert.registration}`}{cert.home_port && `, home port ${cert.home_port}`}. Trip {formatDate(cert.departed_on)} to {cert.returned_on ? formatDate(cert.returned_on) : '—'}{cert.landing_port && `, landed at ${cert.landing_port}`}.</p>
        <div className="table-wrap"><table><thead><tr><th scope="col">Lot</th><th scope="col">Species</th><th scope="col" className="num">Weight</th><th scope="col">Catch area</th><th scope="col">Gear</th></tr></thead>
          <tbody>{cert.lines.map((l: any) => <tr key={l.catch_id}><td>{l.lot_code}</td><td>{l.species}</td><td className="num">{kg(l.weight_kg)}</td><td>{l.catch_area || '—'}</td><td>{l.gear || '—'}</td></tr>)}</tbody>
          <tfoot><tr><td colSpan={2}><strong>Total</strong></td><td className="num"><strong>{kg(cert.total_kg)}</strong></td><td colSpan={2} /></tr></tfoot></table></div>
        {cert.notes && <p>{cert.notes}</p>}
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}><button type="button" onClick={() => window.print()}>Print</button><button className="primary" onClick={onClose}>Done</button></div>
      </div>
    </Modal>
  );
}

// ---------- Fish market import ----------
function Market({ data, onDone }: { data: any; onDone: () => void }) {
  const open = data.trips.filter((t: any) => t.status !== 'settled');
  const [f, setF] = useState({ trip: open[0]?.id || '', market: '', sale_date: today(), replace: true, invoice: false });
  const [rows, setRows] = useState<Record<string, string>[]>([]);
  const [file, setFile] = useState('');
  const { busy, run } = useSubmit();
  const totalKg = rows.reduce((n, r) => n + num(r.weight_kg || r.weight || r.kg), 0);
  const normal = rows.map((r) => ({ species: r.species || r.fish, weight_kg: r.weight_kg || r.weight || r.kg, price_per_kg: r.price_per_kg || r.price, amount: r.amount || r.value, buyer: r.buyer, lot: r.lot || r.lot_code }));
  const submit = () => run(async () => {
    try {
      const r: any = await rpc('projects', 'fish_auction_import', { p_trip: f.trip, p_market: f.market, p_sale_date: f.sale_date, p_rows: normal, p_replace: f.replace, p_invoice: f.invoice });
      toast.success(`${r.rows} lines loaded, ${money(r.value)}${r.invoices.length ? `, ${r.invoices.length} invoices raised` : ''}`);
      setRows([]); setFile(''); onDone();
    } catch (err: any) { toast.error(err.message); }
  });
  return (
    <div className="stack">
      {open.length === 0 ? <div className="card"><EmptyState compact icon="projects" title="No open trips" line="The sale sheet is loaded onto a trip that is not settled yet." /></div> : (
        <div className="card stack">
          <p className="muted">Upload the sale sheet from the auction or fish market. Each row becomes a catch line on the trip at the price it sold for.</p>
          <div className="grid two">
            <label className="field"><span>Trip</span><select value={f.trip} onChange={(e) => setF({ ...f, trip: e.target.value })}>{open.map((t: any) => <option key={t.id} value={t.id}>{t.vessel}, {formatDate(t.departed_on)}</option>)}</select></label>
            <label className="field"><span>Market</span><input value={f.market} onChange={(e) => setF({ ...f, market: e.target.value })} placeholder="e.g. Harbour fish auction" /></label>
            <label className="field"><span>Sale date</span><input type="date" value={f.sale_date} onChange={(e) => setF({ ...f, sale_date: e.target.value })} /></label>
            <CsvPicker label="Sale sheet (CSV)" columns="species, weight_kg, price_per_kg or amount, buyer, lot" onRows={(r, name) => { setRows(r); setFile(name); }} />
          </div>
          <label style={{ display: 'flex', gap: 8 }}><input type="checkbox" checked={f.replace} onChange={(e) => setF({ ...f, replace: e.target.checked })} />Replace the catch already logged on this trip (the sale sheet becomes the record)</label>
          {data.can_manage && <label style={{ display: 'flex', gap: 8 }}><input type="checkbox" checked={f.invoice} onChange={(e) => setF({ ...f, invoice: e.target.checked })} />Raise one invoice per buyer</label>}
          {rows.length > 0 && <>
            <p><strong>{file}</strong>: {rows.length} rows, {kg(totalKg)}</p>
            <div className="table-wrap"><table><thead><tr><th scope="col">Species</th><th scope="col" className="num">kg</th><th scope="col" className="num">Price/kg</th><th scope="col" className="num">Amount</th><th scope="col">Buyer</th><th scope="col">Lot</th></tr></thead>
              <tbody>{normal.slice(0, 50).map((r, i) => <tr key={i}><td>{r.species}</td><td className="num">{r.weight_kg}</td><td className="num">{r.price_per_kg}</td><td className="num">{r.amount}</td><td>{r.buyer}</td><td>{r.lot}</td></tr>)}</tbody></table></div>
            <div style={{ display: 'flex', justifyContent: 'flex-end' }}><button className="primary" disabled={busy || !f.trip} onClick={submit}>Load {rows.length} lines</button></div>
          </>}
        </div>
      )}
      {data.imports.length > 0 && (
        <div className="card table-wrap"><table><thead><tr><th scope="col">Loaded</th><th scope="col">Market</th><th scope="col">Sale date</th><th scope="col" className="num">Lines</th><th scope="col" className="num">Weight</th><th scope="col" className="num">Value</th><th scope="col">Invoices</th></tr></thead>
          <tbody>{data.imports.map((i: any) => <tr key={i.id}><td>{when(i.created_at)}</td><td>{i.market || '—'}</td><td>{formatDate(i.sale_date)}</td><td className="num">{i.rows_count}</td><td className="num">{kg(i.total_kg)}</td><td className="num">{money(i.total_value)}</td><td>{i.invoices.map((x: any) => x.invoice_number).join(', ') || '—'}</td></tr>)}</tbody></table></div>
      )}
    </div>
  );
}

// ---------- Vessel tracking ----------
function Tracking({ data, onDone }: { data: any; onDone: () => void }) {
  const [f, setF] = useState({ vessel: data.vessels[0]?.id || '', at: '', lat: '', lon: '', speed_kn: '' });
  const { busy, run } = useSubmit();
  const add = (rowsIn: any[]) => run(async () => {
    try { const n = await rpc('projects', 'fish_vms_import', { p_rows: rowsIn }); toast.success(`${n} positions added`); onDone(); } catch (err: any) { toast.error(err.message); }
  });
  return (
    <div className="stack">
      <div className="card table-wrap"><table><thead><tr><th scope="col">Vessel</th><th scope="col">Last position</th><th scope="col" className={ps.hideSm}>When</th><th scope="col" className={`num ${ps.hideSm}`}>Speed</th><th scope="col" className={ps.hideSm}>From</th><th scope="col" className="num">Today</th></tr></thead>
        <tbody>{data.vessels.map((v: any) => (
          <tr key={v.id}><td><strong>{v.name}</strong>{v.registration && <div className="muted small">{v.registration}</div>}</td>
            <td>{v.last ? <a href={`https://www.openstreetmap.org/?mlat=${v.last.lat}&mlon=${v.last.lon}#map=8/${v.last.lat}/${v.last.lon}`} target="_blank" rel="noreferrer" aria-label={`${v.name} on the map (opens a new tab)`}>{num(v.last.lat).toFixed(4)}, {num(v.last.lon).toFixed(4)}</a> : <span className="muted">No position yet</span>}</td>
            <td className={ps.hideSm}>{v.last ? when(v.last.at) : '—'}</td><td className={`num ${ps.hideSm}`}>{v.last?.speed_kn != null ? `${v.last.speed_kn} kn` : '—'}</td>
            <td className={ps.hideSm}>{v.last ? ({ manual: 'By hand', csv: 'File', feed: 'Tracker' } as any)[v.last.source] : '—'}</td><td className="num">{v.positions_today}{!num(v.positions_today) && <span className="muted"> · none</span>}</td></tr>
        ))}</tbody></table></div>
      <div className="card stack">
        <strong>Add a position by hand</strong>
        <form className="grid two" onSubmit={(e) => { e.preventDefault(); add([{ vessel_id: f.vessel, at: f.at ? new Date(f.at).toISOString() : '', lat: f.lat, lon: f.lon, speed_kn: f.speed_kn }]); }}>
          <label className="field"><span>Vessel</span><select value={f.vessel} onChange={(e) => setF({ ...f, vessel: e.target.value })}>{data.vessels.map((v: any) => <option key={v.id} value={v.id}>{v.name}</option>)}</select></label>
          <label className="field"><span>When</span><input type="datetime-local" value={f.at} onChange={(e) => setF({ ...f, at: e.target.value })} /></label>
          <label className="field"><span>Latitude</span><input required type="number" step="any" value={f.lat} onChange={(e) => setF({ ...f, lat: e.target.value })} /></label>
          <label className="field"><span>Longitude</span><input required type="number" step="any" value={f.lon} onChange={(e) => setF({ ...f, lon: e.target.value })} /></label>
          <label className="field"><span>Speed (knots)</span><input type="number" step="any" value={f.speed_kn} onChange={(e) => setF({ ...f, speed_kn: e.target.value })} /></label>
          <div style={{ display: 'flex', alignItems: 'flex-end', justifyContent: 'flex-end' }}><button disabled={busy} aria-busy={busy || undefined}>{busy ? 'Adding…' : 'Add position'}</button></div>
        </form>
        <CsvPicker label="Or upload a tracker export (CSV)" columns="vessel (registration or name), at, lat, lon, speed_kn, course" onRows={(r) => r.length && add(r)} />
      </div>
      <FeedLinks feed="vms" canManage={data.can_manage} />
    </div>
  );
}

// ---------- Crew payroll ----------
function CrewPayroll({ data, onDone }: { data: any; onDone: () => void }) {
  const settled = data.trips.filter((t: any) => t.status === 'settled' && t.crew.length > 0);
  const [run_, setRun] = useState(data.pay_runs[0]?.id || '');
  const { busy, run } = useSubmit();
  if (!data.can_payroll) return <div className="card"><EmptyState compact icon="hr" title="Payroll access needed" line="Only people who run payroll can put crew shares on a pay run." /></div>;
  const link = (crew: string, emp: string) => run(async () => {
    try { await rpc('projects', 'fish_crew_link', { p_crew: crew, p_employee: emp || null }); onDone(); } catch (err: any) { toast.error(err.message); }
  });
  const send = (trip: string) => run(async () => {
    try {
      const r: any = await rpc('projects', 'fish_trip_to_payroll', { p_trip: trip, p_run: run_ });
      toast.success(`${r.added} crew added to the pay run, ${money(r.total)}${r.skipped.length ? `. Left out: ${r.skipped.map((s: any) => `${s.name} (${s.why})`).join(', ')}` : ''}`);
      onDone();
    } catch (err: any) { toast.error(err.message); }
  });
  return (
    <div className="stack">
      <div className="card stack">
        <p className="muted">Settling a trip books the crew pool as wages owed. Put it on a draft pay run and each crew member&rsquo;s share is added to their pay, with tax and deductions worked out by the payroll as usual. Crew must be employees in that pay run.</p>
        {data.pay_runs.length === 0 ? <p>There is no draft pay run. <Link href="/dashboard/hr/payroll">Start one in Payroll</Link>, then come back.</p> : (
          <label className="field"><span>Draft pay run</span><select value={run_} onChange={(e) => setRun(e.target.value)}>{data.pay_runs.map((r: any) => <option key={r.id} value={r.id}>Run {r.run_number}: {formatDate(r.period_start)} to {formatDate(r.period_end)}</option>)}</select></label>
        )}
      </div>
      {settled.length === 0 ? <div className="card"><EmptyState compact icon="projects" title="No settled trips with crew" line="Settle a trip on the Vessels and trips page first." /></div> : settled.map((t: any) => (
        <div className="card stack" key={t.id}>
          <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
            <strong>{t.vessel}, {formatDate(t.departed_on)} · {money(t.per_share)} per share</strong>
            <button type="button" disabled={busy || !run_ || t.crew.every((c: any) => c.payroll_run_id)} aria-busy={busy || undefined} onClick={() => send(t.id)}>{t.crew.every((c: any) => c.payroll_run_id) ? 'All on a pay run' : 'Add shares to pay run'}</button>
          </div>
          <div className="table-wrap"><table><thead><tr><th scope="col">Crew</th><th scope="col" className="num">Shares</th><th scope="col" className="num">Amount</th><th scope="col">Employee</th><th scope="col">Payroll</th></tr></thead>
            <tbody>{t.crew.map((c: any) => (
              <tr key={c.id}><td>{c.name}</td><td className="num">{num(c.shares)}</td><td className="num">{money(num(t.per_share) * num(c.shares))}</td>
                <td>{c.payroll_run_id ? data.employees.find((e: any) => e.id === c.employee_id)?.name || 'Linked' : (
                  <select aria-label={`Employee for ${c.name}`} value={c.employee_id || ''} disabled={busy} onChange={(e) => link(c.id, e.target.value)}><option value="">Not linked</option>{data.employees.map((e: any) => <option key={e.id} value={e.id}>{e.name}</option>)}</select>)}</td>
                <td>{c.payroll_run_id ? <span className="badge success">On pay run, {money(c.payroll_amount)}</span> : <span className="muted">Not yet</span>}</td></tr>
            ))}</tbody></table></div>
        </div>
      ))}
    </div>
  );
}
