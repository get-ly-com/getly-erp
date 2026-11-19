import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useRef, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import styles from '@/styles/core.module.css';

// The driver opens this on their phone and taps Start. The phone sends the bus position every 20 seconds
// while the page stays open, and parents at each stop see when the bus is near and when it has arrived.
type Route = { school: string; route: string; vehicle: string | null; stops: { name: string; located: boolean }[] };

export default function BusTracker() {
  const router = useRouter();
  const key = typeof router.query.key === 'string' ? router.query.key : '';
  const [route, setRoute] = useState<Route | null>(null);
  const [error, setError] = useState('');
  const [on, setOn] = useState(false);
  const [last, setLast] = useState<{ at: Date; alerts: string[] } | null>(null);
  const watch = useRef<number | null>(null);
  const sentAt = useRef(0);

  useEffect(() => {
    if (!key) return;
    getSupabase().rpc('school_bus_route', { p_key: key }).then(({ data, error: e }) => (e ? setError(e.message) : setRoute(data as Route)));
  }, [key]);
  useEffect(() => () => { if (watch.current !== null) navigator.geolocation.clearWatch(watch.current); }, []);

  const start = () => {
    if (!('geolocation' in navigator)) { setError('This phone can’t share its location'); return; }
    setError('');
    watch.current = navigator.geolocation.watchPosition(async (pos) => {
      if (Date.now() - sentAt.current < 20000) return;
      sentAt.current = Date.now();
      const { data, error: e } = await getSupabase().rpc('school_bus_ping', {
        p_key: key, p_lat: pos.coords.latitude, p_lng: pos.coords.longitude, p_speed: pos.coords.speed !== null ? Math.round(pos.coords.speed * 3.6) : null
      });
      if (e) setError(e.message);
      else setLast({ at: new Date(), alerts: ((data as any)?.alerts || []).map((a: any) => `${a.kind === 'arrived' ? 'Arrived at' : 'Near'} ${a.stop}`) });
    }, (err) => setError(err.message || 'Location is blocked. Allow location for this page.'), { enableHighAccuracy: true, maximumAge: 10000 });
    setOn(true);
  };
  const stop = () => { if (watch.current !== null) navigator.geolocation.clearWatch(watch.current); watch.current = null; setOn(false); };

  return (
    <main className={styles.portal}>
      <Head><title>{route ? `${route.route}: bus tracking` : 'Bus tracking'}</title><meta name="robots" content="noindex" /></Head>
      {!route && !error && <p className="muted">Loading…</p>}
      {!route && error && <div className="card"><h1>This link doesn’t work</h1><p className="muted">{error}. Ask the school office for a new link.</p></div>}
      {route && (
        <div className="card stack">
          <p className="muted small">{route.school}</p>
          <h1>{route.route}{route.vehicle ? ` (${route.vehicle})` : ''}</h1>
          <p>Tap Start when the run begins and keep this page open. Tap Stop at the end.</p>
          <div className="actions">{on ? <button className="primary" onClick={stop}>Stop sharing</button> : <button className="primary" onClick={start}>Start</button>}</div>
          {on && <p><span className="badge active">Sharing location</span> {last ? `Last sent ${last.at.toLocaleTimeString()}` : 'Waiting for the first position…'}</p>}
          {last && last.alerts.length > 0 && <p><strong>{last.alerts.join(', ')}</strong></p>}
          {error && <p className="error">{error}</p>}
          <p className="muted small">Stops: {route.stops.map((s) => s.name + (s.located ? '' : ' (no location set)')).join(', ')}</p>
        </div>
      )}
    </main>
  );
}
