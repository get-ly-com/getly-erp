import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import TravelNav from '@/components/TravelNav';
import TripForm, { EstimateBox, type Estimate } from '@/components/TripForm';
import TripBookingPanel from '@/components/TripBookingPanel';
import Icon from '@/components/Icon';
import tv from '@/styles/travel.module.css';
import { queryId } from '@/lib/api';
import { rpc } from '@/lib/db';
import { CLASS_LABEL, TRIP_STATUS, cur, day, errorText, pill } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/revenue.module.css';
import { tripLabel, type TravelData } from '../index';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Trip() {
  return <AppShell><TripApp /></AppShell>;
}

type Claim = { claim_id: string; claim_number: number; expense_date: string; description: string; amount: number; status: string; category?: string; category_name: string | null };
type Detail = {
  trip: any; access: 'manager' | 'traveller' | 'viewer'; is_traveller: boolean;
  employee: { id: string; name: string; job_title: string | null; manager: string | null };
  estimate: Estimate; decided_by: string | null; expenses: Claim[]; candidates: Claim[];
};

const CATEGORIES: Record<string, string> = { transport: 'Travel there and back', hotel: 'Hotel', ground: 'Taxis and local travel', meals: 'Meals (per diem)', other: 'Other' };
const guess = (c: Claim) => {
  const text = `${c.category_name || ''} ${c.description}`.toLowerCase();
  if (/hotel|accommodation|lodg/.test(text)) return 'hotel';
  if (/meal|dinner|lunch|breakfast|food/.test(text)) return 'meals';
  if (/taxi|uber|lyft|bus|parking|metro/.test(text)) return 'ground';
  if (/flight|train|air|rail|mileage|travel/.test(text)) return 'transport';
  return 'other';
};

function TripApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const canEdit = useAccount()?.canEdit !== false;
  const [data, setData] = useState<Detail | null>(null);
  const [employees, setEmployees] = useState<TravelData['employees']>([]);
  const [error, setError] = useState('');
  const [note, setNote] = useState('');
  const [dialog, setDialog] = useState<'edit' | 'book' | 'link' | null>(null);

  const load = useCallback(async () => {
    if (!id) return;
    try {
      setData(await rpc<Detail>('revenue', 'trip_detail', { p_id: id }));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, [id]);
  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    if (dialog === 'edit' && !employees.length) rpc<TravelData>('revenue', 'travel_overview').then((o) => setEmployees(o.employees)).catch(() => undefined);
  }, [dialog]);

  const { busy, run } = useSubmit();
  const act = (action: string, extra: Record<string, unknown>, done: string, detail?: string) => run(async () => {
    try {
      await rpc('revenue', 'trip_action', { p_id: id, p_action: action, p_data: { note, ...extra } });
      toast.success(done, detail ? { detail } : undefined);
      setNote('');
      await load();
      return true;
    } catch (err) { toast.error('That didn’t work', { detail: errorText(err) }); return false; }
  });
  const call = (fn: string, params: Record<string, unknown>, done: string) => run(async () => {
    try {
      await rpc('revenue', fn, { p_trip: id, ...params });
      toast.success(done);
      await load();
    } catch (err) { toast.error('That didn’t work', { detail: errorText(err) }); }
  });

  if (error && !data) return <div className={`stack ${tv.page}`}><TravelNav /><ErrorNotice title="This trip didn’t load" message={error} onRetry={load} /><p><Link href={'/dashboard/travel'}>{'Back to trips'}</Link></p></div>;
  if (!data) return <div className={`stack ${tv.page}`}><TravelNav /><div className="card"><SkeletonText lines={8} /></div></div>;

  const t = data.trip;
  const c = t.currency;
  const [cls, label] = pill(TRIP_STATUS, t.status);
  const doer = canEdit && data.access !== 'viewer';
  const canDecide = canEdit && data.access === 'manager' && t.status === 'submitted';
  const flags: { code: string; reason: string }[] = t.policy_flags || [];

  // Estimate against what was claimed, by category
  const live = data.expenses.filter((e) => !['rejected', 'cancelled', 'void'].includes(e.status));
  const spent = (k: string) => live.filter((e) => e.category === k).reduce((s, e) => s + Number(e.amount), 0);
  const plan: Record<string, number> = {
    transport: Number(t.est_transport), hotel: Number(t.hotel_nightly) * Number(t.nights), ground: Number(t.est_ground), meals: Number(t.per_diem_total), other: Number(t.est_other)
  };
  const totalSpent = live.reduce((s, e) => s + Number(e.amount), 0);
  const flightsUrl = `https://www.google.com/travel/flights?q=${encodeURIComponent(`Flights from ${t.origin_city} to ${t.destination_city} on ${t.depart_date} through ${t.return_date}`)}`;
  const daysToGo = Math.round((new Date(t.depart_date).getTime() - new Date(new Date().toISOString().slice(0, 10)).getTime()) / 864e5);
  const next: { tone: 'warn' | 'bad' | 'ok'; title: string; line: string } =
    canDecide ? { tone: 'warn', title: 'Waiting for your decision', line: flags.length ? `${flags.length} ${flags.length === 1 ? 'thing is' : 'things are'} outside the travel policy. Read the reason given, then approve or say no.` : 'Within the travel policy. Approve so it can be booked.' }
    : t.status === 'submitted' ? { tone: 'warn', title: 'Waiting for approval', line: `${data.employee.manager || 'An owner or admin'} decides next.` }
    : ['draft', 'rejected'].includes(t.status) ? { tone: t.status === 'rejected' ? 'bad' : 'warn', title: t.status === 'rejected' ? 'Not approved, change it and send it again' : 'Not sent yet', line: flags.length ? `${flags.length} policy ${flags.length === 1 ? 'flag' : 'flags'} to explain.` : 'Send it for approval when it is ready.' }
    : t.status === 'approved' && !t.booking_ref ? { tone: daysToGo <= 7 ? 'bad' : 'warn', title: 'Approved, not booked yet', line: daysToGo >= 0 ? `Leaves in ${daysToGo} ${daysToGo === 1 ? 'day' : 'days'}. Book it and add the reference.` : 'The departure date has passed.' }
    : ['booked', 'completed'].includes(t.status) && t.return_date < new Date().toISOString().slice(0, 10) && data.expenses.length === 0 ? { tone: 'warn', title: 'No expense claims linked', line: 'Link the claims to compare what was spent with the estimate.' }
    : live.length && totalSpent > Number(t.est_total) + 0.004 ? { tone: 'bad', title: `${cur(totalSpent - Number(t.est_total), c)} over the estimate`, line: 'See which costs went over below.' }
    : { tone: 'ok', title: t.status === 'cancelled' ? 'Cancelled' : 'Nothing needs doing', line: live.length ? `${cur(totalSpent, c)} claimed against ${cur(t.est_total, c)} estimated.` : 'All on track.' };
  const hotelUrl = `https://www.booking.com/searchresults.html?ss=${encodeURIComponent(t.destination_city)}&checkin=${t.depart_date}&checkout=${t.return_date}&group_adults=1&no_rooms=1`;

  return (
    <div className={`stack ${tv.page}`}>
      <TravelNav />
      <div className="page-head">
        <div>
          <h1>{tripLabel(t.number)} {t.destination_city} <span className={`badge ${cls}`}>{label}</span></h1>
          <p className="muted">{data.employee.name}{data.employee.job_title ? `, ${data.employee.job_title}` : ''} · {t.purpose} · {day(t.depart_date)} to {day(t.return_date)}</p>
        </div>
        {doer && (
          <div className="row-actions">
            {['draft', 'rejected'].includes(t.status) && <>
              <button className="primary" disabled={busy} aria-busy={busy} onClick={() => act('submit', {}, 'Sent for approval', 'The approver gets an alert')}>{busy ? 'Sending…' : 'Send for approval'}</button>
              <button onClick={() => setDialog('edit')}>Edit</button>
            </>}
            {['approved', 'booked'].includes(t.status) && <button className={t.status === 'approved' ? 'primary' : ''} onClick={() => setDialog('book')}>{t.status === 'booked' ? 'Change booking' : 'Add booking'}</button>}
            {['approved', 'booked'].includes(t.status) && <button disabled={busy} onClick={() => act('complete', {}, 'Trip marked done', 'Link the expense claims to compare with the estimate')}>Mark done</button>}
            {!['completed', 'cancelled'].includes(t.status) && <button className="danger" disabled={busy} onClick={async () => { if ((await confirmDialog(`Cancel ${tripLabel(t.number)} to ${t.destination_city}? This can't be undone; make a new request to travel later.`))) act('cancel', {}, 'Trip cancelled'); }}>Cancel trip</button>}
          </div>
        )}
      </div>

      <div className={`${tv.answer} ${next.tone === 'bad' ? tv.answerBad : next.tone === 'warn' ? tv.answerWarn : ''}`} role="status" aria-live="polite" aria-atomic="true">
        <Icon name={next.tone === 'ok' ? 'check' : 'warn'} size={20} />
        <span className={tv.answerText}><strong>{next.title}</strong><span>{next.line}</span></span>
      </div>

      <div className={r.grid}>
        <section className="card">
          <h3 className={r.title}>The trip</h3>
          <dl className={r.facts}>
            <div><dt>From</dt><dd>{t.origin_city}</dd></div>
            <div><dt>To</dt><dd>{t.destination_city}, {t.destination_country}</dd></div>
            <div><dt>Travel</dt><dd>{t.travel_mode === 'flight' ? `${CLASS_LABEL[t.flight_class] || 'Plane'}${t.flight_hours ? `, ${Number(t.flight_hours)} h` : ''}` : t.travel_mode}</dd></div>
            <div><dt>Nights</dt><dd>{t.nights} at {cur(t.hotel_nightly, c)}</dd></div>
            <div><dt>Manager</dt><dd>{data.employee.manager || 'Owners and admins'}</dd></div>
            <div><dt>Booking</dt><dd>{t.booking_ref ? `${t.booked_with ? `${t.booked_with}, ` : ''}${t.booking_ref}` : 'Not booked yet'}</dd></div>
          </dl>
        </section>

        <section className="card">
          <h3 className={r.title}>Policy check <span className="muted small">{t.submitted_at ? `As sent on ${day(t.submitted_at)}` : 'As of today'}</span></h3>
          {t.status === 'draft' ? <EstimateBox est={data.estimate} /> : (
            <ul className={r.flags}>
              {flags.length === 0 && <li className={r.ok}>Within the travel policy.</li>}
              {flags.map((f) => <li key={f.code}>{f.reason}</li>)}
            </ul>
          )}
          {t.justification && <p className={r.sub} style={{ marginTop: 'var(--s-2)' }}><strong>Reason given:</strong> {t.justification}</p>}
          {t.decided_at && <p className={r.sub}>{t.status === 'rejected' ? 'Not approved' : 'Approved'} by {data.decided_by} on {day(t.decided_at)}{t.decision_note ? `: “${t.decision_note}”` : ''}</p>}
          {canDecide && (
            <div className={r.row}>
              <input style={{ flex: 1, minWidth: 200 }} maxLength={1000} aria-label="Note for the traveller (needed to say no)" placeholder="A note (needed to say no)" value={note} onChange={(e) => setNote(e.target.value)} />
              <button className="primary" disabled={busy} aria-busy={busy} onClick={() => act('approve', {}, 'Trip approved', 'The traveller can book it now')}>Approve</button>
              <button className="danger" disabled={busy || !note.trim()} title={note.trim() ? undefined : 'Add a note to say no'} onClick={() => act('reject', {}, 'Sent back to the traveller')}>Say no</button>
            </div>
          )}
        </section>
      </div>

      <TripBookingPanel trip={t} traveller={data.employee.name} canBook={doer} onBooked={load} />

      <section className="card">
        <div className={r.between}>
          <h3 className={r.title}>Estimate and actual spend <span className="muted small">Actuals come from HR expense claims linked to this trip</span></h3>
          {doer && ['approved', 'booked', 'completed'].includes(t.status) && <button className="small" onClick={() => setDialog('link')}>Link expense claims</button>}
        </div>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Cost</th><th className="num">Estimate</th><th className="num">Claimed</th><th className="num">Difference</th></tr></thead>
            <tbody>
              {Object.entries(CATEGORIES).map(([k, name]) => {
                const diff = spent(k) - plan[k];
                return (
                  <tr key={k}>
                    <td>{name}{k === 'meals' && t.per_diem_rate && <div className="muted small">{cur(t.per_diem_rate, c)} a day, travel days at the policy rate</div>}</td>
                    <td className="num">{cur(plan[k], c)}</td>
                    <td className="num">{cur(spent(k), c)}</td>
                    <td className={`num ${diff > 0.004 ? r.bad : diff < -0.004 ? r.good : ''}`}>{live.length ? <>{`${diff > 0 ? '+' : ''}${cur(diff, c)}`}<span className={tv.diffNote}>{diff > 0.004 ? 'over' : diff < -0.004 ? 'under' : 'on estimate'}</span></> : '-'}</td>
                  </tr>
                );
              })}
              <tr>
                <td><strong>Total</strong></td>
                <td className="num"><strong>{cur(t.est_total, c)}</strong></td>
                <td className="num"><strong>{cur(totalSpent, c)}</strong></td>
                <td className={`num ${totalSpent - Number(t.est_total) > 0.004 ? r.bad : r.good}`}>{live.length ? <>{`${totalSpent - Number(t.est_total) > 0 ? '+' : ''}${cur(totalSpent - Number(t.est_total), c)}`}<span className={tv.diffNote}>{totalSpent - Number(t.est_total) > 0.004 ? 'over' : 'within'}</span></> : '-'}</td>
              </tr>
            </tbody>
          </table>
        </div>
        {data.expenses.length > 0 && (
          <div className="table-wrap" style={{ marginTop: 'var(--s-3)' }}>
            <table>
              <thead><tr><th>Claim</th><th className={tv.optCol}>Date</th><th className={tv.optCol}>For</th><th className="num">Amount</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {data.expenses.map((e) => (
                  <tr key={e.claim_id}>
                    <td className="wrap">#{e.claim_number} {e.description}</td>
                    <td className={tv.optCol}>{day(e.expense_date)}</td>
                    <td className={tv.optCol}>{CATEGORIES[e.category || 'other']}</td>
                    <td className="num">{cur(e.amount, c)}</td>
                    <td><span className={`badge ${e.status === 'submitted' ? 'pending' : e.status}`}>{e.status}</span></td>
                    <td>{doer && <button className="small" disabled={busy} aria-label={`Unlink claim ${e.claim_number}`} onClick={async () => { if ((await confirmDialog(`Unlink claim #${e.claim_number} from this trip? The claim itself stays in HR.`))) call('unlink_trip_expense', { p_claim: e.claim_id }, 'Claim unlinked'); }}>Unlink</button>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        <p className="muted small"><Link href="/dashboard/hr/expenses">Expense claims</Link> are made and paid in HR as usual; linking them here only adds them up against the trip.</p>
      </section>

      {dialog === 'edit' && <TripForm employees={employees} row={t} onClose={() => setDialog(null)} onSaved={load} />}
      {dialog === 'book' && (
        <BookDialog trip={t} busy={busy} flightsUrl={flightsUrl} hotelUrl={hotelUrl} onClose={() => setDialog(null)}
          onSave={async (ref, by) => { if (await act('book', { booking_ref: ref, booked_with: by }, 'Booking saved', ref)) setDialog(null); }} />
      )}
      {dialog === 'link' && (
        <LinkDialog candidates={data.candidates} onClose={() => setDialog(null)} onLink={async (picks) => {
          setDialog(null);
          for (const [claim, category] of picks) await rpc('revenue', 'link_trip_expense', { p_trip: id, p_claim: claim, p_category: category }).catch((err) => toast.error('Could not link a claim', { detail: errorText(err) }));
          toast.success(`${picks.length} ${picks.length === 1 ? 'claim' : 'claims'} linked`);
          await load();
        }} />
      )}
    </div>
  );
}

function BookDialog({ trip, busy, flightsUrl, hotelUrl, onClose, onSave }: { trip: any; busy?: boolean; flightsUrl: string; hotelUrl: string; onClose: () => void; onSave: (ref: string, by: string) => void }) {
  const [ref, setRef] = useState(trip.booking_ref || '');
  const [by, setBy] = useState(trip.booked_with || '');
  return (
    <Modal title="Add the booking" onClose={onClose}>
      <form onSubmit={(e) => { e.preventDefault(); onSave(ref, by); }}>
        <p className="muted small">Get-ly doesn’t book travel itself. Book with your usual site or travel agent, then paste the booking reference here so it stays with the trip.</p>
        <div className={r.row} style={{ marginBottom: 'var(--s-3)' }}>
          {trip.travel_mode === 'flight' && <a className="button small" href={flightsUrl} target="_blank" rel="noopener noreferrer">Book on Google Flights</a>}
          {trip.nights > 0 && <a className="button small" href={hotelUrl} target="_blank" rel="noopener noreferrer">Book on Booking.com</a>}
        </div>
        <div className="form-grid">
          <label>Booking reference<input required maxLength={200} value={ref} onChange={(e) => setRef(e.target.value)} placeholder="ABC123" /></label>
          <label>Booked with<input maxLength={100} value={by} onChange={(e) => setBy(e.target.value)} placeholder="Airline, hotel or agent" /></label>
        </div>
        <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save booking'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function LinkDialog({ candidates, onClose, onLink }: { candidates: Claim[]; onClose: () => void; onLink: (picks: [string, string][]) => void }) {
  const [picked, setPicked] = useState<Record<string, string>>({});
  return (
    <Modal title="Link expense claims" onClose={onClose}>
      {candidates.length === 0 ? <p className="muted">No unlinked claims from this traveller within 30 days of the trip. Claims are added under HR, Expenses.</p> : (
        <form onSubmit={(e) => { e.preventDefault(); onLink(Object.entries(picked)); }}>
          <p className="muted small">Claims from this traveller dated from 30 days before to 30 days after the trip.</p>
          <div className="table-wrap">
            <table>
              <thead><tr><th /><th>Claim</th><th>Date</th><th className="num">Amount</th><th>Counts as</th></tr></thead>
              <tbody>
                {candidates.map((cl) => (
                  <tr key={cl.claim_id}>
                    <td><input type="checkbox" aria-label={`Link claim ${cl.claim_number}`} checked={cl.claim_id in picked}
                      onChange={(e) => { const next = { ...picked }; if (e.target.checked) next[cl.claim_id] = guess(cl); else delete next[cl.claim_id]; setPicked(next); }} /></td>
                    <td className="wrap">#{cl.claim_number} {cl.description}<div className="muted small">{cl.category_name}</div></td>
                    <td>{day(cl.expense_date)}</td>
                    <td className="num">{cur(cl.amount)}</td>
                    <td>{cl.claim_id in picked && (
                      <select value={picked[cl.claim_id]} onChange={(e) => setPicked({ ...picked, [cl.claim_id]: e.target.value })}>
                        {Object.entries(CATEGORIES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                      </select>
                    )}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <div className="form-actions"><button className="primary" disabled={!Object.keys(picked).length}>Link {Object.keys(picked).length || ''} {Object.keys(picked).length === 1 ? 'claim' : 'claims'}</button><button type="button" onClick={onClose}>Cancel</button></div>
        </form>
      )}
    </Modal>
  );
}
