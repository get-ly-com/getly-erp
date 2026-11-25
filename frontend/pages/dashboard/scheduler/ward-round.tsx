import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import SchedulerNav from '@/components/SchedulerNav';
import { toast } from '@/components/Toast';
import { dateTimeText } from '@/components/ClinicKit';
import { BAND, DOSE_STATE, Dose, News2, iso } from '@/components/HospitalExtra';
import { LoadState, Tabs } from '@/components/SectorKit';
import { money } from '@/lib/api';
import { csvRecords } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import Icon from '@/components/Icon';
import EmptyState from '@/components/EmptyState';
import Segmented from '@/components/ui/Segmented';
import s from '@/styles/scheduler.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// The ward round: today's drug round, early-warning scores, the theatre list, lab results coming in, and how each ward bills.
export default function WardRound() {
  return <AppShell><WardRoundApp /></AppShell>;
}

const call = <T,>(name: string, params: Record<string, unknown> = {}) => rpc<T>('scheduler', `hosp_${name}`, params);
type Tab = 'drugs' | 'warning' | 'theatre' | 'results' | 'billing';

function WardRoundApp() {
  const [tab, setTab] = useState<Tab>('drugs');
  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head"><div><h1>Ward round</h1><p className="muted">Medicines due, patients getting worse, the theatre list and new test results, across every ward.</p></div></div>
      <Tabs panelId="ward-round-panel" label="Ward round" value={tab} onChange={setTab} tabs={[['drugs', 'Drug round'], ['warning', 'Early warning'], ['theatre', 'Theatre list'], ['results', 'Lab and imaging results'], ['billing', 'Ward billing']]} />
      <div role="tabpanel" id="ward-round-panel" aria-labelledby={`ward-round-panel-tab-${tab}`}>
        {(tab === 'drugs' || tab === 'warning') && <Round tab={tab} />}
        {tab === 'theatre' && <Theatre />}
        {tab === 'results' && <Results />}
        {tab === 'billing' && <Billing />}
      </div>
    </div>
  );
}

function Round({ tab }: { tab: 'drugs' | 'warning' }) {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const [show, setShow] = useState<'todo' | 'overdue' | 'all'>('todo');
  const [query, setQuery] = useState('');
  const load = useCallback(() => call('drug_round').then((d) => { setData(d); setError(''); }).catch((e) => setError(e.message)), []);
  useEffect(() => { load(); }, [load]);
  const give = (d: Dose, given: boolean) => run(async () => {
    const note = given ? '' : window.prompt('Why was this dose not given?') || '';
    if (!given && !note) return;
    try { await call('med_give', { p_order: d.order_id, p_due_at: d.due_at, p_given: given, p_note: note }); toast.success(given ? 'Dose recorded' : 'Recorded as not given'); await load(); }
    catch (err: any) { toast.error('Could not record the dose', { detail: err.message }); }
  });
  const doses: Dose[] = data?.doses || [];
  const overdue = doses.filter((d) => d.state === 'overdue');
  const todo = doses.filter((d) => d.state === 'due' || d.state === 'overdue');
  const needle = query.trim().toLowerCase();
  const shownDoses = (show === 'overdue' ? overdue : show === 'todo' ? todo : doses)
    .filter((d) => !needle || `${d.patient} ${d.drug} ${d.bed || ''}`.toLowerCase().includes(needle));
  const warnings = (data?.early_warning || []) as { stay_id: string; patient: string; news2: News2 }[];
  const urgent = warnings.filter((w) => Number(w.news2.score) >= 5);
  const clearFilters = () => { setShow('todo'); setQuery(''); };
  return (
    <LoadState error={error} data={data} reload={load} what="The ward round">
      {data && (overdue.length > 0 || urgent.length > 0) && (
        <section className={`${s.attention} ${s.danger}`} aria-labelledby="round-attention">
          <h2 id="round-attention"><Icon name="warn" size={16} />Needs attention</h2>
          <ul>
            {overdue.length > 0 && <li><span className={s.num}>{overdue.length}</span> {overdue.length === 1 ? 'dose is' : 'doses are'} overdue{tab !== 'drugs' ? ' on the drug round' : ''}.</li>}
            {urgent.length > 0 && <li><span className={s.num}>{urgent.length}</span> {urgent.length === 1 ? 'patient has' : 'patients have'} an early-warning score of 5 or more: {urgent.map((w) => w.patient).join(', ')}.</li>}
          </ul>
        </section>
      )}
      {data && tab === 'drugs' && (
        <section className="card stack">
          <p className="muted small">Doses due from 12 hours ago to 12 hours ahead. A dose more than 30 minutes late shows as overdue.</p>
          {doses.length > 0 && (
            <div className={`${s.searchRow} ${s.phoneTargets}`} role="search">
              <input type="search" aria-label="Search by patient, medicine or bed" placeholder="Search patient, medicine or bed" value={query} onChange={(e) => setQuery(e.target.value)} />
              <Segmented label="Show doses" value={show} onChange={setShow} options={[
                { value: 'todo', label: `To give (${todo.length})` }, { value: 'overdue', label: `Overdue (${overdue.length})` }, { value: 'all', label: `All (${doses.length})` }
              ]} />
              {(needle || show !== 'todo') && <button type="button" className="link" onClick={clearFilters}>Clear filters</button>}
            </div>
          )}
          <p className="sr-only" role="status" aria-live="polite">{shownDoses.length} doses shown, {overdue.length} overdue</p>
          {doses.length === 0 ? <EmptyState compact icon="scheduler" title="No medicines prescribed" line="Prescribe them on each patient's stay page." action={{ label: 'Open the bed board', href: '/dashboard/scheduler/wards' }} /> : shownDoses.length === 0 ? (
            needle || show === 'overdue'
              ? <EmptyState compact icon="search" title="No doses match" action={{ label: 'Clear filters', onClick: clearFilters }} />
              : <EmptyState compact tone="done" icon="scheduler" title="Every dose is given" line="Nothing is due right now." action={{ label: 'Show all doses', onClick: () => setShow('all') }} />
          ) : (
            <div className="table-wrap"><table>
              <thead><tr><th>Due</th><th>Patient</th><th>Medicine</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{shownDoses.map((d: Dose) => (
                <tr key={d.order_id + d.due_at}>
                  <td>{dateTimeText(d.due_at)}</td>
                  <td><Link href={`/dashboard/scheduler/stay?id=${d.stay_id}`}>{d.patient}</Link><div className="muted small">{d.bed || d.stay_number}</div></td>
                  <td className="wrap">{d.drug}, {d.dose}{d.route ? `, ${d.route}` : ''}{d.instructions && <div className="muted small">{d.instructions}</div>}</td>
                  <td><span className={`badge ${DOSE_STATE[d.state].badge}`}>{DOSE_STATE[d.state].label}</span>{d.given_at && <div className="muted small">{dateTimeText(d.given_at)} {d.given_note || ''}</div>}</td>
                  <td>{data.can_write && (d.state === 'due' || d.state === 'overdue') && <div className={`row-actions ${s.phoneTargets}`}>
                    <button className="small" disabled={busy} aria-label={`Given: ${d.drug} for ${d.patient}`} onClick={() => give(d, true)}>Given</button>
                    <button className="ghost small" disabled={busy} aria-label={`Not given: ${d.drug} for ${d.patient}`} onClick={() => give(d, false)}>Not given</button></div>}</td>
                </tr>
              ))}</tbody>
            </table></div>
          )}
        </section>
      )}
      {data && tab === 'warning' && (
        <section className="card stack">
          <p className="muted small">NEWS2 early-warning score from each patient&rsquo;s latest vital signs: 5 or more needs an urgent doctor review, 7 or more an emergency response.</p>
          {data.early_warning.length === 0 && <EmptyState compact icon="scheduler" title="No vital signs yet" line="Chart vitals on each patient's stay page to see their early-warning score." />}
          {data.early_warning.length > 0 && (
            <div className="table-wrap"><table>
              <thead><tr><th>Patient</th><th className="num">Score</th><th className={s.hidePhone}>What to do</th><th>Last checked</th></tr></thead>
              <tbody>{data.early_warning.map((w: { stay_id: string; patient: string; stay_number: string; at: string; hours_since: number; news2: News2 }) => (
                <tr key={w.stay_id}>
                  <td><Link href={`/dashboard/scheduler/stay?id=${w.stay_id}`}>{w.patient}</Link><div className="muted small">{w.stay_number}</div></td>
                  <td className="num"><strong>{w.news2.score}</strong> <span className={`badge ${BAND[w.news2.band].badge}`}>{BAND[w.news2.band].label}</span></td>
                  <td className={`wrap ${s.hidePhone}`}>{w.news2.advice}</td><td>{dateTimeText(w.at)}<div className="muted small">{w.hours_since} hours ago</div></td>
                </tr>
              ))}</tbody>
            </table></div>
          )}
          {data.no_vitals.length > 0 && <p className="muted">No vitals yet for: {data.no_vitals.map((n: any) => n.patient).join(', ')}</p>}
        </section>
      )}
    </LoadState>
  );
}

function Theatre() {
  const [from, setFrom] = useState('');
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<Record<string, string>>({});
  const [room, setRoom] = useState({ name: '', hourly_rate: '' });
  const { busy, run } = useSubmit();
  const load = useCallback(() => call('theatre_list', { p_from: from || null, p_to: null }).then((d) => { setData(d); setError(''); }).catch((e) => setError(e.message)), [from]);
  useEffect(() => { load(); }, [load]);
  const act = (task: () => Promise<unknown>, done: string, fail: string, after?: () => void) => run(async () => {
    try { await task(); toast.success(done); after?.(); await load(); } catch (err: any) { toast.error(fail, { detail: err.message }); }
  });
  return (
    <LoadState error={error} data={data} reload={load} what="The theatre list">
      {data && (
        <>
          <section className="card stack">
            <div className="form-grid"><label>Week from<input type="date" value={from || data.from} onChange={(e) => setFrom(e.target.value)} /></label></div>
            {data.bookings.length === 0 ? <EmptyState compact icon="scheduler" title="No operations booked this week" line={data.can_write && data.theatres.length ? 'Book one below.' : undefined} /> : (
              <div className="table-wrap"><table>
                <thead><tr><th>When</th><th className={s.hidePhone}>Theatre</th><th>Patient</th><th className={s.hidePhone}>Operation</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>{data.bookings.map((b: any) => (
                  <tr key={b.id}>
                    <td>{dateTimeText(b.starts_at)}<div className="muted small">to {dateTimeText(b.ends_at)}</div></td><td className={s.hidePhone}>{b.theatre}</td>
                    <td>{b.patient}{b.stay_number && <div className="muted small">{b.stay_number}</div>}</td>
                    <td className={`wrap ${s.hidePhone}`}>{b.procedure}<div className="muted small">{[b.surgeon, b.anaesthetist].filter(Boolean).join(', ')}</div></td>
                    <td><span className={`badge ${b.status === 'booked' ? 'scheduled' : b.status === 'done' ? 'done' : 'cancelled'}`}>{b.status === 'booked' ? 'Booked' : b.status === 'done' ? 'Done' : 'Cancelled'}</span></td>
                    <td>{data.can_write && b.status === 'booked' && <div className="row-actions">
                      <button className="small" disabled={busy} onClick={() => act(() => call('theatre_status', { p_booking: b.id, p_status: 'done' }), 'Marked done. Theatre time added to the stay.', 'Could not update')}>Done</button>
                      <button className="ghost small" disabled={busy} onClick={async () => (await confirmDialog(`Cancel the operation "${b.procedure}" for ${b.patient}? This cannot be undone.`)) && act(() => call('theatre_status', { p_booking: b.id, p_status: 'cancelled' }), 'Cancelled', 'Could not cancel')}>Cancel</button></div>}</td>
                  </tr>
                ))}</tbody>
              </table></div>
            )}
          </section>
          {data.can_write && data.theatres.length > 0 && (
            <section className="card stack">
              <h2>Book an operation</h2>
              <p className="muted small">A theatre, a surgeon or a patient can&rsquo;t be booked twice at the same time. When it is marked done, the theatre time is charged to the patient&rsquo;s stay at the theatre&rsquo;s hourly rate.</p>
              <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => call('theatre_book', { p_data: { ...form, starts_at: iso(form.starts_at), ends_at: iso(form.ends_at) } }), 'Operation booked', 'Could not book', () => setForm({})); }}>
                <label>Theatre<select required value={form.theatre_id || ''} onChange={(e) => setForm({ ...form, theatre_id: e.target.value })}><option value="">Choose</option>{data.theatres.filter((t: any) => t.is_active).map((t: any) => <option key={t.id} value={t.id}>{t.name}</option>)}</select></label>
                <label>Patient<select required value={form.patient_id || ''} onChange={(e) => setForm({ ...form, patient_id: e.target.value })}><option value="">Choose</option>{data.patients.map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
                <label>Operation<input required value={form.procedure || ''} onChange={(e) => setForm({ ...form, procedure: e.target.value })} /></label>
                <label>Surgeon<input value={form.surgeon || ''} onChange={(e) => setForm({ ...form, surgeon: e.target.value })} /></label>
                <label>Anaesthetist<input value={form.anaesthetist || ''} onChange={(e) => setForm({ ...form, anaesthetist: e.target.value })} /></label>
                <label>Starts<input type="datetime-local" required value={form.starts_at || ''} onChange={(e) => setForm({ ...form, starts_at: e.target.value })} /></label>
                <label>Ends<input type="datetime-local" required value={form.ends_at || ''} onChange={(e) => setForm({ ...form, ends_at: e.target.value })} /></label>
                <div className="actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Booking…' : 'Book'}</button></div>
              </form>
            </section>
          )}
          {data.can_manage && (
            <section className="card stack">
              <h2>Theatres</h2>
              <ul>{data.theatres.map((t: any) => <li key={t.id}>{t.name}, {money(t.hourly_rate, data.currency)} an hour{!t.is_active && ' (closed)'}</li>)}</ul>
              <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => call('theatre_save', { p_data: room }), 'Theatre added', 'Could not add it', () => setRoom({ name: '', hourly_rate: '' })); }}>
                <label>Name<input required value={room.name} onChange={(e) => setRoom({ ...room, name: e.target.value })} placeholder="Theatre 1" /></label>
                <label>Charge an hour<input type="number" min="0" step="0.01" value={room.hourly_rate} onChange={(e) => setRoom({ ...room, hourly_rate: e.target.value })} /></label>
                <div className="actions"><button disabled={busy}>Add theatre</button></div>
              </form>
            </section>
          )}
        </>
      )}
    </LoadState>
  );
}

function Results() {
  const [list, setList] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [text, setText] = useState('');
  const [key, setKey] = useState<{ key: string | null; last_used_at: string | null } | null>(null);
  const { busy, run } = useSubmit();
  const load = useCallback(() => call<any[]>('results_list', { p_stay: null }).then((d) => { setList(d); setError(''); }).catch((e) => setError(e.message)), []);
  useEffect(() => { load(); call<any>('feed_key', { p_rotate: false }).then(setKey).catch(() => setKey(null)); }, [load]);
  const importNow = () => run(async () => {
    try {
      const t = text.trim();
      const payload = t.startsWith('{') || t.startsWith('[') ? JSON.parse(t) : csvRecords(t);
      const r = await call<{ imported: number; skipped: { row: number; reason: string }[] }>('results_import', { p_payload: payload });
      toast.success(`${r.imported} results added`, { detail: r.skipped.length ? `Skipped: ${r.skipped.map((s) => `row ${s.row} (${s.reason})`).join('; ')}` : undefined });
      setText(''); await load();
    } catch (err: any) { toast.error('Could not import', { detail: err.message }); }
  });
  const rotate = () => run(async () => {
    if (key?.key && !(await confirmDialog('Make a new key? Anything using the old key stops working.'))) return;
    try { setKey(await call('feed_key', { p_rotate: true })); toast.success('New key made'); } catch (err: any) { toast.error('Could not make a key', { detail: err.message }); }
  });
  const base = (process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/$/, '');
  return (
    <LoadState error={error} data={list} reload={load} what="Results">
      <section className="card stack">
        <h2>Add results</h2>
        <p className="muted small">Paste a CSV with the columns <code>stay_number, name, value, unit, ref_range, flag, observed_at</code> (or <code>patient_name</code> instead of the stay number), or paste FHIR Observation JSON from the lab system.</p>
        <textarea rows={6} aria-label="Results to import, as CSV or FHIR JSON" value={text} onChange={(e) => setText(e.target.value)} placeholder={'stay_number,name,value,unit,ref_range,flag\nADM-0001,Haemoglobin,11.2,g/dL,13-17,L'} />
        <div className="actions"><button className="primary" disabled={busy || !text.trim()} aria-busy={busy} onClick={importNow}>{busy ? 'Importing…' : 'Import results'}</button></div>
      </section>
      {key && (
        <section className="card stack">
          <h2>Send results in automatically</h2>
          <p className="muted small">A lab system or interface engine can post FHIR Observations (or a Bundle) to this address. Patients are matched by admission number in <code>subject.identifier.value</code>, or by exact name. Keep the key secret.</p>
          {key.key ? <>
            <p><code style={{ wordBreak: 'break-all' }}>POST {base}/rest/v1/rpc/hosp_results_webhook</code></p>
            <p className="small">Body: <code>{'{"p_key": "'}{key.key}{'", "p_payload": { ...FHIR... }}'}</code>, with the header <code>apikey</code> set to the app&rsquo;s public key.</p>
            <p className="muted small">{key.last_used_at ? `Last used ${dateTimeText(key.last_used_at)}` : 'Not used yet'}</p>
          </> : <p className="muted">No key yet.</p>}
          <div className="actions"><button className="ghost" disabled={busy} onClick={rotate}>{key.key ? 'Make a new key' : 'Make a key'}</button></div>
        </section>
      )}
      <section className="card stack">
        <h2>Latest results</h2>
        {(list || []).filter((r: any) => r.flag).length > 0 && <p role="status"><span className="badge overdue">{(list || []).filter((r: any) => r.flag).length} flagged</span> results outside the normal range are marked below.</p>}
        {(list || []).length === 0 ? <EmptyState compact icon="scheduler" title="No results yet" line="Paste results above, or connect the lab feed." /> : (
          <div className="table-wrap"><table>
            <thead><tr><th className={s.hidePhone}>When</th><th>Patient</th><th>Test</th><th>Result</th><th className={s.hidePhone}>Normal range</th><th>Flag</th><th className={s.hidePhone}>From</th></tr></thead>
            <tbody>{(list || []).map((r: any) => (
              <tr key={r.id}><td className={s.hidePhone}>{dateTimeText(r.observed_at)}</td><td>{r.patient}<div className="muted small">{r.stay_number || ''}</div></td><td>{r.name}</td>
                <td className={s.num}>{r.value} {r.unit || ''}</td><td className={s.hidePhone}>{r.ref_range || ''}</td><td>{r.flag && <span className="badge overdue">{r.flag}</span>}</td><td className={`muted ${s.hidePhone}`}>{r.source}</td></tr>
            ))}</tbody>
          </table></div>
        )}
      </section>
    </LoadState>
  );
}

function Billing() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const load = useCallback(() => call('ward_billing_list').then((d) => { setData(d); setError(''); }).catch((e) => setError(e.message)), []);
  useEffect(() => { load(); }, [load]);
  const save = (w: any, billing: string, rate: string) => run(async () => {
    try { await call('ward_billing', { p_ward: w.id, p_billing: billing, p_hourly_rate: rate === '' ? null : Number(rate) }); toast.success('Saved'); await load(); }
    catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });
  return (
    <LoadState error={error} data={data} reload={load} what="Ward billing">
      {data && (
        <section className="card stack">
          <p className="muted small">Bed days are counted in the hospital&rsquo;s time zone: <strong>{data.time_zone}</strong> (change it in Scheduler settings). Wards billed by the hour, like day care or emergency, charge each started hour instead of a day. A change applies to new admissions and transfers.</p>
          <div className="table-wrap"><table>
            <thead><tr><th>Ward</th><th>Charge by</th><th>Rate an hour</th><th /></tr></thead>
            <tbody>{data.wards.map((w: any) => <BillingRow key={w.id} w={w} busy={busy} onSave={save} />)}</tbody>
          </table></div>
        </section>
      )}
    </LoadState>
  );
}

function BillingRow({ w, busy, onSave }: { w: any; busy: boolean; onSave: (w: any, billing: string, rate: string) => void }) {
  const [billing, setBilling] = useState(w.billing);
  const [rate, setRate] = useState(w.hourly_rate === null ? '' : String(w.hourly_rate));
  return (
    <tr>
      <td>{w.name}</td>
      <td><select aria-label={`Charge ${w.name} by`} value={billing} onChange={(e) => setBilling(e.target.value)}><option value="daily">Day</option><option value="hourly">Hour</option></select></td>
      <td><input type="number" aria-label={`Hourly rate for ${w.name}`} min="0" step="0.01" disabled={billing !== 'hourly'} value={rate} onChange={(e) => setRate(e.target.value)} /></td>
      <td><button className="small" disabled={busy} aria-label={`Save billing for ${w.name}`} onClick={() => onSave(w, billing, rate)}>Save</button></td>
    </tr>
  );
}
