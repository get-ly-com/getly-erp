import { useMemo, useState } from 'react';
import type { ReactNode } from 'react';
import Icon from '@/components/Icon';
import { formatDate } from '@/lib/api';
import { daysUntil, toneFor } from '@/lib/screenDesign';
import type { DField } from '@/lib/screenDesign';
import { dateOf, inRange, isLate, resultTone, severityRank, stageOf, summarise } from '@/lib/screenPatterns';
import type { FullDesign, PView, Rec } from '@/lib/screenPatterns';
import p from '@/styles/screenPatterns.module.css';

// The 14 list layouts, summary strip, drawer blocks and form for the 50 record patterns.
// Visual rules live in screenPatterns.module.css: monochrome, colour only for status, hairlines, dense rows.

type Rt = { name: string; link: string; fields: DField[] };
const cx = (...c: (string | false | null | undefined)[]) => c.filter(Boolean).join(' ');
const fieldOf = (rt: Rt, k: string | null) => (k ? rt.fields.find((f) => f.key === k) : undefined);
// Countdown ring fill: expired is a full red ring; otherwise the share of the term used, or days left out of a year.
const ringFill = (left: number | null, pct?: number | null) => (left != null && left < 0 ? 100 : pct ?? (left == null ? 0 : Math.max(0, Math.min(100, (left / 365) * 100))));
const toneCls = (t: string) => (t === 'good' ? p.good : t === 'bad' ? p.bad : t === 'warn' ? p.warn : '');

export function show(f: DField | undefined, v: any): string {
  if (!f || v === null || v === undefined || v === '') return '—';
  if (f.type === 'check') return v ? 'Yes' : 'No';
  if (f.type === 'date') return formatDate(v);
  if (f.type === 'datetime') { const d = new Date(String(v)); return isNaN(d.getTime()) ? String(v) : d.toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }); }
  if (f.type === 'number') { const n = Number(v); return isFinite(n) ? n.toLocaleString() : String(v); }
  return String(v);
}

const STATUS: Record<string, string> = { open: 'Open', done: 'Done', failed: 'Failed', cancelled: 'Cancelled' };
export function StatusDot({ r }: { r: Rec }) {
  const late = isLate(r);
  const t = late || r.status === 'failed' ? 'bad' : r.status === 'done' ? 'good' : r.status === 'cancelled' ? '' : '';
  return <span className={cx(p.dot, toneCls(t), r.status === 'open' && !late && p.hollow)}>{late ? 'Past due' : STATUS[r.status] || r.status}{r.locked ? ' · Signed' : ''}</span>;
}
export function Chip({ f, v }: { f?: DField; v: any }) {
  if (v === null || v === undefined || v === '') return <span className={p.mute}>—</span>;
  const t = toneFor(v);
  return t ? <span className={cx(p.dot, toneCls(t))}>{String(v)}</span> : <span className={p.tag}>{show(f, v)}</span>;
}

function cell(rt: Rt, d: FullDesign, r: Rec, k: string) {
  const f = fieldOf(rt, k);
  const v = r.data?.[k];
  if (f?.type === 'select' && d.chipKeys.includes(k)) return <Chip f={f} v={v} />;
  return show(f, v);
}
const headline = (rt: Rt, d: FullDesign, r: Rec) => (d.titleKey && r.data?.[d.titleKey] != null && r.data[d.titleKey] !== '' ? show(fieldOf(rt, d.titleKey), r.data[d.titleKey]) : r.title || r.item || r.customer || r.number);
const who = (rt: Rt, d: FullDesign, r: Rec) => [d.partyKey && d.partyKey !== d.titleKey ? r.data?.[d.partyKey] : null, rt.link === 'item' ? r.item : r.customer].filter(Boolean).join(' · ');

// ---------- summary strip ----------
export function SummaryStrip({ rows, d, rt }: { rows: Rec[]; d: FullDesign; rt: Rt }) {
  const items = summarise(rows, d, fieldOf(rt, d.metricKey)?.label || '');
  if (!items.length) return null;
  return (
    <dl className={p.sum} aria-label="Summary">
      {items.map((s) => (
        <div key={s.label} className={s.tone === 'bad' ? p.tbad : s.tone === 'warn' ? p.twarn : s.tone === 'good' ? p.tgood : undefined}>
          <dt>{s.label}</dt><dd>{s.value}</dd>{s.sub && <span className={p.sub}>{s.sub}</span>}
        </div>))}
    </dl>
  );
}

// ---------- sorting + grouping ----------
function arrange(rows: Rec[], d: FullDesign) {
  const s = d.pattern.list.sort;
  const out = [...rows];
  const metric = (r: Rec) => Number(d.metricKey ? r.data?.[d.metricKey] : NaN) || 0;
  const expiry = (r: Rec) => daysUntil(d.archetype === 'agreement' ? (d.endKey && r.data?.[d.endKey]) : (d.dateKey && r.data?.[d.dateKey])) ?? 99999;
  if (s === 'oldest') out.sort((a, b) => dateOf(a, d).localeCompare(dateOf(b, d)));
  else if (s === 'due') out.sort((a, b) => String(a.due_on || '9999').localeCompare(String(b.due_on || '9999')));
  else if (s === 'expiry') out.sort((a, b) => expiry(a) - expiry(b));
  else if (s === 'severity') out.sort((a, b) => severityRank(b, d) - severityRank(a, d) || dateOf(b, d).localeCompare(dateOf(a, d)));
  else if (s === 'metric_desc') out.sort((a, b) => metric(b) - metric(a));
  else out.sort((a, b) => dateOf(b, d).localeCompare(dateOf(a, d)) || b.created_at.localeCompare(a.created_at));
  return out;
}
function groupKey(r: Rec, d: FullDesign, rt: Rt, by: string): string {
  const day = dateOf(r, d);
  if (by === 'day') return day;
  if (by === 'week') { const x = new Date(day + 'T00:00:00'); x.setDate(x.getDate() - ((x.getDay() + 6) % 7)); return `Week of ${x.toLocaleDateString(undefined, { day: 'numeric', month: 'short' })}`; }
  if (by === 'month') return new Date(day + 'T00:00:00').toLocaleDateString(undefined, { month: 'long', year: 'numeric' });
  if (by === 'status') return isLate(r) ? 'Past due' : STATUS[r.status];
  if (by === 'severity') return d.severityKey ? String(r.data?.[d.severityKey] || 'Not rated') : '';
  if (by === 'result') return d.resultKey ? String(r.data?.[d.resultKey] || 'No result') : (STATUS[r.status]);
  if (by === 'party') return String((d.partyKey && r.data?.[d.partyKey]) || r.customer || r.item || 'Unassigned');
  if (by === 'title') return String(headline(rt, d, r));
  return '';
}
function groups(rows: Rec[], d: FullDesign, rt: Rt, by = d.pattern.list.groupBy): [string, Rec[]][] {
  if (!by || by === 'none') return [['', rows]];
  const m = new Map<string, Rec[]>();
  for (const r of rows) { const k = groupKey(r, d, rt, by); if (!m.has(k)) m.set(k, []); m.get(k)!.push(r); }
  const out = Array.from(m.entries());
  // Status groups lead with what needs doing: overdue, open, then finished, then cancelled.
  if (by === 'status') { const rank = (k: string) => { const i = ['Past due', STATUS.open, STATUS.done].indexOf(k); return i < 0 ? 9 : i; }; out.sort((a, b) => rank(a[0]) - rank(b[0])); }
  return out;
}
const dayLabel = (k: string) => {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(k)) return k;
  const n = daysUntil(k);
  const base = new Date(k + 'T00:00:00').toLocaleDateString(undefined, { weekday: 'short', day: 'numeric', month: 'short' });
  return n === 0 ? `Today · ${base}` : n === 1 ? `Tomorrow · ${base}` : n === -1 ? `Yesterday · ${base}` : base;
};

const open = (fn: () => void) => ({ onClick: fn, onKeyDown: (e: any) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); fn(); } }, tabIndex: 0 });

// ---------- views ----------
type VP = { rows: Rec[]; rt: Rt; d: FullDesign; onOpen: (id: string) => void };

function TableView({ rows, rt, d, onOpen, ledger, gauge }: VP & { ledger?: boolean; gauge?: boolean }) {
  // day group headers already carry the date, so the date column goes
  const cols = d.columns.filter((k) => !(gauge && (k === d.targetKey || k === d.metricKey)) && !(d.pattern.list.groupBy === 'day' && k === d.dateKey));
  const mf = fieldOf(rt, d.metricKey);
  let running = 0;
  const ordered = ledger ? [...rows].sort((a, b) => dateOf(a, d).localeCompare(dateOf(b, d))) : rows;
  const totals = new Map<string, number>();
  if (ledger) for (const r of ordered) { running += Number(r.data?.[d.metricKey!]) || 0; totals.set(r.id, running); }
  const shown = ledger ? [...ordered].reverse() : ordered;
  const gs = groups(shown, d, rt);
  const span = cols.length + 2 + (ledger ? 1 : 0) + (gauge ? 1 : 0);
  return (
    <div className={cx(p.box, p.wrapX)}>
      <table className={p.t}>
        <thead><tr><th>No.</th>{cols.map((k, i) => <th key={k} className={cx(fieldOf(rt, k)?.type === 'number' && p.num, i > 1 && p.lo)}>{fieldOf(rt, k)?.label}</th>)}
          {gauge && <th>{mf?.label || 'Actual'} vs {fieldOf(rt, d.targetKey)?.label || 'target'}</th>}
          {ledger && <th className={p.num}>Running total</th>}<th>Status</th></tr></thead>
        <tbody>{gs.map(([g, list]) => [
          g ? <tr key={`g-${g}`} className={p.gh}><td colSpan={span}>{dayLabel(g)} <span className={p.mute}>· {list.length}</span></td></tr> : null,
          ...list.map((r) => (
            <tr key={r.id} {...open(() => onOpen(r.id))} aria-label={`Open ${r.number}`}>
              <td><span className={p.strong}>{r.number}</span></td>
              {cols.map((k, i) => <td key={k} className={cx(fieldOf(rt, k)?.type === 'number' && p.num, i > 1 && p.lo, p.ellip)}>{cell(rt, d, r, k)}</td>)}
              {gauge && <td><GaugeBar r={r} d={d} /></td>}
              {ledger && <td className={p.num}><span className={p.strong}>{(totals.get(r.id) || 0).toLocaleString()}</span></td>}
              <td><StatusDot r={r} /></td>
            </tr>))])}</tbody>
      </table>
    </div>
  );
}

function GaugeBar({ r, d }: { r: Rec; d: FullDesign }) {
  const a = Number(d.metricKey ? r.data?.[d.metricKey] : NaN), t = Number(d.targetKey ? r.data?.[d.targetKey] : NaN);
  if (!isFinite(a)) return <span className={p.mute}>—</span>;
  if (!isFinite(t) || t <= 0) return <span className={p.num}>{a.toLocaleString()}</span>;
  const max = Math.max(a, t) * 1.1, ok = a >= t;
  return (
    <div style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
      <div className={p.gauge} style={{ flex: 1 }} role="img" aria-label={`${a} of ${t}`}><i className={ok ? p.good : p.bad} style={{ width: `${(a / max) * 100}%` }} /><u style={{ left: `${(t / max) * 100}%` }} /></div>
      <span className={p.num} style={{ minWidth: 70 }}>{a.toLocaleString()} / {t.toLocaleString()}</span>
    </div>
  );
}

function ChartView(props: VP) {
  const { rows, rt, d } = props;
  const pts = [...rows].filter((r) => isFinite(Number(r.data?.[d.metricKey!]))).sort((a, b) => dateOf(a, d).localeCompare(dateOf(b, d))).slice(-60);
  const vals = pts.map((r) => Number(r.data![d.metricKey!]));
  const lo = d.minKey ? pts.map((r) => Number(r.data?.[d.minKey!])).find(isFinite) : undefined;
  const hi = d.maxKey && d.maxKey !== d.metricKey ? pts.map((r) => Number(r.data?.[d.maxKey!])).find(isFinite) : undefined;
  const all = [...vals, ...(lo != null ? [lo] : []), ...(hi != null ? [hi] : [])];
  const min = Math.min(...all), max = Math.max(...all), span = max - min || 1;
  const y = (v: number) => 112 - ((v - min) / span) * 104;
  const x = (i: number) => (vals.length < 2 ? 50 : (i / (vals.length - 1)) * 100);
  const last = vals[vals.length - 1];
  const mf = fieldOf(rt, d.metricKey);
  return (
    <div className={p.box}>
      {vals.length >= 2 && (
        <div className={p.chart}>
          <div className={p.chartHead}><span>{mf?.label} · last {vals.length}</span><span><strong>{last.toLocaleString()}</strong> latest</span></div>
          <svg viewBox="0 0 100 120" preserveAspectRatio="none" role="img" aria-label={`${mf?.label} trend, latest ${last}`}>
            {hi != null && <line x1="0" x2="100" y1={y(hi)} y2={y(hi)} stroke="var(--danger)" strokeDasharray="2 2" vectorEffect="non-scaling-stroke" strokeWidth="1" />}
            {lo != null && <line x1="0" x2="100" y1={y(lo)} y2={y(lo)} stroke="var(--warn)" strokeDasharray="2 2" vectorEffect="non-scaling-stroke" strokeWidth="1" />}
            <polyline fill="none" stroke="currentColor" strokeWidth="1.5" vectorEffect="non-scaling-stroke" points={vals.map((v, i) => `${x(i)},${y(v)}`).join(' ')} />
            {vals.map((v, i) => { const r = inRange(pts[i], d); return r === false ? <circle key={i} cx={x(i)} cy={y(v)} r="1.6" fill="var(--danger)" /> : null; })}
          </svg>
        </div>
      )}
      <TableBare {...props} />
    </div>
  );
}
function TableBare(props: VP) { return <div style={{ margin: -1 }}><TableView {...props} /></div>; }

function AgendaView({ rows, rt, d, onOpen }: VP) {
  // Calendly order: today and upcoming first (soonest at top), then past days (latest first).
  const t = new Date().toISOString().slice(0, 10);
  const timeOf = (r: Rec) => String((d.dateKey && r.data?.[d.dateKey]) || '');
  const up = rows.filter((r) => dateOf(r, d) >= t).sort((a, b) => dateOf(a, d).localeCompare(dateOf(b, d)) || timeOf(a).localeCompare(timeOf(b)));
  const past = rows.filter((r) => dateOf(r, d) < t).sort((a, b) => dateOf(b, d).localeCompare(dateOf(a, d)) || timeOf(a).localeCompare(timeOf(b)));
  const gs = groups([...up, ...past], d, rt, 'day');
  const tf = fieldOf(rt, d.dateKey);
  return (
    <div className={p.box}>
      {gs.map(([day, list]) => (
        <div key={day}>
          <div className={p.groupHead}><span>{dayLabel(day)}</span><span>{list.length}</span></div>
          {list.map((r) => {
            const v = d.dateKey ? r.data?.[d.dateKey] : null;
            const time = tf?.type === 'datetime' && v ? new Date(String(v)).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' }) : '';
            const t = isLate(r) || r.status === 'failed' ? 'bad' : r.status === 'done' ? 'good' : '';
            return (
              <button key={r.id} type="button" className={p.row} style={{ gridTemplateColumns: 'auto auto minmax(0,1fr) auto' }} onClick={() => onOpen(r.id)}>
                <span className={cx(p.bar3, toneCls(t))} aria-hidden />
                <span className={p.time}>{time || r.number}</span>
                <span className={p.rowMain}><span className={cx(p.strong, p.ellip)}>{headline(rt, d, r)}</span><span className={p.line2}>{who(rt, d, r)}{d.chipKeys[0] && r.data?.[d.chipKeys[0]] ? <Chip f={fieldOf(rt, d.chipKeys[0])} v={r.data[d.chipKeys[0]]} /> : null}</span></span>
                <span className={p.rowMeta}><StatusDot r={r} /></span>
              </button>);
          })}
        </div>))}
    </div>
  );
}

function CalendarView({ rows, rt, d, onOpen }: VP) {
  const [base, setBase] = useState(() => { const n = new Date(); return new Date(n.getFullYear(), n.getMonth(), 1); });
  const byDay = useMemo(() => { const m = new Map<string, Rec[]>(); for (const r of rows) { const k = dateOf(r, d); if (!m.has(k)) m.set(k, []); m.get(k)!.push(r); } return m; }, [rows, d]);
  const start = new Date(base); start.setDate(1 - ((base.getDay() + 6) % 7));
  const days = Array.from({ length: 42 }, (_, i) => { const x = new Date(start); x.setDate(start.getDate() + i); return x; });
  const iso = (x: Date) => `${x.getFullYear()}-${String(x.getMonth() + 1).padStart(2, '0')}-${String(x.getDate()).padStart(2, '0')}`;
  const t = iso(new Date());
  const move = (n: number) => setBase(new Date(base.getFullYear(), base.getMonth() + n, 1));
  return (
    <div className={p.box}>
      <div className={p.calNav}>
        <strong>{base.toLocaleDateString(undefined, { month: 'long', year: 'numeric' })}</strong>
        <button type="button" onClick={() => { const n = new Date(); setBase(new Date(n.getFullYear(), n.getMonth(), 1)); }}>Today</button>
        <button type="button" aria-label="Previous month" onClick={() => move(-1)}><Icon name="chevron-left" size={14} /></button>
        <button type="button" aria-label="Next month" onClick={() => move(1)}><Icon name="chevron-right" size={14} /></button>
      </div>
      <div className={p.cal}>
        {['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].map((w) => <div key={w} className={p.dow}>{w}</div>)}
        {days.map((x) => {
          const k = iso(x), list = byDay.get(k) || [];
          return (
            <div key={k} className={cx(x.getMonth() !== base.getMonth() && p.out, k === t && p.today)}>
              <span className={p.dn}>{x.getDate()}</span>
              {list.slice(0, 3).map((r) => <button key={r.id} type="button" className={p.pill} onClick={() => onOpen(r.id)} title={`${r.number} ${headline(rt, d, r)}`}><StatusDotMini r={r} /><span>{headline(rt, d, r)}</span></button>)}
              {list.length > 3 && <span className={p.mute} style={{ fontSize: 11 }}>+{list.length - 3} more</span>}
            </div>);
        })}
      </div>
    </div>
  );
}
const StatusDotMini = ({ r }: { r: Rec }) => <span aria-hidden className={cx(p.dot, toneCls(isLate(r) || r.status === 'failed' ? 'bad' : r.status === 'done' ? 'good' : ''))} style={{ gap: 0 }} />;

function ChecklistView({ rows, rt, d, onOpen }: VP) {
  return (
    <div className={p.box}>
      {groups(rows, d, rt).map(([g, list]) => (
        <div key={g}>
          {g && <div className={p.groupHead}><span>{dayLabel(g)}</span><span>{list.length}</span></div>}
          {list.map((r) => {
            const t = resultTone(r, d);
            const ticks = d.checkKeys.length ? d.checkKeys.filter((k) => r.data?.[k] === true).length : null;
            return (
              <button key={r.id} type="button" className={p.row} onClick={() => onOpen(r.id)}>
                <span className={cx(p.mark, toneCls(t))} aria-label={t === 'good' ? 'Passed' : t === 'bad' ? 'Failed' : t === 'warn' ? 'Partly passed' : 'Not judged'}>
                  {t === 'good' ? <Icon name="check" size={12} strokeWidth={3} /> : t === 'bad' ? <Icon name="x" size={12} strokeWidth={3} /> : null}
                </span>
                <span className={p.rowMain}>
                  <span className={cx(p.strong, p.ellip)}>{headline(rt, d, r)}</span>
                  <span className={p.line2}><span>{r.number}</span>{who(rt, d, r) && <span>{who(rt, d, r)}</span>}<span>{formatDate(dateOf(r, d))}</span>
                    {ticks != null && <span>{ticks}/{d.checkKeys.length} checks</span>}
                    {d.metricKey && r.data?.[d.metricKey] != null && <span>{fieldOf(rt, d.metricKey)?.label} {show(fieldOf(rt, d.metricKey), r.data[d.metricKey])}</span>}</span>
                </span>
                <span className={p.rowMeta}>{d.resultKey && r.data?.[d.resultKey] ? <Chip f={fieldOf(rt, d.resultKey)} v={r.data[d.resultKey]} /> : <StatusDot r={r} />}</span>
              </button>);
          })}
        </div>))}
    </div>
  );
}

function BoardView({ rows, rt, d, onOpen }: VP) {
  const stages = d.pattern.stages.length ? d.pattern.stages : ['Open', 'Done'];
  const lanes: { name: string; list: Rec[] }[] = stages.map((s) => ({ name: s, list: [] }));
  const failed: Rec[] = [];
  for (const r of rows) { const s = stageOf(r, stages); if (s.failed) failed.push(r); else lanes[s.index].list.push(r); }
  if (failed.length) lanes.push({ name: 'Failed or cancelled', list: failed });
  // Records only move open -> done, so a middle stage with no cards is a dead column: keep the first and last.
  const shown = lanes.filter((l, i) => l.list.length || i === 0 || i === stages.length - 1);
  return (
    <div className={p.board}>
      {shown.map((l) => (
        <section key={l.name} className={p.lane} aria-label={l.name}>
          <div className={p.laneHead}><span>{l.name}</span><span>{l.list.length}</span></div>
          {l.list.length === 0 ? <div className={p.laneEmpty}>Nothing here</div> : l.list.slice(0, 60).map((r) => (
            <button key={r.id} type="button" className={p.card} onClick={() => onOpen(r.id)}>
              <span className={p.cardTop}><span>{r.number}</span>{r.due_on && <span className={isLate(r) ? p.bad : undefined} style={isLate(r) ? { color: 'var(--danger)' } : undefined}>{formatDate(r.due_on)}</span>}</span>
              <span className={cx(p.strong)} style={{ fontSize: 13 }}>{headline(rt, d, r)}</span>
              <span className={p.cardFoot}>{d.chipKeys.slice(0, 2).map((k) => r.data?.[k] ? <Chip key={k} f={fieldOf(rt, k)} v={r.data[k]} /> : null)}{who(rt, d, r) && <span className={p.ellip}>{who(rt, d, r)}</span>}</span>
            </button>))}
          {l.list.length > 60 && <span className={p.mute} style={{ fontSize: 12 }}>+{l.list.length - 60} more. Use search to narrow.</span>}
        </section>))}
    </div>
  );
}

function Steps({ r, stages }: { r: Rec; stages: string[] }) {
  const s = stageOf(r, stages);
  return (
    <span className={p.steps} role="img" aria-label={s.failed ? 'Stopped' : `${stages[s.index]} (${s.index + 1} of ${stages.length})`}>
      {stages.map((_, i) => <span key={i} style={{ display: 'contents' }}>{i > 0 && <b className={!s.failed && i <= s.index ? p.on : undefined} />}<i className={s.failed && i === 0 ? p.bad : !s.failed && i <= s.index ? p.on : undefined} /></span>)}
    </span>
  );
}
function StepperView({ rows, rt, d, onOpen }: VP) {
  const stages = d.pattern.stages.length ? d.pattern.stages : ['Open', 'Done'];
  return (
    <div className={p.box}>
      {groups(rows, d, rt).map(([g, list]) => (
        <div key={g}>
          {g && <div className={p.groupHead}><span>{dayLabel(g)}</span><span>{list.length}</span></div>}
          {list.map((r) => { const s = stageOf(r, stages); return (
            <button key={r.id} type="button" className={p.row} onClick={() => onOpen(r.id)}>
              <span className={p.time}>{r.number}</span>
              <span className={p.rowMain}><span className={cx(p.strong, p.ellip)}>{headline(rt, d, r)}</span><span className={p.line2}>{who(rt, d, r)}<span>{formatDate(dateOf(r, d))}</span>{d.metricKey && r.data?.[d.metricKey] != null && <span>{fieldOf(rt, d.metricKey)?.label} {show(fieldOf(rt, d.metricKey), r.data[d.metricKey])}</span>}</span></span>
              <span className={p.rowMeta}><Steps r={r} stages={stages} /><span style={{ minWidth: 92, fontSize: 12.5 }}>{s.failed ? (r.status === 'cancelled' ? 'Cancelled' : 'Failed') : stages[s.index]}</span></span>
            </button>); })}
        </div>))}
    </div>
  );
}

function TimelineView({ rows, rt, d, onOpen }: VP) {
  return (
    <div className={p.box} style={{ padding: '4px 0' }}>
      {groups(rows, d, rt, d.pattern.list.groupBy === 'none' ? 'month' : d.pattern.list.groupBy).map(([g, list]) => (
        <div key={g}>
          {g && <div className={p.groupHead}><span>{dayLabel(g)}</span><span>{list.length}</span></div>}
          <ol style={{ listStyle: 'none', margin: 0, padding: '4px 12px 4px 26px', position: 'relative' }}>
            <span aria-hidden style={{ position: 'absolute', left: 15, top: 8, bottom: 8, width: 1, background: 'var(--border)' }} />
            {list.map((r) => { const t = d.resultKey || d.severityKey ? toneFor(r.data?.[d.resultKey || d.severityKey!]) : (isLate(r) || r.status === 'failed' ? 'bad' : r.status === 'done' ? 'good' : '');
              return (
                <li key={r.id} style={{ position: 'relative' }}>
                  <span aria-hidden className={cx(p.dot, toneCls(t), !t && p.hollow)} style={{ position: 'absolute', left: -14, top: 16 }} />
                  <button type="button" className={p.row} style={{ gridTemplateColumns: 'minmax(0,1fr) auto', borderRadius: 6 }} onClick={() => onOpen(r.id)}>
                    <span className={p.rowMain}><span className={cx(p.strong, p.ellip)}>{headline(rt, d, r)}</span>
                      <span className={p.line2}><span>{formatDate(dateOf(r, d))}</span><span>{r.number}</span>{who(rt, d, r) && <span>{who(rt, d, r)}</span>}{d.chipKeys.map((k) => r.data?.[k] ? <Chip key={k} f={fieldOf(rt, k)} v={r.data[k]} /> : null)}</span></span>
                    <span className={p.rowMeta}><StatusDot r={r} /></span>
                  </button>
                </li>); })}
          </ol>
        </div>))}
    </div>
  );
}

function CardsView({ rows, rt, d, onOpen, wallet }: VP & { wallet?: boolean }) {
  return (
    <div className={p.grid}>
      {rows.map((r) => {
        const endK = d.archetype === 'agreement' ? d.endKey : d.dateKey;
        const left = daysUntil(endK ? r.data?.[endK] : null);
        const t = left == null ? '' : left < 0 ? 'bad' : left <= 30 ? 'warn' : 'good';
        const startV = d.archetype === 'agreement' && d.dateKey ? r.data?.[d.dateKey] : null;
        const total = startV && endK ? daysUntil(r.data?.[endK], new Date(String(startV).slice(0, 10) + 'T00:00:00')) : null;
        const pct = total && left != null ? Math.min(100, Math.max(0, ((total - left) / total) * 100)) : null;
        return (
          <button key={r.id} type="button" className={p.card} onClick={() => onOpen(r.id)} style={{ gap: 10, padding: 14 }}>
            <span style={{ display: 'flex', gap: 12, alignItems: 'center' }}>
              {wallet && <span className={cx(p.ring, toneCls(t))} style={{ ['--p' as any]: ringFill(left) }} aria-hidden><span>{left == null ? '—' : left < 0 ? '!' : left > 999 ? '1y+' : left}</span></span>}
              <span className={p.rowMain}><span className={cx(p.strong, p.ellip)}>{headline(rt, d, r)}</span><span className={cx(p.line2, p.ellip)}>{who(rt, d, r) || r.number}</span></span>
            </span>
            {pct != null && <span className={cx(p.term, toneCls(t))} aria-hidden><i style={{ width: `${pct}%` }} /></span>}
            <span className={p.cardFoot} style={{ justifyContent: 'space-between' }}>
              <span>{left == null ? (endK ? 'No date' : r.number) : left < 0 ? `Expired ${formatDate(r.data?.[endK!])}` : left === 0 ? 'Ends today' : `${left} days left · ${formatDate(r.data?.[endK!])}`}</span>
              {d.chipKeys[0] && r.data?.[d.chipKeys[0]] ? <Chip f={fieldOf(rt, d.chipKeys[0])} v={r.data[d.chipKeys[0]]} /> : <StatusDot r={r} />}
            </span>
          </button>);
      })}
    </div>
  );
}

function scale(f: DField | undefined, v: any): number | null {
  if (v == null || v === '') return null;
  if (f?.type === 'number') { const n = Number(v); return isFinite(n) ? Math.min(5, Math.max(1, Math.round(n))) : null; }
  const opts = f?.options || [];
  const i = opts.indexOf(String(v));
  if (i < 0) return null;
  return opts.length <= 1 ? 3 : Math.round((i / (opts.length - 1)) * 4) + 1;
}
const zone = (l: number, i: number) => (l * i >= 15 ? 3 : l * i >= 6 ? 2 : 1);
export function Matrix({ rows, rt, d, onPick, mark }: { rows: Rec[]; rt: Rt; d: FullDesign; onPick?: (l: number, i: number) => void; mark?: [number, number] }) {
  const lf = fieldOf(rt, d.likelihoodKey), imf = fieldOf(rt, d.impactKey);
  const counts = new Map<string, number>();
  for (const r of rows) { const l = scale(lf, r.data?.[d.likelihoodKey!]), i = scale(imf, r.data?.[d.impactKey!]); if (l && i) counts.set(`${l}-${i}`, (counts.get(`${l}-${i}`) || 0) + 1); }
  return (
    <div className={p.matrixWrap}>
      <div className={p.matrix} role="grid" aria-label={`${lf?.label || 'Likelihood'} by ${imf?.label || 'impact'}`}>
        {[5, 4, 3, 2, 1].map((l) => [
          <span key={`a${l}`} className={p.maxis}>{l}</span>,
          ...[1, 2, 3, 4, 5].map((i) => {
            const n = counts.get(`${l}-${i}`) || 0;
            const on = mark && mark[0] === l && mark[1] === i;
            return onPick && n ? <button key={`${l}-${i}`} type="button" className={p.mcell} data-z={zone(l, i)} aria-label={`${n} at likelihood ${l}, impact ${i}`} onClick={() => onPick(l, i)}>{n}</button>
              : <span key={`${l}-${i}`} className={p.mcell} data-z={zone(l, i)} data-on={on ? 'true' : undefined} role="gridcell" aria-label={`likelihood ${l}, impact ${i}${n ? `: ${n}` : ''}`}>{mark ? '' : n || ''}</span>;
          })])}
        <span />{[1, 2, 3, 4, 5].map((i) => <span key={`b${i}`} className={p.maxis}>{i}</span>)}
      </div>
      <div className={p.line2} style={{ justifyContent: 'space-between' }}><span>↑ {lf?.label || 'Likelihood'}</span><span>{imf?.label || 'Impact'} →</span></div>
    </div>
  );
}
// One-scale risk screens: each hazard (row) against its rating (columns, low to high), counts per cell.
const CELL = { aspectRatio: 'auto', minHeight: 30 } as const;
const ratingZone = (i: number, n: number) => (n <= 1 ? 2 : i / (n - 1) >= 0.67 ? 3 : i / (n - 1) >= 0.34 ? 2 : 1);
function HazardGrid({ rows, rt, d, pick, onPick }: { rows: Rec[]; rt: Rt; d: FullDesign; pick: [string, string] | null; onPick: (h: string, r: string) => void }) {
  const hf = fieldOf(rt, d.hazardKey), rf = fieldOf(rt, d.ratingKey);
  const levels = rf?.options || [];
  const counts = new Map<string, number>();
  for (const r of rows) { const h = r.data?.[d.hazardKey!], v = r.data?.[d.ratingKey!]; if (h != null && h !== '' && levels.includes(String(v))) counts.set(`${h}\u0000${v}`, (counts.get(`${h}\u0000${v}`) || 0) + 1); }
  const hazards = [...new Set([...(hf?.options || []), ...rows.map((r) => r.data?.[d.hazardKey!]).filter((h) => h != null && h !== '').map(String)])];
  return (
    <div className={p.matrixWrap}>
      <div className={p.matrix} role="grid" aria-label={`${hf?.label || 'Hazard'} by ${rf?.label || 'rating'}`} style={{ gridTemplateColumns: `minmax(90px, 1.4fr) repeat(${levels.length}, minmax(0, 1fr))` }}>
        <span />{levels.map((l) => <span key={`h${l}`} className={p.maxis}>{l}</span>)}
        {hazards.map((h) => [
          <span key={`r${h}`} className={cx(p.maxis, p.ellip)} style={{ display: 'block', alignSelf: 'center', textAlign: 'left' }} title={h}>{h}</span>,
          ...levels.map((l, i) => {
            const n = counts.get(`${h}\u0000${l}`) || 0;
            const on = pick && pick[0] === h && pick[1] === l;
            return n ? <button key={`${h}-${l}`} type="button" className={p.mcell} style={CELL} data-z={ratingZone(i, levels.length)} data-on={on ? 'true' : undefined} aria-label={`${n} ${h} rated ${l}`} onClick={() => onPick(h, l)}>{n}</button>
              : <span key={`${h}-${l}`} className={p.mcell} style={CELL} data-z={ratingZone(i, levels.length)} role="gridcell" aria-label={`${h} rated ${l}: none`} />;
          })])}
      </div>
      <div className={p.line2} style={{ justifyContent: 'space-between' }}><span>{hf?.label || 'Hazard'}</span><span>{rf?.label || 'Rating'} →</span></div>
    </div>
  );
}
function HazardGridView(props: VP) {
  const { rows, rt, d } = props;
  const [pick, setPick] = useState<[string, string] | null>(null);
  const shown = pick ? rows.filter((r) => String(r.data?.[d.hazardKey!]) === pick[0] && String(r.data?.[d.ratingKey!]) === pick[1]) : rows;
  return (
    <div className={p.matrixSide}>
      <div className={p.box} style={{ padding: 14 }}><HazardGrid rows={rows} rt={rt} d={d} pick={pick} onPick={(h, l) => setPick(pick && pick[0] === h && pick[1] === l ? null : [h, l])} />
        {pick && <button type="button" className="ghost" style={{ marginTop: 8 }} onClick={() => setPick(null)}>Show all</button>}</div>
      <ChecklistView {...props} rows={shown} />
    </div>
  );
}
function MatrixView(props: VP) {
  const { rows, rt, d } = props;
  const [cellPick, setCell] = useState<[number, number] | null>(null);
  if (!d.likelihoodKey || !d.impactKey) return d.hazardKey && d.ratingKey ? <HazardGridView {...props} /> : <ChecklistView {...props} />;
  const lf = fieldOf(rt, d.likelihoodKey), imf = fieldOf(rt, d.impactKey);
  const shown = cellPick ? rows.filter((r) => scale(lf, r.data?.[d.likelihoodKey!]) === cellPick[0] && scale(imf, r.data?.[d.impactKey!]) === cellPick[1]) : rows;
  return (
    <div className={p.matrixSide}>
      <div className={p.box} style={{ padding: 14 }}><Matrix rows={rows} rt={rt} d={d} onPick={(l, i) => setCell(cellPick && cellPick[0] === l && cellPick[1] === i ? null : [l, i])} />
        {cellPick && <button type="button" className="ghost" style={{ marginTop: 8 }} onClick={() => setCell(null)}>Show all</button>}</div>
      <ChecklistView {...props} rows={shown} />
    </div>
  );
}

function RosterView({ rows, rt, d, onOpen }: VP) {
  if (d.checkKeys.length < 2) return <TableView rows={rows} rt={rt} d={d} onOpen={onOpen} />;
  return (
    <div className={cx(p.box, p.wrapX)}>
      <table className={cx(p.t, p.roster)}>
        <thead><tr><th>{fieldOf(rt, d.partyKey || d.titleKey)?.label || 'Record'}</th><th className={p.lo}>Date</th>{d.checkKeys.map((k) => <th key={k} className={p.c}>{fieldOf(rt, k)?.label}</th>)}<th>Status</th></tr></thead>
        <tbody>{rows.map((r) => (
          <tr key={r.id} {...open(() => onOpen(r.id))} aria-label={`Open ${r.number}`}>
            <td><span className={p.strong}>{String((d.partyKey && r.data?.[d.partyKey]) || headline(rt, d, r))}</span> <span className={p.mute}>{r.number}</span></td>
            <td className={cx(p.lo, p.mute)}>{formatDate(dateOf(r, d))}</td>
            {d.checkKeys.map((k) => <td key={k} className={p.c}>{r.data?.[k] === true ? <span className={p.yes} aria-label="Yes"><Icon name="check" size={14} strokeWidth={2.5} /></span> : r.data?.[k] === false ? <span className={p.no} aria-label="No"><Icon name="x" size={14} strokeWidth={2.5} /></span> : <span className={p.mute}>·</span>}</td>)}
            <td><StatusDot r={r} /></td>
          </tr>))}</tbody>
      </table>
    </div>
  );
}

export const VIEW_LABEL: Record<PView, string> = { table: 'Table', agenda: 'Agenda', cards: 'Cards', checklist: 'Checks', board: 'Board', timeline: 'Timeline', matrix: 'Matrix', gauge: 'Target', stepper: 'Progress', chart: 'Trend', ledger: 'Ledger', wallet: 'Expiry', roster: 'Roster', calendar: 'Calendar' };

export function PatternList(props: VP & { view: PView }) {
  const rows = useMemo(() => arrange(props.rows, props.d), [props.rows, props.d]);
  const v = { ...props, rows };
  switch (props.view) {
    case 'agenda': return <AgendaView {...v} />;
    case 'calendar': return <CalendarView {...v} />;
    case 'checklist': return <ChecklistView {...v} />;
    case 'board': return <BoardView {...v} />;
    case 'stepper': return <StepperView {...v} />;
    case 'timeline': return <TimelineView {...v} />;
    case 'cards': return <CardsView {...v} />;
    case 'wallet': return <CardsView {...v} wallet />;
    case 'matrix': return <MatrixView {...v} />;
    case 'roster': return <RosterView {...v} />;
    case 'chart': return props.d.metricKey ? <ChartView {...v} /> : <TableView {...v} />;
    case 'ledger': return props.d.metricKey ? <TableView {...v} ledger /> : <TableView {...v} />;
    case 'gauge': return props.d.metricKey && props.d.targetKey ? <TableView {...v} gauge /> : <TableView {...v} />;
    default: return <TableView {...v} />;
  }
}

// ---------- drawer blocks (the pattern's own blocks; photos, signatures, history stay in the page) ----------
export function PatternBlocks({ r, rt, d, peers }: { r: Rec; rt: Rt; d: FullDesign; peers: Rec[] }) {
  const out: ReactNode[] = [];
  const shownKeys = new Set<string>();
  const title = (t: string) => <h3 className={p.blockTitle}>{t}</h3>;
  for (const b of d.pattern.detail.blocks) {
    if (b === 'properties_row') {
      const keys = [d.resultKey, d.severityKey, ...d.chipKeys, d.partyKey, d.dateKey].filter((k, i, a): k is string => !!k && a.indexOf(k) === i).slice(0, 5);
      keys.forEach((k) => shownKeys.add(k));
      out.push(<dl key={b} className={p.props}><div><dt>Status</dt><dd><StatusDot r={r} /></dd></div>
        {keys.map((k) => <div key={k}><dt>{fieldOf(rt, k)?.label}</dt><dd>{fieldOf(rt, k)?.type === 'select' ? <Chip f={fieldOf(rt, k)} v={r.data?.[k]} /> : show(fieldOf(rt, k), r.data?.[k])}</dd></div>)}
        {r.due_on && <div><dt>Due</dt><dd style={isLate(r) ? { color: 'var(--danger)' } : undefined}>{formatDate(r.due_on)}</dd></div>}</dl>);
    } else if (b === 'metric_tiles') {
      const nums = rt.fields.filter((f) => f.type === 'number');
      if (!nums.length) continue;
      nums.forEach((f) => shownKeys.add(f.key));
      const ir = inRange(r, d);
      out.push(<div key={b}>{title('Measurements')}<dl className={p.tiles}>{nums.slice(0, 4).map((f) => <div key={f.key}><dt>{f.label}</dt><dd style={f.key === d.metricKey && ir === false ? { color: 'var(--danger)' } : undefined}>{show(f, r.data?.[f.key])}</dd></div>)}</dl>
        {nums.length > 4 && <dl className={p.tiles} style={{ marginTop: -1 }}>{nums.slice(4).map((f) => <div key={f.key}><dt>{f.label}</dt><dd>{show(f, r.data?.[f.key])}</dd></div>)}</dl>}
        {ir !== null && <p className={p.line2} style={{ marginTop: 6 }}><span className={cx(p.dot, ir ? p.good : p.bad)}>{ir ? 'Within limits' : 'Outside limits'}</span></p>}</div>);
    } else if (b === 'checklist') {
      if (!d.checkKeys.length) continue;
      d.checkKeys.forEach((k) => shownKeys.add(k));
      const passed = d.checkKeys.filter((k) => r.data?.[k] === true).length;
      out.push(<div key={b}>{title(`Checklist · ${passed} of ${d.checkKeys.length}`)}<ul className={p.checks}>{d.checkKeys.map((k) => { const v = r.data?.[k]; const t = v === true ? 'good' : v === false ? 'bad' : '';
        return <li key={k}><span className={cx(p.mark, toneCls(t))} aria-label={v === true ? 'Yes' : v === false ? 'No' : 'Not answered'}>{v === true ? <Icon name="check" size={12} strokeWidth={3} /> : v === false ? <Icon name="x" size={12} strokeWidth={3} /> : null}</span>{fieldOf(rt, k)?.label}</li>; })}</ul></div>);
    } else if (b === 'stepper') {
      const stages = d.pattern.stages.length ? d.pattern.stages : ['Open', 'Done'];
      const s = stageOf(r, stages);
      out.push(<div key={b} className={p.stepsBig} role="list" aria-label="Progress">{stages.map((n, i) => <div key={n} role="listitem" className={s.failed && i === 0 ? p.bad : !s.failed && i <= s.index ? p.on : undefined}>{n}</div>)}</div>);
    } else if (b === 'term_bar' || b === 'expiry_ring') {
      const endK = d.archetype === 'agreement' ? d.endKey : d.dateKey;
      if (!endK) continue;
      shownKeys.add(endK); if (b === 'term_bar' && d.dateKey) shownKeys.add(d.dateKey);
      const left = daysUntil(r.data?.[endK]);
      const t = left == null ? '' : left < 0 ? 'bad' : left <= 30 ? 'warn' : 'good';
      const startV = b === 'term_bar' && d.dateKey && d.dateKey !== endK ? r.data?.[d.dateKey] : null;
      const total = startV ? daysUntil(r.data?.[endK], new Date(String(startV).slice(0, 10) + 'T00:00:00')) : null;
      const pct = total && left != null ? Math.min(100, Math.max(0, ((total - left) / total) * 100)) : null;
      out.push(<div key={b} style={{ display: 'flex', gap: 12, alignItems: 'center' }}>
        <span className={cx(p.ring, toneCls(t))} style={{ ['--p' as any]: ringFill(left, pct) }} aria-hidden><span>{left == null ? '—' : left < 0 ? '!' : left > 999 ? '1y+' : left}</span></span>
        <div style={{ display: 'grid', gap: 4, flex: 1 }}><span className={p.strong}>{left == null ? `No ${fieldOf(rt, endK)?.label.toLowerCase()} set` : left < 0 ? `Expired ${-left} days ago` : left === 0 ? 'Ends today' : `${left} days left`}</span>
          <span className={p.line2}>{startV ? `${formatDate(startV)} → ` : ''}{fieldOf(rt, endK)?.label} {show(fieldOf(rt, endK), r.data?.[endK])}</span>
          {pct != null && <span className={cx(p.term, toneCls(t))}><i style={{ width: `${pct}%` }} /></span>}</div></div>);
    } else if (b === 'matrix_cell') {
      if (!d.likelihoodKey || !d.impactKey) continue;
      const l = scale(fieldOf(rt, d.likelihoodKey), r.data?.[d.likelihoodKey]), i = scale(fieldOf(rt, d.impactKey), r.data?.[d.impactKey]);
      if (!l || !i) continue;
      out.push(<div key={b}>{title(`Risk score ${l * i} of 25`)}<div style={{ maxWidth: 280 }}><Matrix rows={peers} rt={rt} d={d} mark={[l, i]} /></div></div>);
    } else if (b === 'facts') {
      const rest = rt.fields.filter((f) => !shownKeys.has(f.key) && f.type !== 'longtext');
      if (!rest.length) continue;
      rest.forEach((f) => shownKeys.add(f.key));
      out.push(<div key={b}>{title('Details')}<dl className={p.props} style={{ borderBottom: 0, display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(160px, 1fr))', gap: 12 }}>{rest.map((f) => <div key={f.key}><dt>{f.label}</dt><dd>{f.type === 'select' ? <Chip f={f} v={r.data?.[f.key]} /> : show(f, r.data?.[f.key])}</dd></div>)}</dl></div>);
    } else if (b === 'notes') {
      const notes = rt.fields.filter((f) => f.type === 'longtext' && r.data?.[f.key]);
      notes.forEach((f) => shownKeys.add(f.key));
      for (const f of notes) out.push(<div key={`n-${f.key}`}>{title(f.label)}<p style={{ margin: 0, whiteSpace: 'pre-wrap', fontSize: 13 }}>{String(r.data?.[f.key])}</p></div>);
    }
  }
  // anything a pattern's blocks did not place still shows
  const missed = rt.fields.filter((f) => !shownKeys.has(f.key) && (f.type !== 'longtext' || r.data?.[f.key]));
  if (missed.length) out.push(<div key="more">{title('More')}<dl className={p.props} style={{ borderBottom: 0, display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(160px, 1fr))', gap: 12 }}>{missed.map((f) => <div key={f.key}><dt>{f.label}</dt><dd style={{ whiteSpace: f.type === 'longtext' ? 'pre-wrap' : undefined }}>{show(f, r.data?.[f.key])}</dd></div>)}</dl></div>);
  return <div className={p.p} style={{ display: 'grid', gap: 16 }}>{out}</div>;
}

// ---------- form ----------
export function PatternForm({ rt, d, data, onSet, children, step, setStep }: { rt: Rt; d: FullDesign; data: Record<string, any>; onSet: (k: string, v: any) => void; children?: ReactNode; step: number; setStep: (n: number) => void }) {
  const style = d.pattern.form.style;
  let sections = d.sections;
  if (style === 'single') sections = [{ title: '', fields: d.sections.flatMap((s) => s.fields) }];
  // A wizard only earns its clicks on a long form: under 8 fields it is one page with sections,
  // and on a long form a step with fewer than 3 fields folds into the step before it.
  const total = sections.reduce((n, s) => n + s.fields.length, 0);
  if (style === 'wizard') sections = sections.reduce<typeof sections>((acc, s) => (acc.length && s.fields.length < 3 ? [...acc.slice(0, -1), { ...acc[acc.length - 1], fields: [...acc[acc.length - 1].fields, ...s.fields] }] : [...acc, s]), []);
  const wizard = style === 'wizard' && sections.length > 1 && total >= 8;
  const visible = wizard ? [sections[Math.min(step, sections.length - 1)]] : sections;
  const control = (k: string, c: string, width: string) => {
    const f = fieldOf(rt, k)!;
    const v = data?.[k];
    const req = f.required ? <span aria-hidden="true"> *</span> : <span className={p.mute}> (optional)</span>;
    if (c === 'toggle') return null;
    if (c === 'segmented') return (
      <div key={k} className={cx(p.radioLabel, width === 'full' && p.full)} role="radiogroup" aria-label={f.label} aria-required={f.required || undefined}>
        <span>{f.label}{req}</span>
        <div className={p.radio}>{(f.options || []).map((o) => <label key={o}><input type="radio" name={`f-${k}`} value={o} checked={v === o} required={f.required} onChange={() => onSet(k, o)} />{toneFor(o) ? <span className={cx(p.dot, toneCls(toneFor(o)))}>{o}</span> : o}</label>)}</div>
      </div>);
    return (
      <label key={k} className={cx('field', width === 'full' && p.full)}><span>{f.label}{req}</span>
        {c === 'textarea' ? <textarea rows={3} required={f.required} value={v ?? ''} onChange={(e) => onSet(k, e.target.value)} />
          : c === 'select' ? <select required={f.required} value={v ?? ''} onChange={(e) => onSet(k, e.target.value)}><option value="">Choose…</option>{(f.options || []).map((o) => <option key={o} value={o}>{o}</option>)}</select>
          : <input type={f.type === 'number' ? 'number' : f.type === 'date' ? 'date' : f.type === 'datetime' ? 'datetime-local' : 'text'} step={f.type === 'number' ? 'any' : undefined} inputMode={f.type === 'number' ? 'decimal' : undefined}
              required={f.required} value={f.type === 'datetime' && v ? String(v).slice(0, 16).replace(' ', 'T') : v ?? ''} onChange={(e) => onSet(k, f.type === 'number' && e.target.value !== '' ? Number(e.target.value) : e.target.value)} />}
      </label>);
  };
  return (
    <div className={cx(p.p, p.form)}>
      {wizard && <div className={p.wizHead} aria-live="polite">Step {step + 1} of {sections.length} · {sections[step]?.title}</div>}
      {children && (!wizard || step === 0) && <div className={p.fgrid}>{children}</div>}
      {visible.map((s, i) => {
        const toggles = s.fields.filter((f) => f.control === 'toggle');
        return (
          <fieldset key={i} className={p.fsec}>
            {s.title && !wizard && <legend>{s.title}</legend>}
            {s.fields.some((f) => f.control !== 'toggle') && <div className={p.fgrid}>{s.fields.map((f) => control(f.key, f.control, f.width))}</div>}
            {toggles.length > 0 && <div className={p.switchList}>{toggles.map((f) => { const fd = fieldOf(rt, f.key)!; return (
              <label key={f.key} className={p.switch}><span>{fd.label}</span><input type="checkbox" role="switch" checked={!!data?.[f.key]} onChange={(e) => onSet(f.key, e.target.checked)} /></label>); })}</div>}
          </fieldset>);
      })}
      {wizard && (
        <div style={{ display: 'flex', gap: 8 }}>
          {step > 0 && <button type="button" onClick={() => setStep(step - 1)}>Back</button>}
          {step < sections.length - 1 && <button type="button" onClick={() => setStep(step + 1)}>Next: {sections[step + 1].title}</button>}
        </div>)}
    </div>
  );
}

export const patternCss = p;
