import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { partnerPost } from '@/lib/partnerApi';
import { cur, day, errorText } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';

// "Search flights" / "Search hotels" on a trip, through the company's Duffel account.
// Each fare is checked against the travel policy; booking one outside it needs a reason.

type Offer = {
  id: string; airline: string; total: number; currency: string; cabin: string; expires_at: string | null; can_hold: boolean; in_policy: boolean;
  flags: { code: string; reason: string }[];
  slices: { from: string; to: string; departs: string; arrives: string; stops: number; flights: string[] }[];
};
type Stay = { id: string; name: string; rating: number | null; address: string; total: number; nightly: number; currency: string; over_cap: boolean };
type Booking = { id: string; kind: string; order_type: string; mode: string; booking_ref: string | null; carrier: string | null; summary: string | null;
  amount: number; currency: string; out_of_policy: boolean; reason: string | null; documents: { type: string; unique_identifier: string }[]; pay_by: string | null; created_at: string };
type Info = { connector: { mode: string; stays_enabled: boolean; is_active: boolean; has_secret: boolean } | null; bookings: Booking[] };

const iata = (city: string) => (/^[A-Za-z]{3}$/.test(city.trim()) ? city.trim().toUpperCase() : '');
const time = (iso: string) => (iso ? new Date(iso).toLocaleString([], { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }) : '');

export default function TripBookingPanel({ trip, traveller, canBook, onBooked }: { trip: any; traveller: string; canBook: boolean; onBooked: () => void }) {
  const [info, setInfo] = useState<Info | null>(null);
  const [panel, setPanel] = useState<'flights' | 'hotels' | null>(null);
  const load = useCallback(() => {
    rpc<Info>('revenue', 'trip_partner_bookings', { p_trip: trip.id }).then(setInfo).catch(() => setInfo({ connector: null, bookings: [] }));
  }, [trip.id]);
  useEffect(() => { load(); }, [load]);
  if (!info) return null;

  const on = !!info.connector?.is_active && !!info.connector?.has_secret;
  const bookable = canBook && ['approved', 'booked'].includes(trip.status);

  return (
    <section className="card">
      <div className="page-head" style={{ marginBottom: 0 }}>
        <h3>Book with Duffel {on && info.connector?.mode === 'test' && <span className="badge pending">Test mode</span>}</h3>
        {on && bookable && (
          <div className="row-actions">
            {trip.travel_mode === 'flight' && <button className="small" onClick={() => setPanel('flights')}>Search flights</button>}
            {trip.nights > 0 && <button className="small" onClick={() => setPanel('hotels')}>Search hotels</button>}
          </div>
        )}
      </div>
      {!on && <p className="muted small">Flight booking isn’t connected. An owner or admin can connect a Duffel account in <Link href="/dashboard/travel/booking">Booking partner</Link>.</p>}
      {on && !bookable && info.bookings.length === 0 && <p className="muted small">Search and book flights here once the trip is approved.</p>}
      {info.bookings.length > 0 && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Booking</th><th>Details</th><th className="num">Price</th><th>Policy</th></tr></thead>
            <tbody>
              {info.bookings.map((b) => (
                <tr key={b.id}>
                  <td><strong>{b.booking_ref || 'Pending'}</strong> <span className="muted small">{b.carrier}{b.mode === 'test' ? ' (test)' : ''}</span>
                    {b.order_type === 'hold' && <div className="small">Held{b.pay_by ? `, pay in Duffel by ${time(b.pay_by)}` : ''}</div>}</td>
                  <td className="wrap">{b.summary}{b.documents.length > 0 && <div className="muted small">Tickets: {b.documents.map((d) => d.unique_identifier).join(', ')}</div>}</td>
                  <td className="num">{cur(b.amount, b.currency)}</td>
                  <td>{b.out_of_policy ? <span className="small"><span className="badge rejected">Outside policy</span> {b.reason}</span> : <span className="badge approved">In policy</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
          <p className="muted small">Paid from the company’s Duffel balance, so no expense claim is needed for these. Compare with the estimate under “Travel there and back”.</p>
        </div>
      )}
      {panel === 'flights' && <FlightSearch trip={trip} traveller={traveller} onClose={() => setPanel(null)} onBooked={() => { setPanel(null); load(); onBooked(); }} />}
      {panel === 'hotels' && <HotelSearch trip={trip} staysOn={!!info.connector?.stays_enabled} onClose={() => setPanel(null)} />}
    </section>
  );
}

function FlightSearch({ trip, traveller, onClose, onBooked }: { trip: any; traveller: string; onClose: () => void; onBooked: () => void }) {
  const [q, setQ] = useState({ origin: iata(trip.origin_city), destination: iata(trip.destination_city), depart: trip.depart_date, back: trip.return_date, cabin: trip.flight_class || 'economy', oneWay: false });
  const [offers, setOffers] = useState<Offer[] | null>(null);
  const [pick, setPick] = useState<Offer | null>(null);
  const { busy, run } = useSubmit();

  const search = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const out = await partnerPost<{ offers: Offer[] }>('/api/travel/duffel', {
          action: 'flights', trip: trip.id, origin: q.origin, destination: q.destination, depart: q.depart, return: q.oneWay ? null : q.back, cabin: q.cabin
        });
        setOffers(out.offers);
      } catch (err) { toast.error('The search didn’t work', { detail: errorText(err) }); }
    });
  };

  if (pick) return <BookFlight trip={trip} offer={pick} traveller={traveller} onBack={() => setPick(null)} onClose={onClose} onBooked={onBooked} />;

  return (
    <Modal title="Search flights" onClose={onClose}>
      <form onSubmit={search}>
        <div className="form-grid">
          <label>From (airport code)<input required maxLength={3} placeholder="LHR" value={q.origin} onChange={(e) => setQ({ ...q, origin: e.target.value.toUpperCase() })} /></label>
          <label>To (airport code)<input required maxLength={3} placeholder="JFK" value={q.destination} onChange={(e) => setQ({ ...q, destination: e.target.value.toUpperCase() })} /></label>
          <label>Depart<input required type="date" value={q.depart} onChange={(e) => setQ({ ...q, depart: e.target.value })} /></label>
          <label>Return<input type="date" disabled={q.oneWay} value={q.back} onChange={(e) => setQ({ ...q, back: e.target.value })} /></label>
          <label>Cabin
            <select value={q.cabin} onChange={(e) => setQ({ ...q, cabin: e.target.value })}>
              <option value="economy">Economy</option><option value="premium_economy">Premium economy</option><option value="business">Business</option><option value="first">First</option>
            </select>
          </label>
          <label className="check"><input type="checkbox" checked={q.oneWay} onChange={(e) => setQ({ ...q, oneWay: e.target.checked })} /> One way</label>
        </div>
        <p className="muted small">Searching for {traveller}, from {trip.origin_city} to {trip.destination_city}. The approved estimate for travel is {cur(trip.est_transport, trip.currency)}.</p>
        <div className="form-actions"><button type="button" onClick={onClose}>Close</button><button className="primary" disabled={busy}>{busy ? 'Searching…' : 'Search'}</button></div>
      </form>
      {offers && (offers.length === 0 ? <p className="muted">No flights found. Try other dates or airports.</p> : (
        <div className="table-wrap" style={{ marginTop: 'var(--s-3)' }}>
          <table>
            <thead><tr><th>Flights</th><th className="num">Price</th><th>Policy</th><th /></tr></thead>
            <tbody>
              {offers.map((o) => (
                <tr key={o.id}>
                  <td className="wrap"><strong>{o.airline}</strong> <span className="muted small">{o.cabin.replace('_', ' ')}</span>
                    {o.slices.map((s, i) => <div key={i} className="small">{s.from} {time(s.departs)} → {s.to} {time(s.arrives)} · {s.stops === 0 ? 'direct' : `${s.stops} stop`} <span className="muted">{s.flights.join(' ')}</span></div>)}</td>
                  <td className="num">{cur(o.total, o.currency)}</td>
                  <td>{o.in_policy ? <span className="badge approved">In policy</span> : <span className="small"><span className="badge rejected">Outside</span> {o.flags.map((f) => f.reason).join('. ')}</span>}</td>
                  <td><button className="small" onClick={() => setPick(o)}>Choose</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ))}
    </Modal>
  );
}

function BookFlight({ trip, offer, traveller, onBack, onClose, onBooked }: { trip: any; offer: Offer; traveller: string; onBack: () => void; onClose: () => void; onBooked: () => void }) {
  const [first, ...rest] = traveller.split(' ');
  const [p, setP] = useState({ title: 'mr', given_name: first || '', family_name: rest.join(' '), gender: 'm', born_on: '', email: '', phone_number: '' });
  const [reason, setReason] = useState('');
  const [type, setType] = useState<'instant' | 'hold'>('instant');
  const { busy, run } = useSubmit();

  const book = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const out = await partnerPost<{ booking: Booking }>('/api/travel/duffel', { action: 'book', trip: trip.id, offer: offer.id, type, reason, passenger: p });
        toast.success(type === 'hold' ? 'Fare held' : 'Flight booked', { detail: out.booking.booking_ref ? `Reference ${out.booking.booking_ref}` : undefined });
        onBooked();
      } catch (err) { toast.error('The booking didn’t go through', { detail: errorText(err) }); }
    });
  };

  return (
    <Modal title="Book this flight" onClose={onClose}>
      <form onSubmit={book}>
        <p><strong>{offer.airline}</strong>, {cur(offer.total, offer.currency)}{offer.expires_at ? <span className="muted small"> · price held until {time(offer.expires_at)}</span> : null}</p>
        {!offer.in_policy && <p className="notice">{offer.flags.map((f) => f.reason).join('. ')}.</p>}
        <p className="muted small">Traveller details exactly as on the passport. They go to the airline through Duffel and aren’t saved in Get-ly.</p>
        <div className="form-grid">
          <label>Title
            <select value={p.title} onChange={(e) => setP({ ...p, title: e.target.value })}>
              <option value="mr">Mr</option><option value="ms">Ms</option><option value="mrs">Mrs</option><option value="miss">Miss</option><option value="dr">Dr</option>
            </select>
          </label>
          <label>First name<input required maxLength={60} value={p.given_name} onChange={(e) => setP({ ...p, given_name: e.target.value })} /></label>
          <label>Last name<input required maxLength={60} value={p.family_name} onChange={(e) => setP({ ...p, family_name: e.target.value })} /></label>
          <label>Gender on passport
            <select value={p.gender} onChange={(e) => setP({ ...p, gender: e.target.value })}><option value="m">M</option><option value="f">F</option></select>
          </label>
          <label>Date of birth<input required type="date" value={p.born_on} onChange={(e) => setP({ ...p, born_on: e.target.value })} /></label>
          <label>Email<input type="email" placeholder="From HR if empty" value={p.email} onChange={(e) => setP({ ...p, email: e.target.value })} /></label>
          <label>Phone<input placeholder="+44 7700 900123 (from HR if empty)" value={p.phone_number} onChange={(e) => setP({ ...p, phone_number: e.target.value })} /></label>
          <label>Pay
            <select value={type} onChange={(e) => setType(e.target.value as 'instant' | 'hold')}>
              <option value="instant">Now, from the Duffel balance</option>
              <option value="hold" disabled={!offer.can_hold}>Hold the fare, pay later in Duffel{offer.can_hold ? '' : ' (not offered)'}</option>
            </select>
          </label>
        </div>
        {!offer.in_policy && <label>Why this fare? (needed, the approver sees it)<textarea required minLength={3} maxLength={1000} value={reason} onChange={(e) => setReason(e.target.value)} /></label>}
        <p className="muted small">The fare is checked again before booking. Trip {trip.number ? `#${trip.number} ` : ''}from {day(trip.depart_date)}.</p>
        <div className="form-actions"><button type="button" onClick={onBack}>Back to results</button><button className="primary" disabled={busy}>{busy ? 'Booking…' : type === 'hold' ? 'Hold fare' : `Book for ${cur(offer.total, offer.currency)}`}</button></div>
      </form>
    </Modal>
  );
}

function HotelSearch({ trip, staysOn, onClose }: { trip: any; staysOn: boolean; onClose: () => void }) {
  const [loc, setLoc] = useState({ latitude: '', longitude: '' });
  const [out, setOut] = useState<{ cap: number | null; results: Stay[] } | null>(null);
  const { busy, run } = useSubmit();
  const search = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try { setOut(await partnerPost('/api/travel/duffel', { action: 'hotels', trip: trip.id, ...loc })); }
      catch (err) { toast.error('The search didn’t work', { detail: errorText(err) }); }
    });
  };
  return (
    <Modal title="Search hotels" onClose={onClose}>
      {!staysOn ? (
        <p className="muted">Hotel search is off. Duffel turns on hotels (Stays) for each account on request; once they do, an admin can switch it on in <Link href="/dashboard/travel/booking">Booking partner</Link>.</p>
      ) : (
        <form onSubmit={search}>
          <p className="muted small">{trip.nights} nights in {trip.destination_city}, {day(trip.depart_date)} to {day(trip.return_date)}. Enter where the traveller needs to be (copy the coordinates from a map).</p>
          <div className="form-grid">
            <label>Latitude<input required inputMode="decimal" placeholder="48.8566" value={loc.latitude} onChange={(e) => setLoc({ ...loc, latitude: e.target.value })} /></label>
            <label>Longitude<input required inputMode="decimal" placeholder="2.3522" value={loc.longitude} onChange={(e) => setLoc({ ...loc, longitude: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={onClose}>Close</button><button className="primary" disabled={busy}>{busy ? 'Searching…' : 'Search'}</button></div>
        </form>
      )}
      {out && (
        <div className="table-wrap" style={{ marginTop: 'var(--s-3)' }}>
          {out.cap && <p className="muted small">Hotel cap for this city: {cur(out.cap, trip.currency)} a night.</p>}
          <table>
            <thead><tr><th>Hotel</th><th className="num">A night</th><th className="num">Total</th><th>Policy</th></tr></thead>
            <tbody>
              {out.results.map((h) => (
                <tr key={h.id}>
                  <td className="wrap"><strong>{h.name}</strong>{h.rating ? ` ${h.rating}★` : ''}<div className="muted small">{h.address}</div></td>
                  <td className="num">{cur(h.nightly, h.currency)}</td>
                  <td className="num">{cur(h.total, h.currency)}</td>
                  <td>{h.over_cap ? <span className="badge rejected">Over cap</span> : <span className="badge approved">In policy</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
          <p className="muted small">Booking hotels from Get-ly isn’t built yet. Book in Duffel or your usual site, then add the reference with “Change booking”.</p>
        </div>
      )}
    </Modal>
  );
}
