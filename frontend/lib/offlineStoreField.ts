import { useEffect, useRef, useState } from 'react';
import { today } from './api';
import { currentTenantId, rpc } from './db';
import { OfflineOp, OfflineProblem, offlineReady, useOffline } from './offline';
import { idbGet, idbPut } from './offlineStore';

// What a field technician's phone keeps for working with no signal: their jobs for today and the next
// two days (address, contact, notes, checklist, parts, photos, charges), the price book and the van
// stock. Refreshed whenever the phone is online, with the time it was last updated.
// Screens show the kept copy with the changes still waiting to send laid on top, so a tick, a part or
// a photo shows at once and is still there after a reload.

export type FieldPack = {
  at: string;
  today: string;
  role?: string;
  technician: any;
  jobs: any[];
  price_book: { services: any[]; materials: any[]; labour_rate: number; currency: string };
  van: { location: { id: string; name: string } | null; items: any[] };
};
type Saved = { id: string; at: number; value: FieldPack };

const DAYS = 3;
const keyFor = (tenant: string) => `field-pack:${tenant}`;

export async function savedFieldPack(): Promise<Saved | null> {
  const tenant = await currentTenantId().catch(() => '');
  if (!tenant) return null;
  return (await idbGet<Saved>('cache', keyFor(tenant))) || null;
}

let refreshing: Promise<Saved | null> | null = null;

// Fetches a fresh copy. Throws when offline, so callers fall back to the saved one.
export function refreshFieldPack(): Promise<Saved | null> {
  if (refreshing) return refreshing;
  refreshing = (async () => {
    const tenant = await currentTenantId();
    // From the company's own today (its time zone), which the server works out
    const value = await rpc<FieldPack>('field', 'offline_pack', { p_from: null, p_days: DAYS });
    const saved: Saved = { id: keyFor(tenant), at: Date.now(), value };
    await idbPut('cache', saved);
    return saved;
  })().finally(() => {
    refreshing = null;
  });
  return refreshing;
}

// A job the server just handed back replaces the kept copy, so the screen is right before the next refresh
async function keepJob(job: any) {
  if (!job?.id) return;
  const saved = await savedFieldPack();
  if (!saved) return;
  const jobs = saved.value.jobs.map((row) => (row.id === job.id ? { ...row, ...job, lines: row.lines } : row));
  await idbPut('cache', { ...saved, value: { ...saved.value, jobs } });
}

const RANK: Record<string, number> = { scheduled: 1, travelling: 2, on_site: 3, completed: 4, cancelled: 5 };

// The kept job with the waiting changes laid on top, in the order they were made
export function overlayJob(job: any, ops: OfflineOp[], pack?: FieldPack | null): any {
  const mine = ops.filter((op) => (op.job || op.args.p_job) === job.id);
  if (!mine.length) return { ...job, waiting: 0 };
  let next = { ...job, checklist: [...(job.checklist || [])], parts: [...(job.parts || [])], photos: [...(job.photos || [])], lines: [...(job.lines || [])], waiting: mine.length };
  for (const op of mine) {
    const a: any = op.args;
    const action = op.kind === 'job' ? 'status' : a.p_action;
    const d: any = op.kind === 'job' ? { status: a.p_status, data: a.p_data } : a.p_data || {};
    if (action === 'status') {
      if ((RANK[d.status] || 0) > (RANK[next.status] || 0)) {
        next.status = d.status;
        if (d.status === 'travelling') { next.travel_at = op.at; if (d.data?.eta_minutes) next.eta_at = new Date(Date.parse(op.at) + Number(d.data.eta_minutes) * 60000).toISOString(); }
        if (d.status === 'on_site' || (d.status === 'completed' && !next.arrived_at)) next.arrived_at = op.at;
        if (d.status === 'completed') {
          next.completed_at = op.at;
          if (d.data?.work_summary) next.work_summary = d.data.work_summary;
          if (d.data?.labour_minutes) next.labour_minutes = Number(d.data.labour_minutes);
        }
      }
    } else if (action === 'work') {
      for (const tick of d.checklist || []) {
        next.checklist = next.checklist.map((row: any) => (row.label.trim() === String(tick.label).trim() ? { ...row, done: !!tick.done } : row));
      }
      for (const label of d.add || []) if (!next.checklist.some((row: any) => row.label.trim() === label.trim())) next.checklist.push({ label, done: false });
      for (const [field, change] of Object.entries<any>(d.fields || {})) next[field] = field === 'labour_minutes' ? (change.value === '' ? null : Number(change.value)) : change.value;
    } else if (action === 'time') {
      next.labour_minutes = Number(next.labour_minutes || 0) + Number(d.minutes || 0);
    } else if (action === 'part') {
      const item = pack?.van.items.find((row) => row.id === d.item_id) || pack?.price_book.materials.find((row) => row.item_id === d.item_id);
      next.parts.push({ id: op.id, item_id: d.item_id, name: d.name || item?.name || 'Part', sku: item?.sku, quantity: Number(d.quantity), unit_price: d.unit_price ?? item?.price ?? item?.sell ?? 0, location: d.location_name || pack?.van.location?.name || '', pending: true });
    } else if (action === 'line') {
      const service = pack?.price_book.services.find((row) => row.id === d.service_id);
      const qty = Number(d.quantity || 1);
      const price = Number(d.unit_price ?? service?.price ?? 0);
      next.lines.push({ id: op.id, service_id: d.service_id, code: service?.code, description: d.description || service?.name || 'Charge', quantity: qty, unit_price: price, amount: Math.round(qty * price * 100) / 100, pending: true });
    } else if (action === 'photo') {
      next.photos.push({ id: op.id, file: op.file, caption: d.caption || '', pending: true });
    } else if (action === 'sign') {
      next = { ...next, signed_name: d.name, signed_at: op.at, signature_file: op.file, signature_path: null, rating: d.rating || next.rating, rating_comment: d.comment || next.rating_comment, signPending: true };
    }
  }
  return next;
}

// Everything the field screens need: the kept pack, the jobs with waiting changes on top, and problems
export function useFieldPack() {
  const { online, pending, problems, flush } = useOffline();
  const [saved, setSaved] = useState<Saved | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [refreshingNow, setRefreshing] = useState(false);
  const alive = useRef(true);

  const refresh = async () => {
    setRefreshing(true);
    try {
      const fresh = await refreshFieldPack();
      if (alive.current && fresh) setSaved(fresh);
      setError('');
    } catch (err: any) {
      // Offline or the server is unreachable: keep showing the saved copy
      if (alive.current) setError(err?.message || 'Couldn’t refresh');
    } finally {
      if (alive.current) { setRefreshing(false); setLoading(false); }
    }
  };

  useEffect(() => {
    alive.current = true;
    (async () => {
      await offlineReady();
      const kept = await savedFieldPack().catch(() => null);
      if (alive.current && kept) { setSaved(kept); setLoading(false); }
      if (navigator.onLine !== false) await refresh();
      else if (alive.current) setLoading(false);
    })();
    // A change landed: take the job the server handed back, then refresh once things are quiet
    let timer: ReturnType<typeof setTimeout> | null = null;
    const synced = async (event: Event) => {
      const result = (event as CustomEvent).detail?.result;
      if (result?.job) {
        await keepJob(result.job);
        const kept = await savedFieldPack();
        if (alive.current && kept) setSaved(kept);
      }
      if (timer) clearTimeout(timer);
      timer = setTimeout(() => { if (navigator.onLine !== false) refresh(); }, 1500);
    };
    const back = () => refresh();
    window.addEventListener('getly-offline-synced', synced);
    window.addEventListener('online', back);
    return () => {
      alive.current = false;
      if (timer) clearTimeout(timer);
      window.removeEventListener('getly-offline-synced', synced);
      window.removeEventListener('online', back);
    };
  }, []);

  const pack = saved?.value || null;
  const jobs = (pack?.jobs || []).map((job) => overlayJob(job, pending, pack));
  const problemsFor = (jobId: string): OfflineProblem[] => problems.filter((row) => row.job === jobId);
  return { pack, jobs, savedAt: saved?.at || null, loading, error, online, pending, problems, problemsFor, refresh, refreshing: refreshingNow, flush };
}
