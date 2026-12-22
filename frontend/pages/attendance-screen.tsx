import Head from 'next/head';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useRef, useState } from 'react';
import { QrCode } from '@/components/SectorKit';
import { onAttendanceChange, scanLink, screenKeyFrom, timeIn } from '@/lib/qrAttendance';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/qrAttendance.module.css';

// The attendance screen: a tablet or monitor at work showing a QR code that keeps changing. No sign-in. The secret key comes in the
// link after '#', is kept by this browser and taken out of the address bar. The first browser to open a link becomes its screen.

type Last = { id: number; name: string; status: 'in' | 'out'; at: string };
type View = { state: 'on' | 'off' | 'taken' | 'gone'; device?: string; place?: string | null; company?: string; time_zone?: string; token?: string; seconds?: number; left_ms?: number; topic?: string; last?: Last | null };

const KEY = 'erpjoy-attendance-key';
const SCREEN = 'erpjoy-attendance-screen';
const POLL_MS = 3000;
const LIVE_POLL_MS = 15000;
const HELLO_MS = 6000;
const ANSWER_MS = 8000;
const EXPIRED_AFTER_MS = 3000;
const WAKE_CHECK_MS = 30000;

const WORDS: Record<Exclude<View['state'], 'on'>, [string, string]> = {
  off: ['This screen is switched off', 'An owner or admin can switch it on in HR, under QR attendance.'],
  taken: ['This link is already in use on another screen', 'Each link works on one screen. An owner or admin can make a new link in HR, under QR attendance.'],
  gone: ['This link doesn’t work', 'It may have been replaced. An owner or admin can make a new link in HR, under QR attendance.']
};

const randomId = () => Array.from(window.crypto.getRandomValues(new Uint8Array(16)), (b) => b.toString(16).padStart(2, '0')).join('');

type Ids = { key: string; screen: string };
const KEY_SHAPE = /^[0-9a-f]{64}$/;
const SCREEN_SHAPE = /^[0-9a-f]{32}$/;

const remembered = async (): Promise<Partial<Ids>> => {
  let key = ''; let screen = '';
  try { key = window.localStorage.getItem(KEY) || ''; screen = window.localStorage.getItem(SCREEN) || ''; } catch { /* the cookie may still have it */ }
  if (KEY_SHAPE.test(key) && SCREEN_SHAPE.test(screen)) return { key, screen };
  try { return await (await fetch('/api/attendance-screen')).json(); } catch { return {}; }
};
// Saved in both places; one is enough
const remember = async (ids: Ids): Promise<boolean> => {
  let kept = false;
  try { window.localStorage.setItem(KEY, ids.key); window.localStorage.setItem(SCREEN, ids.screen); kept = true; } catch { /* the cookie may still work */ }
  try {
    const answer = await fetch('/api/attendance-screen', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(ids) });
    if (answer.ok && !kept) kept = (await (await fetch('/api/attendance-screen')).json()).key === ids.key;
  } catch { /* offline at start: this browser's own copy will do */ }
  return kept;
};

export default function AttendanceScreen() {
  const router = useRouter();
  const [ids, setIds] = useState<Ids | null>(null);
  const [problem, setProblem] = useState('');
  const [view, setView] = useState<View | null>(null);
  const [offline, setOffline] = useState(false);
  const [now, setNow] = useState<Date | null>(null);
  const [hello, setHello] = useState<Last | null>(null);
  const live = useRef(false);
  const timer = useRef<ReturnType<typeof setTimeout>>(undefined);
  const greeted = useRef(0);
  const asking = useRef(false);
  const again = useRef(false);

  // The key comes from the link once; after that from this browser, or from the cookie if the browser has cleared its storage
  useEffect(() => {
    let stopped = false;
    const start = async () => {
      const fromLink = screenKeyFrom(window.location.hash);
      const saved = await remembered();
      const key = fromLink || saved.key;
      const screen = saved.screen || randomId();
      if (stopped) return;
      if (!key) { setView({ state: 'gone' }); return; }
      if (!(await remember({ key, screen }))) { setProblem('This browser is blocking storage, so it can’t be an attendance screen. Turn off private browsing and open the link again.'); return; }
      if (!stopped) setIds({ key, screen });
    };
    start();
    setNow(new Date());
    const tick = setInterval(() => setNow(new Date()), 1000);
    return () => { stopped = true; clearInterval(tick); };
  }, []);
  // Next.js keeps its own copy of the address and puts it back while starting, so the key is taken out once it is ready
  useEffect(() => {
    if (ids && router.isReady && router.asPath.includes('#')) router.replace(router.pathname, undefined, { shallow: true });
  }, [ids, router]);

  const ask = useCallback(async () => {
    if (!ids) return;
    if (asking.current) { again.current = true; return; }
    asking.current = true;
    clearTimeout(timer.current);
    let wait = POLL_MS;
    // Wi-Fi that drops without closing the connection would otherwise leave this waiting for minutes
    const giveUp = new AbortController();
    const patience = setTimeout(() => giveUp.abort(), ANSWER_MS);
    try {
      const { data, error } = await getSupabase().rpc('qr_display', { p_key: ids.key, p_screen: ids.screen }).abortSignal(giveUp.signal);
      if (error) throw error;
      const next = data as View;
      setView(next);
      setOffline(false);
      if (next.last && next.last.id !== greeted.current) { greeted.current = next.last.id; setHello(next.last); }
      wait = next.state === 'on' ? Math.min(live.current ? LIVE_POLL_MS : POLL_MS, Math.max(400, (next.left_ms ?? 0) - 1500)) : LIVE_POLL_MS;
    } catch {
      setOffline(true);  // the code on show may have run out, so it is hidden until we are back
    } finally {
      clearTimeout(patience);
      asking.current = false;
      if (again.current) { again.current = false; wait = 0; }
      timer.current = setTimeout(ask, wait);
    }
  }, [ids]);

  useEffect(() => { ask(); return () => clearTimeout(timer.current); }, [ask]);

  // Never leave a code up after it has run out, whatever happened to the next one
  useEffect(() => {
    if (view?.state !== 'on') return undefined;
    const expired = setTimeout(() => setOffline(true), (view.left_ms ?? 0) + EXPIRED_AFTER_MS);
    return () => clearTimeout(expired);
  }, [view]);

  const topic = view?.state === 'on' ? view.topic : undefined;
  useEffect(() => {
    if (!topic) return undefined;
    const stop = onAttendanceChange(topic, ask, (up) => { live.current = up; });
    return () => { live.current = false; stop(); };
  }, [topic, ask]);

  useEffect(() => {
    if (!hello) return undefined;
    const done = setTimeout(() => setHello(null), HELLO_MS);
    return () => clearTimeout(done);
  }, [hello]);

  // Keeps a tablet awake while the code is showing, where the browser can
  const on = view?.state === 'on';
  useEffect(() => {
    if (!on) return undefined;
    let lock: any = null;
    const hold = async () => {
      if (document.visibilityState !== 'visible' || (lock && !lock.released)) return;
      try { lock = await (navigator as any).wakeLock?.request('screen'); } catch { /* the tablet's own screen settings apply */ }
    };
    hold();
    const check = setInterval(hold, WAKE_CHECK_MS);  // the tablet may let go by itself, on low battery for one
    document.addEventListener('visibilitychange', hold);
    return () => { clearInterval(check); document.removeEventListener('visibilitychange', hold); lock?.release?.().catch(() => undefined); };
  }, [on]);

  const words = view && view.state !== 'on' ? WORDS[view.state] : null;
  const seconds = view?.seconds || 20;
  const left = view?.left_ms ?? 0;

  return (
    <main className={s.screen}>
      <Head><title>Attendance</title><meta name="robots" content="noindex, nofollow" /><meta name="referrer" content="no-referrer" /></Head>
      <div className={s.panel}>
        {problem ? <p className="error" role="alert">{problem}</p> : words ? (
          <><h1>{words[0]}</h1><p className="muted">{words[1]}</p></>
        ) : !view && !offline ? <p className="muted" role="status">Starting…</p> : (
          <>
            {view?.company && <p className={s.company}>{view.company}</p>}
            <div className={s.clock}>{now ? timeIn(now.toISOString(), view?.time_zone) : ''}</div>
            <div className={s.hello} data-on={Boolean(hello)} role="status" aria-live="polite">
              {hello ? `${hello.status === 'in' ? 'Hello' : 'Bye'} ${hello.name}, checked ${hello.status} at ${timeIn(hello.at, view?.time_zone)}` : 'Scan to check in or out'}
            </div>
            {offline || !view?.token ? (
              <div className={s.code} style={{ color: '#111' }}><p role="alert">No connection. A new code shows as soon as this screen is back online.</p></div>
            ) : (
              <>
                <div className={s.code}><QrCode value={scanLink(window.location.origin, view.token)} size={400} label="Attendance QR code" /></div>
                <div className={s.time} aria-hidden="true"><span key={`${view.token}-${left}`} style={{ animationDuration: `${left}ms`, ['--from' as any]: Math.min(1, left / (seconds * 1000)) }} /></div>
              </>
            )}
            <p className="muted">Open ErpJoy on your phone and go to HR, then Scan in or out. Your phone’s camera works too.</p>
            <p className="muted small">{[view?.device, view?.place].filter(Boolean).join(', ')}</p>
          </>
        )}
      </div>
    </main>
  );
}
