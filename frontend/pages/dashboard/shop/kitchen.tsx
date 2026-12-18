import { useCallback, useEffect, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import { SkeletonTable } from '@/components/Skeleton';
import ShopNav from '@/components/ShopNav';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import { canRecall, newItemIds } from '@/lib/posTabs';
import s from '@/styles/restaurant.module.css';

const SOUND_KEY = 'kitchen-sound';
const FALLBACK_REFRESH_MS = 20000;

// A short two-tone chime for a new order. Sound is an extra, so if the browser refuses it the ticket still shows.
function playChime() {
  try {
    const Ctx = window.AudioContext || (window as any).webkitAudioContext;
    if (!Ctx) return;
    const ctx = new Ctx();
    const osc = ctx.createOscillator();
    const gain = ctx.createGain();
    osc.frequency.value = 880;
    gain.gain.value = 0.15;
    osc.connect(gain);
    gain.connect(ctx.destination);
    osc.start();
    osc.stop(ctx.currentTime + 0.25);
  } catch { /* no sound this time */ }
}

export default function ShopKitchen() {
  return <AppShell><KitchenApp /></AppShell>;
}

const NEXT: Record<string, string> = { new: 'cooking', cooking: 'ready', ready: 'served' };
const LABEL: Record<string, string> = { new: 'New', cooking: 'Cooking', ready: 'Ready' };
const ACTION: Record<string, string> = { new: 'Start cooking', cooking: 'Mark ready', ready: 'Served' };
const LATE_MINUTES = 15;

const esc = (v: unknown) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c] as string));
// A kitchen ticket for an 80 mm printer: each dish, then its options and combo choices indented under it
function printTicket(t: any) {
  const w = window.open('', '_blank', 'width=360,height=600');
  if (!w) { toast.error('Allow pop-ups to print tickets'); return; }
  const rows = (t.items || []).map((i: any) => {
    const mods = (i.modifiers || []).map((m: any) => `<div class="m">${m.kind === 'combo' ? '+ ' : '- '}${esc(m.name)}</div>`).join('');
    const note = !(i.modifiers || []).length && i.note ? `<div class="m">${esc(i.note)}</div>` : '';
    return `<div class="i"><strong>${esc(i.quantity)} x ${esc(i.name)}</strong> <small>${esc(i.station)}</small>${mods}${note}</div>`;
  }).join('');
  w.document.write(`<!doctype html><html><head><meta charset="utf-8"><title>${esc(t.label)}</title><style>body{font:14px monospace;margin:8px;width:72mm}h1{font-size:18px;margin:0 0 4px}.i{border-top:1px dashed #000;padding:6px 0}.m{padding-left:14px}small{float:right}</style></head><body><h1>${esc(t.label)}</h1><div>${esc(new Date(t.sent_at).toLocaleTimeString())}</div>${rows}<script>window.onload=function(){window.print();setTimeout(function(){window.close()},300)}<\/script></body></html>`);
  w.document.close();
}

function KitchenApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [station, setStation] = useState('');
  const [now, setNow] = useState(Date.now());
  const box = useRef<HTMLDivElement>(null);

  const load = useCallback(async () => {
    try {
      setData(await rpc('commerce', 'kitchen_data', { p_station: station || null }));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [station]);
  // Live: any change to a tab item refreshes the screen at once. A slower refresh is kept as a fallback.
  useEffect(() => {
    const channel = getSupabase().channel('kitchen-tab-items')
      .on('postgres_changes', { event: '*', schema: 'commerce', table: 'tab_items' }, () => { load(); })
      .subscribe();
    return () => { getSupabase().removeChannel(channel); };
  }, [load]);
  useEffect(() => { load(); const t = window.setInterval(load, FALLBACK_REFRESH_MS); return () => window.clearInterval(t); }, [load]);
  useEffect(() => { const t = window.setInterval(() => setNow(Date.now()), 30000); return () => window.clearInterval(t); }, []);

  // Sound: one chime per new order, switched on and off by the screen and remembered on this device
  const [soundOn, setSoundOn] = useState(false);
  useEffect(() => { setSoundOn(window.localStorage.getItem(SOUND_KEY) === 'on'); }, []);
  const seenNew = useRef<Set<string> | null>(null);
  useEffect(() => {
    if (!data) return;
    const previous = seenNew.current;
    seenNew.current = new Set(data.tickets.flatMap((t: any) => (t.items || []).filter((i: any) => i.status === 'new').map((i: any) => i.id)));
    // The first load only records what is already on the screen; no chime for old orders
    if (previous && soundOn && newItemIds(previous, data.tickets).length) playChime();
  }, [data, soundOn]);
  const toggleSound = () => {
    const next = !soundOn;
    setSoundOn(next);
    window.localStorage.setItem(SOUND_KEY, next ? 'on' : 'off');
  };

  // Undo: the last step this screen made can be taken back for 10 minutes
  const [lastStep, setLastStep] = useState<{ ids: string[]; at: string } | null>(null);
  const recall = async () => {
    if (!lastStep) return;
    try { await rpc('commerce', 'kitchen_recall', { p_items: lastStep.ids }); setLastStep(null); }
    catch (err: any) { toast.error('That can’t be undone', { detail: err.message }); }
    load();
  };

  const bump = async (ids: string[], status: string) => {
    if (!canEdit || !ids.length) return;
    // Move it on screen at once; the next refresh confirms it
    setData((d: any) => d && ({ ...d, tickets: d.tickets.map((t: any) => ({ ...t, items: (t.items || []).map((i: any) => ids.includes(i.id) ? { ...i, status } : i).filter((i: any) => i.status !== 'served') })).filter((t: any) => t.items.length) }));
    try { await rpc('commerce', 'kitchen_bump', { p_items: ids, p_status: status }); setLastStep({ ids, at: new Date().toISOString() }); }
    catch (err: any) { toast.error('That didn’t move', { detail: err.message }); }
    load();
  };

  const fullScreen = () => {
    const el = box.current;
    if (!el) return;
    if (document.fullscreenElement) document.exitFullscreen().catch(() => null);
    else el.requestFullscreen?.().catch(() => null);
  };

  const mins = (at: string) => Math.max(0, Math.floor((now - new Date(at).getTime()) / 60000));
  const late = (data?.tickets || []).filter((t: any) => mins(t.sent_at) >= LATE_MINUTES).length;

  return (
    <div className="stack">
      <ShopNav />
      <div className={s.kds} ref={box}>
        <div className={s.kdsBar}>
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <Segmented label="Station" value={station} onChange={setStation}
              options={[{ value: '', label: 'All stations' }, ...(data?.stations || []).map((st: string) => ({ value: st, label: st }))]} />
          </div>
          <div style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
            <span className="muted" role="status" aria-live="polite">{data ? `${data.tickets.length} open ${data.tickets.length === 1 ? 'order' : 'orders'}` : 'Loading…'}</span>
            {data && late > 0 && <span className="badge overdue">{late} late, over {LATE_MINUTES} min</span>}
            {canEdit && lastStep && canRecall(lastStep.at, now) && <button type="button" onClick={recall}>Undo last step</button>}
            <button type="button" aria-pressed={soundOn} onClick={toggleSound}>{soundOn ? 'Sound on' : 'Sound off'}</button>
            <button type="button" onClick={fullScreen}>Full screen</button>
          </div>
        </div>
        {error && <ErrorNotice title="The kitchen screen didn’t load" message={error} onRetry={load} />}
        {!data && !error && <SkeletonTable rows={3} columns={3} />}
        {data && data.tickets.length === 0 && <div className="card"><EmptyState tone="done" title="All caught up" line="New orders show up here as soon as they are sent from a table, takeaway or delivery." /></div>}
        <div className={s.tickets}>
          {(data?.tickets || []).map((t: any) => {
            const age = mins(t.sent_at);
            const items = t.items || [];
            const lowest = items.some((i: any) => i.status === 'new') ? 'new' : items.some((i: any) => i.status === 'cooking') ? 'cooking' : 'ready';
            return (
              <article key={t.tab_id} className={`${s.ticket} ${age >= LATE_MINUTES ? s.late : ''}`}>
                <div className={s.ticketHead}><span>{t.label}</span><span className={s.num}>{age} min</span>
                  <button type="button" className="ghost small" onClick={() => printTicket(t)} aria-label={`Print ticket for ${t.label}`}>Print</button></div>
                <ul className={s.ticketItems}>
                  {items.map((i: any) => (
                    <li key={i.id}>
                      <button type="button" className={`${s.item} ${s['s_' + i.status]}`} disabled={!canEdit} onClick={() => bump([i.id], NEXT[i.status])} aria-label={`${i.quantity} ${i.name}, ${LABEL[i.status]}. Tap to ${ACTION[i.status].toLowerCase()}`}>
                        <span><strong>{i.quantity} ×</strong> {i.name}</span>
                        {(i.modifiers || []).length > 0
                          ? <small className={s.mods}>{(i.modifiers || []).map((m: any) => (m.kind === 'combo' ? `+ ${m.name}` : `• ${m.name}`)).join('  ')}</small>
                          : i.note && <small>{i.note}</small>}
                        <small>{LABEL[i.status]} · {i.station}</small>
                      </button>
                    </li>
                  ))}
                </ul>
                {canEdit && <button type="button" className={`primary ${s.bump}`} onClick={() => bump(items.filter((i: any) => i.status === lowest).map((i: any) => i.id), NEXT[lowest])}>{ACTION[lowest]}{items.length > 1 ? ' (all)' : ''}</button>}
              </article>
            );
          })}
        </div>
      </div>
    </div>
  );
}
