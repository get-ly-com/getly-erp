import Link from 'next/link';
import { useRouter } from 'next/router';
import { DragEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import { JobStatus, addDays, clock, dayName, duration, mapsLink, minutesToClock } from '@/components/FieldParts';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { Avatar } from '@/components/ProjectForms';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import f from '@/styles/field.module.css';
import s from '@/styles/routes.module.css';

// Route planning for field jobs and delivery drops.
// Stops are ordered by nearest neighbour then 2-opt on straight-line distance (field.route_order), with missed
// time windows counted first. Saving books each stop through field.schedule_job and sends removed ones back
// with field.unschedule_job. There is no map library in the app, so this is a list view.

export default function FieldRoutes() {
  return <AppShell><RoutesApp /></AppShell>;
}

type Cfg = { include: boolean; start_label: string; start_pos: string; start_min: number; end_min: number; capacity: number };
type Leg = { id: string; leg_km: number | null; travel: number; arrive: number; wait: number; start: number; end: number; violated: boolean; late: number };
type Timeline = { legs: Leg[]; km: number; finish: number; violations: number };

const UNASSIGNED = '__unassigned';
const hhmm = (m: number) => clock(minutesToClock(Math.max(0, Math.min(1439, Math.round(m)))));
const toMin = (v: string) => { const [h, m] = v.split(':').map(Number); return (h || 0) * 60 + (m || 0); };
const fromMin = (m: number) => minutesToClock(Math.max(0, Math.min(1439, m)));
const parsePos = (v: string): [number, number] | null => {
  const m = v.trim().match(/^(-?\d+(?:\.\d+)?)\s*[, ]\s*(-?\d+(?:\.\d+)?)$/);
  if (!m) return null;
  const lat = Number(m[1]); const lng = Number(m[2]);
  return Math.abs(lat) <= 90 && Math.abs(lng) <= 180 ? [lat, lng] : null;
};
const hasPos = (stop: any) => stop.lat != null && stop.lng != null;

function hav(aLat: number, aLng: number, bLat: number, bLng: number) {
  const r = (d: number) => (d * Math.PI) / 180;
  const x = Math.sin(r(bLat - aLat) / 2) ** 2 + Math.cos(r(aLat)) * Math.cos(r(bLat)) * Math.sin(r(bLng - aLng) / 2) ** 2;
  return 6371.0088 * 2 * Math.asin(Math.min(1, Math.sqrt(x)));
}

// Same rules as field.route_sequence, so a drag shows the new times at once
function timeline(stops: any[], start: [number, number] | null, startMin: number, speed: number, ret: boolean, unknown: number): Timeline {
  let t = startMin; let km = 0; let violations = 0;
  let cur: [number, number] | null = start;
  const legs: Leg[] = [];
  for (const stop of stops) {
    let leg: number | null = null; let travel = 0;
    if (!hasPos(stop)) travel = unknown;
    else {
      if (cur) { leg = hav(cur[0], cur[1], Number(stop.lat), Number(stop.lng)); travel = (leg / speed) * 60; km += leg; }
      cur = [Number(stop.lat), Number(stop.lng)];
    }
    const arrive = t + travel;
    const wait = stop.win_from != null && arrive < stop.win_from ? stop.win_from - arrive : 0;
    const begin = arrive + wait;
    const violated = (stop.win_to != null && begin > stop.win_to) || (stop.win_from != null && stop.win_from >= 1440);
    const late = violated && stop.win_to != null ? Math.max(0, begin - stop.win_to) : 0;
    if (violated) violations += 1;
    const end = begin + (Number(stop.minutes) || 0);
    legs.push({ id: stop.id, leg_km: leg, travel, arrive, wait, start: begin, end, violated, late });
    t = end;
  }
  if (ret && start && cur && stops.length) { const back = hav(cur[0], cur[1], start[0], start[1]); km += back; t += (back / speed) * 60; }
  return { legs, km, finish: t, violations };
}

const windowText = (stop: any) => {
  if (stop.win_from == null && stop.win_to == null) return '';
  const from = stop.win_from == null || stop.win_from <= 0 ? 'start of day' : stop.win_from >= 1440 ? 'a later day' : hhmm(stop.win_from);
  const to = stop.win_to == null || stop.win_to >= 1440 ? 'end of day' : stop.win_to < 0 ? 'an earlier day' : hhmm(stop.win_to);
  return `Window ${from} to ${to}`;
};

function RoutesApp() {
  const router = useRouter();
  const [view, setView] = useState<'plan' | 'driver'>('plan');
  useEffect(() => { if (router.isReady) setView(router.query.view === 'driver' ? 'driver' : 'plan'); }, [router.isReady, router.query.view]);
  const [date, setDate] = useState(today());

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Routes</h1>
          <p className="muted">Put each driver&apos;s or technician&apos;s stops in a sensible order, then send it to their phone.</p>
        </div>
        <Segmented label="Routes view" value={view} onChange={(v) => { setView(v); router.replace({ query: v === 'driver' ? { view: 'driver' } : {} }, undefined, { shallow: true }); }}
          options={[{ value: 'plan', label: 'Plan routes' }, { value: 'driver', label: 'My route' }]} />
      </div>
      <div className={f.dayNav}>
        <button type="button" onClick={() => setDate(addDays(date, -1))} aria-label="Previous day"><Icon name="chevron-left" size={16} /></button>
        <button type="button" onClick={() => setDate(today())} disabled={date === today()}>Today</button>
        <button type="button" onClick={() => setDate(addDays(date, 1))} aria-label="Next day"><Icon name="chevron-right" size={16} /></button>
        <strong>{dayName(date)}</strong>
        <input type="date" aria-label="Go to day" value={date} onChange={(e) => e.target.value && setDate(e.target.value)} />
      </div>
      {view === 'plan' ? <Planner date={date} /> : <DriverView date={date} />}
    </div>
  );
}

// ---------------------------------------------------------------- planner

function Planner({ date }: { date: string }) {
  const [day, setDay] = useState<any>(null);
  const [error, setError] = useState('');
  const [undated, setUndated] = useState(true);
  const [routes, setRoutes] = useState<Record<string, string[]>>({});
  const [cfg, setCfg] = useState<Record<string, Cfg>>({});
  const [speed, setSpeed] = useState(40);
  const [ret, setRet] = useState(true);
  const [unknown, setUnknown] = useState(15);
  const [dirty, setDirty] = useState(false);
  const [dragging, setDragging] = useState<string | null>(null);
  const [over, setOver] = useState<{ list: string; before: string | null } | null>(null);
  const [clearing, setClearing] = useState<any>(null);
  const { busy, run } = useSubmit();

  const apply = (d: any) => {
    setDay(d);
    const st = d.settings || {};
    setSpeed(Number(st.avg_speed_kmh) || 40);
    setRet(st.return_to_base !== false);
    setUnknown(Number(st.unknown_leg_minutes ?? 15));
    const byId = new Map<string, any>(d.stops.map((x: any) => [x.id, x]));
    const plans = new Map<string, any>(d.plans.map((p: any) => [p.technician_id, p]));
    const next: Record<string, string[]> = { [UNASSIGNED]: [] };
    const nextCfg: Record<string, Cfg> = {};
    const placed = new Set<string>();
    for (const tech of d.technicians) {
      const plan = plans.get(tech.id);
      const saved: string[] = plan ? plan.job_ids.filter((id: string) => byId.get(id)?.technician_id === tech.id) : [];
      const rest = d.stops.filter((x: any) => x.technician_id === tech.id && !saved.includes(x.id))
        .sort((a: any, b: any) => (a.scheduled_min ?? 9999) - (b.scheduled_min ?? 9999)).map((x: any) => x.id);
      next[tech.id] = [...saved, ...rest];
      next[tech.id].forEach((id) => placed.add(id));
      const lat = plan?.start_lat ?? tech.home_lat; const lng = plan?.start_lng ?? tech.home_lng;
      nextCfg[tech.id] = {
        include: next[tech.id].length > 0 || (tech.works_today && !tech.away),
        start_label: plan?.start_label ?? tech.home_base ?? '',
        start_pos: lat != null && lng != null ? `${Number(lat)}, ${Number(lng)}` : '',
        start_min: plan?.start_min ?? tech.work_start_min ?? 480,
        end_min: plan?.end_min ?? tech.work_end_min ?? 1020,
        capacity: plan?.capacity ?? st.default_capacity ?? 8
      };
    }
    next[UNASSIGNED] = d.stops.filter((x: any) => !placed.has(x.id)).map((x: any) => x.id);
    setRoutes(next); setCfg(nextCfg); setDirty(false);
  };

  const load = async () => {
    try { apply(await rpc('field', 'route_day', { p_date: date, p_include_undated: undated })); setError(''); }
    catch (err: any) { setError(err.message); }
  };
  useEffect(() => { setDay(null); load(); }, [date, undated]);

  const byId = useMemo(() => new Map<string, any>((day?.stops || []).map((x: any) => [x.id, x])), [day]);
  const techs: any[] = day?.technicians || [];
  const canEdit = !!day?.can_edit;

  const lines = useMemo(() => {
    const out: Record<string, Timeline> = {};
    for (const tech of techs) {
      const c = cfg[tech.id]; if (!c) continue;
      out[tech.id] = timeline((routes[tech.id] || []).map((id) => byId.get(id)).filter(Boolean), parsePos(c.start_pos), c.start_min, speed, ret, unknown);
    }
    return out;
  }, [routes, cfg, speed, ret, unknown, byId, techs]);

  const allStops = Object.values(routes).flat().map((id) => byId.get(id)).filter(Boolean);
  const noPosition = allStops.filter((x: any) => !hasPos(x)).length;
  const totalViolations = Object.values(lines).reduce((n, l) => n + l.violations, 0);
  const totalKm = Object.values(lines).reduce((n, l) => n + l.km, 0);

  const setCfgField = (id: string, patch: Partial<Cfg>) => { setCfg((c) => ({ ...c, [id]: { ...c[id], ...patch } })); setDirty(true); };

  // Move one stop to a list, before another stop or at the end
  const move = (id: string, list: string, before: string | null) => {
    const stop = byId.get(id);
    if (!stop) return;
    if (stop.locked && list !== stop.technician_id) { toast.error('This stop is under way or done', { detail: 'It stays with the person doing it.' }); return; }
    setRoutes((r) => {
      const next: Record<string, string[]> = {};
      for (const key of Object.keys(r)) next[key] = r[key].filter((x) => x !== id);
      const target = [...(next[list] || [])];
      const at = before ? target.indexOf(before) : -1;
      if (at >= 0) target.splice(at, 0, id); else target.push(id);
      next[list] = target;
      return next;
    });
    if (list !== UNASSIGNED && cfg[list] && !cfg[list].include) setCfgField(list, { include: true });
    setDirty(true);
  };
  const shift = (list: string, id: string, by: number) => {
    const arr = routes[list] || []; const i = arr.indexOf(id); const j = i + by;
    if (i < 0 || j < 0 || j >= arr.length) return;
    move(id, list, by < 0 ? arr[j] : arr[j + 1] ?? null);
  };

  const onDrop = (event: DragEvent, list: string, before: string | null) => {
    event.preventDefault(); event.stopPropagation();
    const id = event.dataTransfer.getData('text/plain') || dragging;
    setOver(null); setDragging(null);
    if (id && id !== before) move(id, list, before);
  };

  const orderPayload = (tech: any, ids: string[]) => {
    const c = cfg[tech.id]; const pos = parsePos(c.start_pos);
    return {
      start_lat: pos?.[0] ?? null, start_lng: pos?.[1] ?? null, start_min: c.start_min, speed, return_to_base: ret, unknown_leg_minutes: unknown,
      stops: ids.map((id) => byId.get(id)).filter(Boolean).map((x: any) => ({
        id: x.id, lat: x.lat, lng: x.lng, minutes: x.minutes, win_from: x.win_from, win_to: x.win_to, area: x.area, locked: x.locked
      }))
    };
  };

  const optimise = async (techIds: string[], current: Record<string, string[]>) => {
    const results = await Promise.all(techIds.filter((id) => (current[id] || []).length > 1).map(async (id) => {
      const tech = techs.find((t) => t.id === id);
      const res = await rpc('field', 'route_order', { p_data: orderPayload(tech, current[id]) });
      return [id, res] as const;
    }));
    const next = { ...current };
    let saved = 0;
    for (const [id, res] of results) { next[id] = res.stops.map((x: any) => x.id); saved += Math.max(0, Number(res.saved_km) || 0); }
    return { next, saved };
  };

  const optimiseOne = (techId: string) => run(async () => {
    try {
      const { next, saved } = await optimise([techId], routes);
      setRoutes(next); setDirty(true);
      toast.success('Route reordered', { detail: saved > 0.05 ? `About ${saved.toFixed(1)} km shorter than before` : 'This order was already the shortest found' });
    } catch (err: any) { toast.error('Couldn’t reorder the route', { detail: err.message }); }
  });

  // Share waiting stops between the people included, nearest first, within capacity and hours, then order every route
  const autoPlan = () => run(async () => {
    const people = techs.filter((t) => cfg[t.id]?.include);
    if (!people.length) { toast.error('Choose who is working', { detail: 'Tick at least one driver or technician.' }); return; }
    const next: Record<string, string[]> = {};
    for (const key of Object.keys(routes)) next[key] = [...routes[key]];
    const waiting = next[UNASSIGNED].map((id) => byId.get(id)).filter(Boolean)
      .sort((a: any, b: any) => (a.win_to ?? 9999) - (b.win_to ?? 9999) || (a.priority === 'urgent' ? -1 : 0));
    const left: string[] = [];
    for (const stop of waiting) {
      let best: string | null = null; let bestScore = Infinity;
      for (const tech of people) {
        const c = cfg[tech.id]; const mine = (next[tech.id] || []).map((id) => byId.get(id)).filter(Boolean);
        if (mine.length >= c.capacity) continue;
        const load = mine.reduce((n: number, x: any) => n + (Number(x.minutes) || 0) + unknown, 0);
        if (load + Number(stop.minutes || 0) > c.end_min - c.start_min) continue;
        const skills: string[] = tech.skills || []; const need: string[] = stop.required_skills || [];
        const skillMiss = need.some((k) => !skills.includes(k)) ? 500 : 0;
        let score: number;
        if (hasPos(stop)) {
          const pts: [number, number][] = mine.filter(hasPos).map((x: any) => [Number(x.lat), Number(x.lng)]);
          const home = parsePos(c.start_pos); if (home) pts.push(home);
          score = pts.length ? Math.min(...pts.map((p) => hav(p[0], p[1], Number(stop.lat), Number(stop.lng)))) : 200;
        } else {
          score = mine.some((x: any) => x.area === stop.area) ? 0 : 100;
        }
        score += skillMiss + load / 600;
        if (score < bestScore) { bestScore = score; best = tech.id; }
      }
      if (best) next[best].push(stop.id); else left.push(stop.id);
    }
    next[UNASSIGNED] = left;
    try {
      const { next: ordered } = await optimise(people.map((t) => t.id), next);
      setRoutes(ordered); setDirty(true);
      toast.success('Routes planned', { detail: left.length ? `${left.length} ${left.length === 1 ? 'stop didn’t' : 'stops didn’t'} fit anyone’s capacity or hours` : 'Every waiting stop has a place. Check, then save.' });
    } catch (err: any) { toast.error('Couldn’t plan the routes', { detail: err.message }); }
  });

  const save = () => run(async () => {
    for (const tech of techs) {
      const l = lines[tech.id]; if (!l) continue;
      const late = l.legs.find((x) => x.start > 1439 && !byId.get(x.id)?.locked);
      if (late) { toast.error(`${tech.name}’s route runs past midnight`, { detail: 'Move some stops to someone else or another day.' }); return; }
    }
    const original = new Map<string, any>((day?.stops || []).map((x: any) => [x.id, x]));
    const payload = {
      routes: techs.map((tech) => {
        const c = cfg[tech.id]; const pos = parsePos(c.start_pos); const l = lines[tech.id];
        const ids = routes[tech.id] || [];
        return {
          technician_id: tech.id, start_label: c.start_label, start_lat: pos?.[0] ?? null, start_lng: pos?.[1] ?? null,
          start_min: c.start_min, end_min: c.end_min, capacity: c.capacity, avg_speed_kmh: speed, return_to_base: ret,
          method: ids.every((id) => hasPos(byId.get(id))) ? 'distance' : ids.some((id) => hasPos(byId.get(id))) ? 'mixed' : 'area',
          total_km: Math.round(l.km * 100) / 100, total_minutes: Math.round(l.finish - c.start_min),
          stops: ids.map((id, i) => ({ job_id: id, start_min: Math.round(l.legs[i].start), minutes: byId.get(id)?.minutes, leg_km: l.legs[i].leg_km == null ? null : Math.round(l.legs[i].leg_km! * 100) / 100, violated: l.legs[i].violated }))
        };
      }),
      unassign: (routes[UNASSIGNED] || []).filter((id) => original.get(id)?.technician_id && original.get(id)?.status === 'scheduled')
    };
    try {
      const res = await rpc('field', 'route_save', { p_date: date, p_data: payload });
      apply(res.day);
      const parts = [`${res.scheduled} booked or moved`, res.unchanged ? `${res.unchanged} unchanged` : '', res.unassigned ? `${res.unassigned} back in the queue` : ''].filter(Boolean);
      toast.success('Routes saved', { detail: parts.join(' · ') + (res.warnings.length ? `. ${res.warnings.length} overlap with other bookings, check Dispatch.` : '') });
    } catch (err: any) { toast.error('Couldn’t save the routes', { detail: err.message }); }
  });

  const saveDefaults = () => run(async () => {
    try {
      await rpc('field', 'route_save_settings', { p_data: { avg_speed_kmh: speed, return_to_base: ret, default_capacity: day?.settings?.default_capacity ?? 8, unknown_leg_minutes: unknown } });
      toast.success('Saved as the company default');
    } catch (err: any) { toast.error('Couldn’t save the default', { detail: err.message }); }
  });

  const clearSaved = () => run(async () => {
    try {
      await rpc('field', 'route_delete', { p_plan: clearing.id });
      toast.success('Saved order removed', { detail: 'The jobs keep their driver and time.' });
      setClearing(null); load();
    } catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
  });

  if (error) return <ErrorNotice title="Couldn’t load the day" message={error} onRetry={load} />;
  if (!day) return <div className="card" aria-hidden="true" style={{ display: 'grid', gap: 12 }}>{[0, 1, 2].map((n) => <Skeleton key={n} height={72} />)}</div>;
  if (!techs.length) {
    return <div className="card"><EmptyState icon="team" title="No drivers or technicians yet" line="Add the people who go out. Each one gets a route here."
      action={{ label: 'Add a technician', href: '/dashboard/field/settings?tab=technicians' }} /></div>;
  }

  const renderStop = (id: string, list: string, index: number, leg?: Leg) => {
    const stop = byId.get(id); if (!stop) return null;
    const isRoute = list !== UNASSIGNED;
    return (
      <div key={id}>
        {isRoute && leg && index > 0 && (
          <div className={s.leg}>{leg.leg_km != null ? `${leg.leg_km.toFixed(1)} km · ${duration(leg.travel)} drive` : `No map position, ${unknown} min allowed`}{leg.wait > 0.5 ? ` · wait ${duration(leg.wait)}` : ''}</div>
        )}
        {isRoute && leg && index === 0 && (
          <div className={s.leg}>{leg.leg_km != null ? `${leg.leg_km.toFixed(1)} km from the start · ${duration(leg.travel)} drive` : hasPos(stop) ? 'No start point set' : `No map position, ${unknown} min allowed`}{leg.wait > 0.5 ? ` · wait ${duration(leg.wait)}` : ''}</div>
        )}
        <div className={`${s.stop} ${leg?.violated ? s.bad : ''} ${stop.locked ? s.locked : ''} ${over?.list === list && over.before === id ? s.dropBefore : ''}`}
          draggable={canEdit && !stop.locked}
          onDragStart={(e) => { e.dataTransfer.setData('text/plain', id); e.dataTransfer.effectAllowed = 'move'; setDragging(id); }}
          onDragEnd={() => { setDragging(null); setOver(null); }}
          onDragOver={(e) => { if (!dragging) return; e.preventDefault(); e.stopPropagation(); if (over?.list !== list || over.before !== id) setOver({ list, before: id }); }}
          onDrop={(e) => onDrop(e, list, id)}>
          <span className={s.seq} aria-hidden="true">{isRoute ? index + 1 : <Icon name="clock" size={12} />}</span>
          <div className={s.stopMain}>
            <strong><Link href={`/dashboard/field/jobs/${id}`}>{stop.customer_name}</Link></strong>
            <span className="muted small">#{stop.number} {stop.title}</span>
            <div className={s.stopMeta}>
              {leg && <span><b>{hhmm(leg.start)}</b> to {hhmm(leg.end)}</span>}
              {!leg && <span>{duration(stop.minutes)}</span>}
              {windowText(stop) && <span>{windowText(stop)}</span>}
              <span>{stop.address || 'No address'}{!hasPos(stop) && stop.address ? ` · area ${stop.area}` : ''}</span>
              {!hasPos(stop) && <span className={s.warnText}>No map position</span>}
              {leg?.violated && <span className={s.flag}>Misses its window{leg.late > 0.5 ? ` by ${duration(leg.late)}` : ''}</span>}
              {stop.locked && <JobStatus status={stop.status} />}
            </div>
          </div>
          {canEdit && !stop.locked && (
            <div className={s.stopTools}>
              {isRoute && <button type="button" className={`small ${s.iconBtn}`} onClick={() => shift(list, id, -1)} disabled={index === 0} aria-label={`Move ${stop.customer_name} earlier`}><span style={{ display: 'inline-flex', transform: 'rotate(180deg)' }}><Icon name="chevron-down" size={14} /></span></button>}
              {isRoute && <button type="button" className={`small ${s.iconBtn}`} onClick={() => shift(list, id, 1)} disabled={index === (routes[list] || []).length - 1} aria-label={`Move ${stop.customer_name} later`}><Icon name="chevron-down" size={14} /></button>}
              <select aria-label={`Who does ${stop.customer_name}`} value={list} onChange={(e) => move(id, e.target.value, null)}>
                <option value={UNASSIGNED}>Not on a route</option>
                {techs.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
              </select>
            </div>
          )}
        </div>
      </div>
    );
  };

  const listProps = (list: string) => ({
    className: `${s.list} ${over?.list === list && over.before === null ? s.over : ''}`,
    onDragOver: (e: DragEvent) => { if (!dragging) return; e.preventDefault(); if (over?.list !== list || over.before !== null) setOver({ list, before: null }); },
    onDrop: (e: DragEvent) => onDrop(e, list, null)
  });

  const waiting = routes[UNASSIGNED] || [];

  return (
    <>
      <div className="card" style={{ display: 'grid', gap: 12, padding: 'var(--s-4)' }}>
        <div className={s.setup}>
          <label>Average speed (km/h)<input type="number" min={5} max={130} value={speed} onChange={(e) => { setSpeed(Math.max(5, Math.min(130, Number(e.target.value) || 40))); setDirty(true); }} /></label>
          <label>Minutes allowed per stop with no map position<input type="number" min={0} max={120} value={unknown} onChange={(e) => { setUnknown(Math.max(0, Math.min(120, Number(e.target.value) || 0))); setDirty(true); }} /></label>
          <label style={{ alignSelf: 'end', display: 'flex', gap: 8, alignItems: 'center', color: 'var(--text)', fontSize: 'var(--text-sm)' }}>
            <input type="checkbox" checked={ret} onChange={(e) => { setRet(e.target.checked); setDirty(true); }} style={{ width: 'auto' }} /> Back to the start at the end
          </label>
          <label style={{ alignSelf: 'end', display: 'flex', gap: 8, alignItems: 'center', color: 'var(--text)', fontSize: 'var(--text-sm)' }}>
            <input type="checkbox" checked={undated} onChange={(e) => setUndated(e.target.checked)} style={{ width: 'auto' }} /> Include waiting jobs with no date
          </label>
        </div>
        <div className={s.routeHead}>
          <span className={s.routeTotals} role="status" aria-live="polite">
            <span><b>{allStops.length}</b> stops</span>
            <span><b>{totalKm.toFixed(1)}</b> km straight line</span>
            <span><b>{waiting.length}</b> not on a route</span>
            {totalViolations > 0 && <span className={s.flag}>{totalViolations} {totalViolations === 1 ? 'window missed' : 'windows missed'}</span>}
            {dirty && <span className={s.warnText}>Not saved yet</span>}
          </span>
          {canEdit && (
            <div className={s.routeActions}>
              {day.is_manager && <button type="button" onClick={saveDefaults} disabled={busy}>Save speed as default</button>}
              <button type="button" onClick={autoPlan} disabled={busy || (!waiting.length && !allStops.length)}><Icon name="sparkle" size={16} /> Auto plan</button>
              <button type="button" className="primary" onClick={save} disabled={busy || !dirty}>Save routes</button>
            </div>
          )}
        </div>
        {noPosition > 0 && (
          <div className={`${f.callout} ${f.calloutWarn}`}>
            <Icon name="info" size={16} />
            <span>{noPosition} {noPosition === 1 ? 'stop has' : 'stops have'} no map position (latitude and longitude), so {noPosition === 1 ? 'it is' : 'they are'} grouped by postcode or area and put after the mapped stops, with {unknown} minutes allowed for each drive. Add the position on the job for a distance-based order.</span>
          </div>
        )}
        <p className="muted small" style={{ margin: 0 }}>Distances are straight lines between stops and times use the average speed, so real driving will be a little longer. Drag a stop to reorder it or onto someone else&apos;s route, or use the arrows and the menu.</p>
      </div>

      <div className={s.board}>
        <div className={s.routes}>
          {techs.map((tech) => {
            const c = cfg[tech.id]; const l = lines[tech.id]; const ids = routes[tech.id] || [];
            if (!c || !l) return null;
            const plan = day.plans.find((p: any) => p.technician_id === tech.id);
            const overtime = ids.length > 0 && l.finish > c.end_min;
            return (
              <section key={tech.id} className={`card ${s.route}`} aria-label={`${tech.name}’s route`}>
                <div className={s.routeHead}>
                  <div className={s.routeName}>
                    <Avatar name={tech.name} size={32} />
                    <div>
                      <strong>{tech.name}</strong>
                      <div className="muted small">{tech.away || (!tech.works_today ? 'Doesn’t usually work on this day' : `${hhmm(tech.work_start_min)} to ${hhmm(tech.work_end_min)}`)}{plan ? ` · saved ${new Date(plan.saved_at).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })}` : ''}</div>
                    </div>
                  </div>
                  <span className={s.routeTotals}>
                    <span><b>{ids.length}</b> of {c.capacity} stops</span>
                    <span><b>{l.km.toFixed(1)}</b> km</span>
                    {ids.length > 0 && <span>Finish about <b>{hhmm(l.finish)}</b></span>}
                    {l.violations > 0 && <span className={s.flag}>{l.violations} {l.violations === 1 ? 'window missed' : 'windows missed'}</span>}
                    {ids.length > c.capacity && <span className={s.flag}>Over capacity</span>}
                    {overtime && <span className={s.warnText}>Runs past {hhmm(c.end_min)}</span>}
                  </span>
                </div>
                {canEdit && (
                  <div className={s.setup}>
                    <label style={{ alignSelf: 'end', display: 'flex', gap: 8, alignItems: 'center', color: 'var(--text)', fontSize: 'var(--text-sm)' }}>
                      <input type="checkbox" checked={c.include} onChange={(e) => setCfgField(tech.id, { include: e.target.checked })} style={{ width: 'auto' }} /> Working this day
                    </label>
                    <label className={s.wide}>Start from<input value={c.start_label} maxLength={200} placeholder="Depot or home" onChange={(e) => setCfgField(tech.id, { start_label: e.target.value })} /></label>
                    <label className={s.wide}>Start position (latitude, longitude)<input value={c.start_pos} placeholder="51.5007, -0.1246" inputMode="decimal"
                      aria-invalid={!!c.start_pos && !parsePos(c.start_pos)} onChange={(e) => setCfgField(tech.id, { start_pos: e.target.value })} /></label>
                    <label>Starts<input type="time" value={fromMin(c.start_min)} onChange={(e) => e.target.value && setCfgField(tech.id, { start_min: toMin(e.target.value) })} /></label>
                    <label>Finishes<input type="time" value={fromMin(c.end_min)} onChange={(e) => e.target.value && setCfgField(tech.id, { end_min: Math.max(toMin(e.target.value), c.start_min + 15) })} /></label>
                    <label>Most stops<input type="number" min={1} max={100} value={c.capacity} onChange={(e) => setCfgField(tech.id, { capacity: Math.max(1, Math.min(100, Number(e.target.value) || 1)) })} /></label>
                  </div>
                )}
                <div {...listProps(tech.id)}>
                  {ids.length === 0 ? <div className={s.empty}>No stops. Drag one here or use Auto plan.</div> : ids.map((id, i) => renderStop(id, tech.id, i, l.legs[i]))}
                  {ids.length > 0 && ret && parsePos(c.start_pos) && <div className={s.leg}>Then back to {c.start_label || 'the start'}</div>}
                </div>
                {canEdit && (
                  <div className={s.routeActions}>
                    <button type="button" className="small" onClick={() => optimiseOne(tech.id)} disabled={busy || ids.length < 2}>Optimise order</button>
                    <Link className="button small" href={`/dashboard/field/routes?view=driver&tech=${tech.id}&date=${date}`}>Driver view</Link>
                    {plan && <button type="button" className="small" onClick={() => setClearing({ ...plan, name: tech.name })} disabled={busy}>Remove saved order</button>}
                  </div>
                )}
              </section>
            );
          })}
        </div>

        <aside className={s.aside} aria-label="Not on a route">
          <div className={f.queueHead}><h2>Not on a route</h2><span className={`muted ${f.num}`}>{waiting.length}</span></div>
          <div {...listProps(UNASSIGNED)}>
            {waiting.length === 0 ? <div className={s.empty}>Every stop is on a route.</div> : waiting.map((id, i) => renderStop(id, UNASSIGNED, i))}
          </div>
          {waiting.some((id) => byId.get(id)?.technician_id) && <p className="muted small" style={{ margin: 0 }}>Booked stops moved here go back to the Dispatch queue when you save.</p>}
        </aside>
      </div>

      {clearing && (
        <Modal title="Remove the saved order?" onClose={() => setClearing(null)}>
          <p>The saved order for {clearing.name} on {dayName(date)} will be removed. The jobs keep their driver and booked times.</p>
          <div className="modal-actions" style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
            <button type="button" onClick={() => setClearing(null)}>Keep it</button>
            <button type="button" className="danger" onClick={clearSaved} disabled={busy}>Remove</button>
          </div>
        </Modal>
      )}
    </>
  );
}

// ---------------------------------------------------------------- driver view

const directions = (stop: any) => hasPos(stop)
  ? `https://www.google.com/maps/dir/?api=1&destination=${Number(stop.lat)},${Number(stop.lng)}`
  : stop.address ? mapsLink(stop.address) : null;

// Google Maps takes up to 9 stops between start and end, so a longer day is split into legs
function wholeRoute(start: any, stops: any[]) {
  const point = (x: any) => (hasPos(x) ? `${Number(x.lat)},${Number(x.lng)}` : x.address ? encodeURIComponent(x.address) : null);
  const pts = stops.filter((x) => x.status !== 'completed').map(point).filter(Boolean) as string[];
  const origin = start?.lat != null && start?.lng != null ? `${Number(start.lat)},${Number(start.lng)}` : null;
  const links: string[] = [];
  for (let i = 0; i < pts.length; i += 10) {
    const chunk = pts.slice(i, i + 10);
    const from = i === 0 ? origin : pts[i - 1];
    const dest = chunk[chunk.length - 1];
    const way = chunk.slice(0, -1).join('%7C');
    links.push(`https://www.google.com/maps/dir/?api=1${from ? `&origin=${from}` : ''}&destination=${dest}${way ? `&waypoints=${way}` : ''}&travelmode=driving`);
  }
  return links;
}

function DriverView({ date: pageDate }: { date: string }) {
  const router = useRouter();
  const [tech, setTech] = useState<string>('');
  const [date, setDate] = useState(pageDate);
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  useEffect(() => { setDate(pageDate); }, [pageDate]);
  useEffect(() => {
    if (!router.isReady) return;
    if (typeof router.query.tech === 'string') setTech(router.query.tech);
    if (typeof router.query.date === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(router.query.date)) setDate(router.query.date);
  }, [router.isReady, router.query.tech, router.query.date]);

  const load = async () => {
    try { setData(await rpc('field', 'my_route', { p_date: date, p_tech: tech || null })); setError(''); }
    catch (err: any) { setError(err.message); }
  };
  useEffect(() => { setData(null); load(); }, [date, tech]);

  if (error) return <ErrorNotice title="Couldn’t load the route" message={error} onRetry={load} />;
  if (!data) return <div className="stack" aria-hidden="true">{[0, 1, 2].map((n) => <Skeleton key={n} height={110} />)}</div>;

  const stops: any[] = data.stops || [];
  const left = stops.filter((x) => x.status !== 'completed');
  const legs = wholeRoute(data.start, stops);
  const time = (iso?: string | null) => (iso ? new Date(iso).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' }) : '');

  return (
    <div className={s.driver}>
      {data.is_manager && data.technicians.length > 0 && (
        <label className="small muted" style={{ display: 'grid', gap: 4 }}>Whose route
          <select value={tech || data.technician?.id || ''} onChange={(e) => setTech(e.target.value)}>
            {!data.technician && <option value="">Choose a person</option>}
            {data.technicians.map((t: any) => <option key={t.id} value={t.id}>{t.name}</option>)}
          </select>
        </label>
      )}
      {!data.technician ? (
        <div className="card"><EmptyState icon="field" title="You aren’t set up as a driver yet" line="Ask an admin to add you under Field service, Settings." /></div>
      ) : stops.length === 0 ? (
        <div className="card"><EmptyState tone="done" icon="field" title="No stops on this day" line={`${data.technician.name} has nothing booked for ${dayName(date).toLowerCase()}.`} action={{ label: 'Check again', onClick: load }} /></div>
      ) : (
        <>
          <p style={{ margin: 0, fontWeight: 600 }} role="status">
            {data.technician.name}: {left.length} of {stops.length} {stops.length === 1 ? 'stop' : 'stops'} to go
            {data.total_km != null ? ` · about ${Number(data.total_km).toFixed(1)} km` : ''}
          </p>
          {!data.saved && <div className={f.callout}><Icon name="info" size={16} /><span>No route has been saved for this day, so stops are in booked time order.</span></div>}
          {data.start?.label && <p className="muted small" style={{ margin: 0 }}>Start from {data.start.label}</p>}
          {legs.length > 0 && (
            <div className={s.dLinks}>
              {legs.map((href, i) => (
                <a key={href} className={i === 0 ? s.primaryLink : ''} href={href} target="_blank" rel="noopener noreferrer">
                  <Icon name="external" size={14} /> {legs.length === 1 ? 'Whole route in Google Maps' : `Stops ${i * 10 + 1} to ${Math.min(left.length, i * 10 + 10)} in Google Maps`}
                </a>
              ))}
            </div>
          )}
          {stops.map((stop, i) => {
            const href = directions(stop);
            return (
              <div key={stop.id} className={`card ${s.dStop} ${stop.status === 'completed' ? s.done : ''}`}>
                <div className={s.dTop}>
                  <span className={s.seq}>{i + 1}</span>
                  <div style={{ display: 'grid', gap: 4, minWidth: 0 }}>
                    <span className={s.dTime}>{stop.start_min != null ? hhmm(stop.start_min) : ''}</span>
                    <strong>{stop.customer_name}</strong>
                    <span className="muted small">#{stop.number} {stop.title} · {duration(stop.minutes)}</span>
                    {stop.address && <span className="small">{stop.address}</span>}
                    {(stop.window_start || stop.window_end) && <span className="small muted">Customer window {time(stop.window_start) || 'any time'} to {time(stop.window_end) || 'any time'}</span>}
                    {stop.violated && <span className={`small ${s.flag}`}>Planned outside the customer&apos;s window</span>}
                    <span><JobStatus status={stop.status} /></span>
                  </div>
                </div>
                <div className={s.dLinks}>
                  {href && stop.status !== 'completed' && <a className={s.primaryLink} href={href} target="_blank" rel="noopener noreferrer"><Icon name="external" size={14} /> Open in Google Maps</a>}
                  {stop.customer_phone && <a href={`tel:${stop.customer_phone}`}><Icon name="contact" size={14} /> Call</a>}
                  <Link href={`/dashboard/field/jobs/${stop.id}`}>Open job</Link>
                </div>
              </div>
            );
          })}
        </>
      )}
    </div>
  );
}
