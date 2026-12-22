import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import CountCamera, { preloadBarcodeReader } from '@/components/CountCamera';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import { hoursText, timeOf } from '@/components/HrWork';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { isNativeApp } from '@/lib/native';
import { minutesText, placeProblem, tokenFrom } from '@/lib/qrAttendance';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/qrAttendance.module.css';

// Scan in or out: staff scan the changing code on the screen at work (migration 8920). Opened from the menu, or by a phone's own camera,
// which lands here with the code after '#'. The database decides whether it counts and whether it is in or out.
export default function ScanPage() {
  return <AppShell><Scan /></AppShell>;
}

type Me = { linked: boolean; name: string | null; screens: number; needs_location: boolean; since: string | null; hours_today: number };
type Done = { ok: true; status: 'in' | 'out'; name: string; at: string; hours_today: number; device: string; late_min: number };
type Answer = Done | { ok: false; reason: string; message: string };
type Fix = { lat: number; lng: number; accuracy: number; at: number };

const FIX_FRESH_MS = 30000;
const FIX_WAIT_MS = 8000;
const FIRST_FIX_MS = 25000;
const GOOD_ACCURACY_M = 100;

function Scan() {
  const router = useRouter();
  const [me, setMe] = useState<Me | null>(null);
  const [error, setError] = useState('');
  const [camera, setCamera] = useState(false);
  const [done, setDone] = useState<Done | null>(null);
  const [refused, setRefused] = useState('');
  const [place, setPlace] = useState<'off' | 'finding' | 'ready' | 'blocked' | 'lost'>('off');
  const [placeTry, setPlaceTry] = useState(0);
  const fix = useRef<Fix | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setMe(await rpc<Me>('hr', 'qr_me')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); preloadBarcodeReader().catch(() => undefined); }, [load]);

  // Finding a phone takes a few seconds, longer than a code may last, so it starts before the scan. Only when a screen asks for it.
  const needsPlace = Boolean(me?.linked && me.needs_location);
  useEffect(() => {
    if (!needsPlace) return undefined;
    if (!navigator.geolocation) { setPlace('blocked'); return undefined; }
    setPlace('finding');
    const watch = navigator.geolocation.watchPosition(
      (p) => { fix.current = { lat: p.coords.latitude, lng: p.coords.longitude, accuracy: p.coords.accuracy, at: Date.now() }; setPlace('ready'); },
      (e) => { if (e.code === e.PERMISSION_DENIED) setPlace('blocked'); },
      { enableHighAccuracy: true, maximumAge: 10000, timeout: 20000 });
    // Some phones never answer at all: location switched off, or an app version that can't ask for it
    const slow = setTimeout(() => setPlace((now) => (now === 'finding' ? 'lost' : now)), FIRST_FIX_MS);
    return () => { clearTimeout(slow); navigator.geolocation.clearWatch(watch); };
  }, [needsPlace, placeTry]);

  const currentFix = useCallback(async (): Promise<Fix | null> => {
    const until = Date.now() + FIX_WAIT_MS;
    const good = () => fix.current && Date.now() - fix.current.at < FIX_FRESH_MS && fix.current.accuracy <= GOOD_ACCURACY_M;
    while (!good() && Date.now() < until) await new Promise((r) => setTimeout(r, 250));
    return fix.current && Date.now() - fix.current.at < FIX_FRESH_MS ? fix.current : null;
  }, []);

  const send = useCallback((text: string) => run(async () => {
    const token = tokenFrom(text);
    if (!token) { setCamera(false); setRefused('That isn’t an attendance code. Scan the code on the screen at work.'); return; }
    setRefused('');
    setDone(null);
    setCamera(false);  // off after each try, so a code that was refused isn't read again and again
    try {
      const at = needsPlace && place !== 'blocked' ? await currentFix() : null;
      const answer = await rpc<Answer>('hr', 'qr_scan', { p_token: token, p_lat: at?.lat ?? null, p_lng: at?.lng ?? null, p_accuracy: at?.accuracy ?? null, p_agent: navigator.userAgent.slice(0, 200) });
      if (answer.ok === false) setRefused(answer.message); else { setDone(answer); load(); }
    } catch (err: any) { setRefused(err.message); }
  }), [run, needsPlace, place, currentFix, load]);

  // A code brought by the phone's own camera app is used once, then taken out of the address
  const linked = Boolean(me?.linked);
  const fromLink = useRef('');
  useEffect(() => {
    if (!linked || !router.isReady || !router.asPath.includes('#t=')) return;
    const link = `${window.location.origin}${router.asPath}`;
    router.replace(router.pathname, undefined, { shallow: true });  // through the router, or Back would bring the code back and use it again
    if (fromLink.current === link) return;
    fromLink.current = link;
    send(link);
  }, [linked, router, send]);

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head"><div><h1>Scan in or out</h1><p className="muted">Scan the code on the screen at work. The first scan checks you in, the next checks you out.</p></div></div>
      <div className={`card ${s.scanner}`}>
        {error ? <ErrorNotice message={error} onRetry={load} /> : !me ? <Skeleton height={180} /> : !me.linked ? (
          <EmptyState compact icon="clock" title="Your sign-in isn’t linked to an employee" line="Ask an owner or admin to link it in HR, under People." />
        ) : done ? (
          <div className={s.result} role="status">
            <span className={s.tick}><Icon name={done.status === 'in' ? 'check' : 'logout'} size={36} /></span>
            <h2>{done.status === 'in' ? `Hello ${done.name}` : `Bye ${done.name}`}</h2>
            <strong>{timeOf(done.at)}</strong>
            <p>Checked {done.status} at {done.device}.{done.status === 'out' ? ` ${hoursText(done.hours_today)} today.` : done.late_min > 0 ? ` ${minutesText(done.late_min)} after your start time.` : ''}</p>
            <button type="button" className="always" onClick={() => { setDone(null); setRefused(''); }}>Done</button>
          </div>
        ) : (
          <div className="stack">
            <p>{me.since ? <>You’ve been in since <strong>{timeOf(me.since)}</strong>. Scan to check out.</> : <>You’re not checked in. {hoursText(me.hours_today)} so far today.</>}</p>
            {me.screens === 0 && <p className="muted">Your company hasn’t set up an attendance screen yet.</p>}
            {place === 'finding' && <p className="muted small" role="status">Finding where you are…</p>}
            {/* After a no, iPhones answer no again until the page is reloaded */}
            {(place === 'blocked' || place === 'lost') && (
              <div className="stack" role="alert">
                <p className="error">{placeProblem(isNativeApp(), place)}</p>
                <button type="button" className="always" onClick={() => (place === 'blocked' ? window.location.reload() : setPlaceTry((n) => n + 1))}>Check my location again</button>
              </div>
            )}
            {refused && <p className="error" role="alert">{refused}</p>}
            {busy ? <p role="status">Checking…</p> : camera ? <CountCamera what="QR code" onCode={send} onClose={() => setCamera(false)} />
              : <button type="button" className="primary always" style={{ minHeight: 52 }} onClick={() => { setRefused(''); setCamera(true); }}><Icon name="clock" size={18} /> {me.since ? 'Scan to check out' : 'Scan to check in'}</button>}
            {needsPlace && <p className="muted small">Your location is only checked at the moment you scan. We keep how far you were from the screen, not where you were.</p>}
          </div>
        )}
      </div>
      <p className="muted small" style={{ textAlign: 'center' }}><Link href="/dashboard/hr/qr-attendance">See my attendance</Link></p>
    </div>
  );
}
