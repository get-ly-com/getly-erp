import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import CountCamera, { preloadBarcodeReader } from '@/components/CountCamera';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { OfflineShell, hasSavedSignIn } from '@/components/FieldJobOffline';
import { toast } from '@/components/Toast';
import { api, formatDate, queryId } from '@/lib/api';
import {
  CountPack, PackItem, Tally, addToTally, linkTally, live, loadTallies, refreshPack, savedPack, savedPacks, sendTallies, setSectionTotal, tenantForCount, unsent
} from '@/lib/stockCountOffline';

// Count stock on a phone: scan with the camera (or a handheld scanner, or type), +1 per scan,
// works with no signal and sends when signal is back. The manager reviews and posts on the count sheet.
export default function PhoneCount() {
  const [start, setStart] = useState<'online' | 'offline' | ''>('');
  useEffect(() => setStart(navigator.onLine === false && hasSavedSignIn() ? 'offline' : 'online'), []);
  if (!start) return null;
  if (start === 'offline') return <OfflineShell><PhoneCountApp /></OfflineShell>;
  return <AppShell><PhoneCountApp /></AppShell>;
}

function useOnline() {
  const [online, setOnline] = useState(true);
  useEffect(() => {
    const set = () => setOnline(navigator.onLine !== false);
    set();
    window.addEventListener('online', set);
    window.addEventListener('offline', set);
    return () => { window.removeEventListener('online', set); window.removeEventListener('offline', set); };
  }, []);
  return online;
}

function PhoneCountApp() {
  const router = useRouter();
  const count = queryId(router.query.count) || '';
  if (!router.isReady) return null;
  return count ? <Counter count={count} /> : <ChooseCount />;
}

// ---------------------------------------------------------------- choose or start a count

function ChooseCount() {
  const router = useRouter();
  const online = useOnline();
  const [open, setOpen] = useState<any[] | null>(null);
  const [places, setPlaces] = useState<any[]>([]);
  const [place, setPlace] = useState('');
  const [blind, setBlind] = useState(false);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    (async () => {
      const kept = (await savedPacks()).filter((row) => row.pack.status === 'open');
      if (!online) { setOpen(kept.map((row) => ({ id: row.pack.id, number: row.pack.number, location: row.pack.location, kept: true }))); return; }
      try {
        const [counts, locations] = await Promise.all([api.get('/api/inventory/counts'), api.get('/api/inventory/locations')]);
        setOpen(counts.filter((row: any) => row.status === 'open'));
        const active = locations.filter((row: any) => row.active);
        setPlaces(active);
        setPlace(active.find((row: any) => row.is_main)?.id || active[0]?.id || '');
      } catch (err: any) {
        setError(err.message);
        setOpen(kept.map((row) => ({ id: row.pack.id, number: row.pack.number, location: row.pack.location, kept: true })));
      }
    })();
  }, [online]);

  const begin = async (event: FormEvent) => {
    event.preventDefault();
    setBusy(true);
    try {
      const { id } = await api.post('/api/inventory/counts', { location_id: place, category_id: '', note: 'Phone count' });
      if (blind) {
        const tenant = await tenantForCount();
        const { countRpc } = await import('@/lib/stockCountOffline');
        await countRpc('count_options', { p_tenant: tenant, p_count: id, p_blind: true, p_sections: null });
      }
      router.push(`/dashboard/inventory/counts/scan?count=${id}`);
    } catch (err: any) {
      setError(err.message);
      setBusy(false);
    }
  };

  return (
    <div className="stack" style={{ maxWidth: 640, margin: '0 auto' }}>
      <div className="page-head">
        <div>
          <h1>Count on this phone</h1>
          <p className="muted">Pick a count, then scan. It keeps working with no signal.</p>
        </div>
      </div>
      <ErrorNotice message={error} />
      {!open ? <p className="muted">Loading…</p> : open.length === 0 ? (
        <div className="card"><EmptyState compact icon="inventory" title="No count is open" line={online ? 'Start one below.' : 'Counts open on this phone before show here. Start a new one when you have signal.'} /></div>
      ) : (
        <div className="card stack" style={{ gap: 8 }}>
          <h2 style={{ margin: 0, fontSize: 'var(--text-lg)' }}>Open counts</h2>
          {open.map((row) => (
            <Link key={row.id} href={`/dashboard/inventory/counts/scan?count=${row.id}`} className="button" style={{ display: 'flex', justifyContent: 'space-between', minHeight: 52, alignItems: 'center' }}>
              <span><strong>Count {row.number}</strong> · {row.location?.name}</span>
              <span className="muted small">{row.kept ? 'On this phone' : row.created_at ? formatDate(row.created_at) : ''}</span>
            </Link>
          ))}
        </div>
      )}
      {online && places.length > 0 && (
        <form className="card stack" onSubmit={begin} style={{ gap: 10 }}>
          <h2 style={{ margin: 0, fontSize: 'var(--text-lg)' }}>Start a new count</h2>
          <label>Where
            <select value={place} onChange={(e) => setPlace(e.target.value)} required>
              {places.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
            </select>
          </label>
          <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
            <input type="checkbox" checked={blind} onChange={(e) => setBlind(e.target.checked)} style={{ width: 22, height: 22 }} />
            Blind count: counters don&apos;t see how many there should be
          </label>
          <button className="primary" disabled={busy || !place} style={{ minHeight: 48 }}>{busy ? 'Starting…' : 'Start counting'}</button>
        </form>
      )}
      <p className="muted small">Managers review differences and post them on the <Link href="/dashboard/inventory/counts">count sheet</Link>.</p>
    </div>
  );
}

// ---------------------------------------------------------------- the counter

let audio: AudioContext | null = null;
const beep = (good: boolean) => {
  try {
    audio ||= new (window.AudioContext || (window as any).webkitAudioContext)();
    const osc = audio.createOscillator();
    const gain = audio.createGain();
    osc.frequency.value = good ? 1200 : 300;
    gain.gain.value = 0.08;
    osc.connect(gain).connect(audio.destination);
    osc.start();
    osc.stop(audio.currentTime + (good ? 0.08 : 0.25));
  } catch {
    // No sound on this device
  }
};

function Counter({ count }: { count: string }) {
  const online = useOnline();
  const [tenant, setTenant] = useState('');
  const [pack, setPack] = useState<CountPack | null>(null);
  const [tallies, setTallies] = useState<Tally[]>([]);
  const [error, setError] = useState('');
  const [section, setSection] = useState('');
  const [code, setCode] = useState('');
  const [camera, setCamera] = useState(false);
  const [current, setCurrent] = useState<string | null>(null);   // item id last scanned / chosen
  const [unknown, setUnknown] = useState<string | null>(null);   // barcode nobody knows
  const [linkSearch, setLinkSearch] = useState('');
  const [typing, setTyping] = useState<string | null>(null);
  const [sendState, setSendState] = useState<'' | 'sending' | 'failed'>('');
  const [savedAt, setSavedAt] = useState(0);
  const box = useRef<HTMLInputElement>(null);
  const sendTimer = useRef<number>(undefined);
  const lastRefresh = useRef(0);

  // Section remembered per count on this phone
  useEffect(() => {
    try { setSection(window.localStorage.getItem(`stockcount:section:${count}`) || ''); } catch { /* blocked storage */ }
  }, [count]);
  const chooseSection = (value: string) => {
    setSection(value);
    try { window.localStorage.setItem(`stockcount:section:${count}`, value); } catch { /* blocked storage */ }
  };

  // Load from the phone first, then from the server when there is signal
  useEffect(() => {
    (async () => {
      setTallies(await loadTallies(count));
      const kept = await savedPack(count);
      if (kept) { setPack(kept.pack); setTenant(kept.tenant); setSavedAt(kept.saved_at); }
      try {
        const t = kept?.tenant || await tenantForCount();
        setTenant(t);
        if (navigator.onLine !== false) {
          const fresh = await refreshPack(t, count);
          setPack(fresh);
          setSavedAt(Date.now());
          lastRefresh.current = Date.now();
          preloadBarcodeReader().catch(() => undefined);
        } else if (!kept) {
          setError('This count isn’t on this phone yet. Open it once with signal, then it works offline.');
        }
      } catch (err: any) {
        if (!kept) setError(err.message);
      }
    })();
  }, [count]);

  const send = useCallback(async () => {
    if (!tenant || navigator.onLine === false) return;
    setSendState('sending');
    try {
      await sendTallies(tenant, count);
      setTallies(await loadTallies(count));
      setSendState('');
      if (Date.now() - lastRefresh.current > 15000) {
        lastRefresh.current = Date.now();
        const fresh = await refreshPack(tenant, count);
        setPack(fresh);
        setSavedAt(Date.now());
      }
    } catch (err: any) {
      setSendState('failed');
      if (/already applied|already cancelled/i.test(err.message)) setError(`${err.message}. Tallies on this phone can no longer be sent.`);
    }
  }, [tenant, count]);

  const sendSoon = useCallback(() => {
    window.clearTimeout(sendTimer.current);
    sendTimer.current = window.setTimeout(send, 1200);
  }, [send]);

  // Send when signal comes back, and every 20 seconds while something is waiting
  useEffect(() => {
    if (online && tenant) send();
  }, [online, tenant, send]);
  useEffect(() => {
    const timer = window.setInterval(() => { if (navigator.onLine !== false) send(); }, 20000);
    return () => window.clearInterval(timer);
  }, [send]);

  const items = pack?.items || [];
  const byId = useMemo(() => new Map(items.map((row) => [row.id, row])), [items]);
  const byCode = useMemo(() => {
    const map = new Map<string, PackItem>();
    for (const row of items) {
      if (row.barcode) map.set(row.barcode, row);
      for (const extra of row.barcodes || []) map.set(extra, row);
      map.set(`sku:${row.sku.toLowerCase()}`, row);
    }
    // Barcodes linked on this phone, not yet sent
    for (const t of tallies) if (t.link && t.barcode && t.item_id && byId.get(t.item_id)) map.set(t.barcode, byId.get(t.item_id)!);
    return map;
  }, [items, tallies, byId]);

  const sumFor = (list: Tally[], itemId: string, inSection: boolean) => {
    const recountAt = byId.get(itemId)?.recount_at;
    return list.filter((t) => t.item_id === itemId && (!inSection || t.section === section) && live(t, recountAt)).reduce((n, t) => n + t.counted, 0);
  };
  const mineInSection = (itemId: string) => sumFor(tallies, itemId, true);
  const mineAll = (itemId: string) => sumFor(tallies, itemId, false);

  const after = (updated: Tally[]) => {
    setTallies(updated);
    if (navigator.onLine !== false) sendSoon();
  };
  // +1 / -1, or set the total this phone counted for the item in this section
  const bump = async (item: PackItem, delta: number) =>
    after(await addToTally(count, { id: item.id, barcode: null, recount_at: item.recount_at }, section, delta));
  const setTotal = async (item: PackItem, total: number) =>
    after(await setSectionTotal(count, { id: item.id, barcode: null, recount_at: item.recount_at }, section, total));

  const scanned = async (raw: string) => {
    const text = raw.trim();
    if (!text || !pack) return;
    const item = byCode.get(text) || byCode.get(`sku:${text.toLowerCase()}`);
    if (item) {
      beep(true);
      setUnknown(null);
      setCurrent(item.id);
      await bump(item, 1);
    } else {
      beep(false);
      setCurrent(null);
      setUnknown(text);
      setLinkSearch('');
    }
  };

  const submitCode = (event: FormEvent) => {
    event.preventDefault();
    const text = code;
    setCode('');
    scanned(text);
    box.current?.focus();
  };

  const countUnknownAnyway = async () => {
    if (!unknown) return;
    after(await addToTally(count, { id: null, barcode: unknown }, section, 1));
    toast.success('Counted as an unknown barcode', { detail: 'A manager can link it to an item when reviewing.' });
    setUnknown(null);
  };

  const linkUnknown = async (item: PackItem) => {
    if (!unknown) return;
    const code = unknown;
    // Tallies already made for this barcode move to the item; this scan counts one more and carries the link
    await linkTally(count, code, item.id);
    after(await addToTally(count, { id: item.id, barcode: code, link: true, recount_at: item.recount_at }, section, 1));
    setUnknown(null);
    setCurrent(item.id);
    toast.success(`Barcode linked to ${item.name}`, { detail: navigator.onLine !== false ? 'Saved for next time.' : 'Saved on this phone, sent when you’re back online.' });
  };

  if (error && !pack) return <div className="stack" style={{ maxWidth: 640, margin: '0 auto' }}><ErrorNotice title="Can’t open this count" message={error} /><Link href="/dashboard/inventory/counts/scan">Choose another count</Link></div>;
  if (!pack) return <p className="muted" role="status">Loading the count…</p>;

  const closed = pack.status !== 'open';
  const waiting = unsent(tallies).length;
  const problems = tallies.filter((t) => t.problem);
  const recounts = items.filter((row) => row.recount);
  const now = current ? byId.get(current) : null;
  const q = (unknown ? linkSearch : code).trim().toLowerCase();
  const matches = q.length >= 2 ? items.filter((row) => `${row.name} ${row.sku} ${row.barcode || ''}`.toLowerCase().includes(q)).slice(0, 8) : [];
  const counted = Array.from(new Set(tallies.filter((t) => t.item_id).map((t) => t.item_id!)))
    .map((id) => byId.get(id)).filter(Boolean) as PackItem[];
  const unknownCodes = Array.from(new Set(tallies.filter((t) => !t.item_id && t.barcode).map((t) => t.barcode!)));

  return (
    <div className="stack" style={{ maxWidth: 640, margin: '0 auto', gap: 12 }}>
      <div style={{ display: 'flex', alignItems: 'flex-start', gap: 8, flexWrap: 'wrap' }}>
        <div style={{ flex: 1, minWidth: 0 }}>
          <h1 style={{ margin: 0, fontSize: 'var(--text-xl)' }}>Count {pack.number}</h1>
          <p className="muted small" style={{ margin: 0 }}>{pack.location.name}{pack.category ? ` · ${pack.category}` : ''}{pack.hidden ? ' · Blind count' : ''}</p>
        </div>
        <span className={`badge ${!online ? 'pending' : waiting ? 'pending' : 'applied'}`} role="status" aria-live="polite">
          {!online ? `No signal · ${waiting} on this phone` : sendState === 'sending' ? 'Sending…' : waiting ? `${waiting} waiting to send` : 'All sent'}
        </span>
      </div>

      {closed && <ErrorNotice title={`This count is ${pack.status}`} message="Nothing more can be counted on it." />}
      {error && pack && <ErrorNotice message={error} />}
      {problems.length > 0 && (
        <p className="error small" role="alert">{problems.length} {problems.length === 1 ? 'tally was' : 'tallies were'} not accepted: {problems[0].problem}</p>
      )}
      {!online && savedAt > 0 && <p className="muted small" style={{ margin: 0 }}>Working offline with the count saved {new Date(savedAt).toLocaleString()}. Everything you count is kept on this phone.</p>}

      <label className="small" style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
        <span style={{ whiteSpace: 'nowrap' }}>Section</span>
        {pack.sections.length > 0 ? (
          <select value={section} onChange={(e) => chooseSection(e.target.value)} style={{ flex: 1, minHeight: 44 }}>
            <option value="">Whole place</option>
            {pack.sections.map((s) => <option key={s} value={s}>{s}</option>)}
          </select>
        ) : (
          <input value={section} maxLength={80} placeholder="Optional, e.g. Aisle 3" onChange={(e) => chooseSection(e.target.value)} style={{ flex: 1, minHeight: 44 }} />
        )}
      </label>

      {!closed && (
        <>
          <form onSubmit={submitCode} style={{ display: 'flex', gap: 8 }}>
            <input ref={box} autoFocus value={code} onChange={(e) => setCode(e.target.value)} aria-label="Scan or type a barcode, SKU or name"
              placeholder="Scan, or type a code or name" enterKeyHint="go" autoComplete="off" style={{ flex: 1, minHeight: 48, fontSize: 18 }} />
            <button type="button" className={camera ? 'primary always' : 'always'} onClick={() => setCamera(!camera)} style={{ minHeight: 48 }} aria-pressed={camera}>
              {camera ? 'Camera on' : 'Camera'}
            </button>
          </form>
          {!unknown && matches.length > 0 && (
            <div className="card" style={{ padding: 4 }}>
              {matches.map((row) => (
                <button key={row.id} type="button" className="always" style={{ display: 'flex', width: '100%', justifyContent: 'space-between', minHeight: 44, border: 0 }}
                  onClick={() => { setCurrent(row.id); setUnknown(null); setCode(''); }}>
                  <span style={{ textAlign: 'left' }}>{row.name}</span><span className="muted small">{row.sku}</span>
                </button>
              ))}
            </div>
          )}
          {camera && <CountCamera onCode={scanned} onClose={() => setCamera(false)} />}
        </>
      )}

      {unknown && (
        <section className="card stack" style={{ gap: 8, borderColor: 'var(--warning, #b7791f)' }} aria-live="polite">
          <strong>Barcode {unknown} isn&apos;t on any item</strong>
          <span className="muted small">Find the item it belongs to and link it, or count it as unknown for a manager to sort out.</span>
          <input value={linkSearch} onChange={(e) => setLinkSearch(e.target.value)} placeholder="Search items by name or SKU" aria-label="Search items to link" autoFocus style={{ minHeight: 44 }} />
          {matches.map((row) => (
            <button key={row.id} type="button" className="always" onClick={() => linkUnknown(row)} style={{ display: 'flex', justifyContent: 'space-between', minHeight: 44 }}>
              <span>Link to {row.name}</span><span className="muted small">{row.sku}</span>
            </button>
          ))}
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <button type="button" className="always" onClick={countUnknownAnyway} style={{ minHeight: 44 }}>Count as unknown</button>
            <button type="button" className="always" onClick={() => setUnknown(null)} style={{ minHeight: 44 }}>Skip</button>
          </div>
        </section>
      )}

      {now && !unknown && (
        <section className="card stack" style={{ gap: 8 }} aria-live="polite">
          <div>
            <strong style={{ fontSize: 'var(--text-lg)' }}>{now.name}</strong>
            <div className="muted small">{now.sku}{now.barcode ? ` · ${now.barcode}` : ''}{now.recount ? ' · Recount asked' : ''}</div>
          </div>
          <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
            <button type="button" className="always" disabled={closed} aria-label={`One less ${now.name}`} onClick={() => bump(now, -1)} style={{ minWidth: 56, minHeight: 56, fontSize: 24 }}>−</button>
            {typing !== null ? (
              <form style={{ flex: 1 }} onSubmit={(e) => { e.preventDefault(); if (/^\d{1,9}$/.test(typing)) setTotal(now, Number(typing)); setTyping(null); }}>
                <input autoFocus inputMode="numeric" aria-label={`How many ${now.name}`} value={typing} onChange={(e) => setTyping(e.target.value.replace(/\D/g, ''))}
                  onBlur={() => { if (/^\d{1,9}$/.test(typing)) setTotal(now, Number(typing)); setTyping(null); }} style={{ width: '100%', minHeight: 56, fontSize: 28, textAlign: 'center' }} />
              </form>
            ) : (
              <button type="button" className="always" disabled={closed} onClick={() => setTyping(String(mineInSection(now.id)))} aria-label="Type the quantity"
                style={{ flex: 1, minHeight: 56, fontSize: 32, fontWeight: 700 }}>{mineInSection(now.id)}</button>
            )}
            <button type="button" className="primary" disabled={closed} aria-label={`One more ${now.name}`} onClick={() => bump(now, 1)} style={{ minWidth: 72, minHeight: 56, fontSize: 22 }}>+1</button>
          </div>
          <div className="muted small" style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
            <span>{section ? `In ${section}` : 'Counted here'}: {mineInSection(now.id)} {now.unit || ''}</span>
            {mineAll(now.id) !== mineInSection(now.id) && <span>This phone, all sections: {mineAll(now.id)}</span>}
            {now.counted !== null && <span>All phones (last synced): {now.counted}</span>}
            {!pack.hidden && now.expected !== null && (
              <span>Expected {now.expected} · difference {(now.counted ?? mineAll(now.id)) - now.expected > 0 ? '+' : ''}{(now.counted ?? mineAll(now.id)) - now.expected}</span>
            )}
          </div>
        </section>
      )}

      {recounts.length > 0 && (
        <section className="card stack" style={{ gap: 6 }}>
          <strong>Recount asked for {recounts.length} {recounts.length === 1 ? 'item' : 'items'}</strong>
          <span className="muted small">Count these again from zero. Your earlier tally for them no longer counts.</span>
          {recounts.map((row) => (
            <button key={row.id} type="button" className="always" onClick={() => { setCurrent(row.id); setUnknown(null); }} style={{ display: 'flex', justifyContent: 'space-between', minHeight: 44 }}>
              <span>{row.name}</span><span className="muted small">{row.sku}</span>
            </button>
          ))}
        </section>
      )}

      <section className="card" style={{ padding: 0 }}>
        <div style={{ padding: '10px 12px', display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
          <strong>Counted on this phone</strong>
          <span className="muted small">{counted.length} {counted.length === 1 ? 'item' : 'items'}</span>
        </div>
        {counted.length === 0 && unknownCodes.length === 0 ? <p className="muted small" style={{ padding: '0 12px 12px' }}>Scan the first item to start.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Item</th><th className="num">Counted</th>{!pack.hidden && <th className="num">Expected</th>}</tr></thead>
              <tbody>
                {counted.map((row) => (
                  <tr key={row.id} onClick={() => { setCurrent(row.id); setUnknown(null); window.scrollTo({ top: 0, behavior: 'smooth' }); }} style={{ cursor: 'pointer' }}>
                    <td className="wrap">{row.name}{row.recount && <span className="badge pending" style={{ marginLeft: 6 }}>Recount</span>}</td>
                    <td className="num">{mineAll(row.id)}</td>
                    {!pack.hidden && <td className="num muted">{row.expected ?? '—'}</td>}
                  </tr>
                ))}
                {unknownCodes.map((barcode) => (
                  <tr key={barcode} onClick={() => setUnknown(barcode)} style={{ cursor: 'pointer' }}>
                    <td className="wrap"><span className="muted">Unknown barcode</span> {barcode}</td>
                    <td className="num">{tallies.filter((t) => !t.item_id && t.barcode === barcode).reduce((n, t) => n + t.counted, 0)}</td>
                    {!pack.hidden && <td className="num muted">—</td>}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
        {online && waiting > 0 && <button type="button" className="always" onClick={send} style={{ minHeight: 44 }}>Send now</button>}
        {pack.manager && <Link className="button" href={`/dashboard/inventory/counts/${pack.id}`} style={{ minHeight: 44, display: 'inline-flex', alignItems: 'center' }}>Review and post</Link>}
        <Link className="button" href="/dashboard/inventory/counts/scan" style={{ minHeight: 44, display: 'inline-flex', alignItems: 'center' }}>Other counts</Link>
      </div>
    </div>
  );
}
