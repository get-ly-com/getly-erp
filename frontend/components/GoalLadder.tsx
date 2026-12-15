import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { money, monthLabel } from '@/lib/planning';

// Goal ladder (5670): the owner sets a yearly goal on one number. It is split into monthly targets (last year's
// shape when there is enough of it, otherwise even; the months also land on the Goals screen) and weekly targets,
// with actual against target and a pace warning. Owners and admins set goals; accountants can look.
// Hides until 5670 is applied.

type Metric = { key: string; label: string; money: boolean };
type Month = { month: string; target: number; actual: number };
type Week = { start: string; end: string; target: number; actual: number | null; current: boolean };
type Status = 'ahead' | 'on_track' | 'behind' | 'far_behind' | 'not_started' | 'done' | 'missed';
type Goal = {
  id: string; metric: string; year: number; yearly_target: number; shape_used: 'last_year' | 'even';
  status: Status; expected: number; actual: number; pace_pct: number | null; projected: number | null; left: number;
  weeks_left: number | null; need_per_week: number | null; months: Month[]; weeks: Week[];
};
type View = { base: string; can_edit: boolean; year: number; metrics: Metric[]; goals: Goal[] };

const STATUS: Record<Status, { text: string; color: string }> = {
  ahead: { text: 'Ahead of pace', color: 'var(--good)' },
  on_track: { text: 'On track', color: 'var(--good)' },
  behind: { text: 'Behind pace', color: 'var(--warn)' },
  far_behind: { text: 'Well behind pace', color: 'var(--bad)' },
  not_started: { text: 'Not started', color: 'var(--muted)' },
  done: { text: 'Goal reached', color: 'var(--good)' },
  missed: { text: 'Goal missed', color: 'var(--bad)' },
};

export default function GoalLadder() {
  const [v, setV] = useState<View | null>(null);
  const [adding, setAdding] = useState(false);
  const [form, setForm] = useState({ metric: 'revenue', year: '', target: '', even: false });
  const [open, setOpen] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => { rpc<View>('analytics', 'ladder_view').then(setV).catch(() => setV(null)); }, []);
  useEffect(load, [load]);
  if (!v) return null;

  const metric = (k: string) => v.metrics.find((m) => m.key === k);
  const show = (k: string, n: number | null) => (n == null ? '—' : metric(k)?.money ? money(n, v.base) : String(Math.round(n)));
  const run = async (fn: () => Promise<View>, ok: string, after?: () => void) => {
    setBusy(true);
    try { setV(await fn()); toast.success(ok); after?.(); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    finally { setBusy(false); }
  };
  const year = Number(form.year) || v.year;
  const save = () => run(() => rpc<View>('analytics', 'ladder_set', {
    p_metric: form.metric, p_year: year, p_target: Number(form.target), p_shape: form.even ? 'even' : 'auto'
  }), 'Goal saved. Months and weeks are set.', () => { setAdding(false); setForm({ metric: 'revenue', year: '', target: '', even: false }); });
  const remove = (g: Goal) => run(() => rpc<View>('analytics', 'ladder_remove', { p_id: g.id }), 'Goal removed from the ladder');

  return (
    <div id="goal-ladder">
      <Card title={<><NewTag />Goal ladder</>} aside={<span className="muted small">A yearly goal, split into months and weeks</span>}>
        <p className="muted" style={{ marginTop: 0 }}>
          Set what you want for the year. We split it into monthly and weekly targets and tell you early if you are behind pace.
        </p>

        {v.can_edit && !adding && <p><button type="button" className="button primary" onClick={() => setAdding(true)}>Set a yearly goal</button></p>}
        {adding && (
          <div className="stack" style={{ gap: 10, marginBottom: 12 }}>
            <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap', alignItems: 'flex-end' }}>
              <label className="stack" style={{ gap: 4 }}>
                <span className="small"><b>Goal for</b></span>
                <select value={form.metric} onChange={(e) => setForm({ ...form, metric: e.target.value })}>
                  {v.metrics.map((m) => <option key={m.key} value={m.key}>{m.label}</option>)}
                </select>
              </label>
              <label className="stack" style={{ gap: 4 }}>
                <span className="small"><b>Year</b></span>
                <select value={String(year)} onChange={(e) => setForm({ ...form, year: e.target.value })}>
                  <option value={v.year}>{v.year}</option><option value={v.year + 1}>{v.year + 1}</option>
                </select>
              </label>
              <label className="stack" style={{ gap: 4 }}>
                <span className="small"><b>Whole year{metric(form.metric)?.money ? ` (${v.base})` : ''}</b></span>
                <input type="number" min={1} value={form.target} onChange={(e) => setForm({ ...form, target: e.target.value })} />
              </label>
              <label className="small" style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                <input type="checkbox" checked={form.even} onChange={(e) => setForm({ ...form, even: e.target.checked })} />
                Split evenly (ignore last year’s ups and downs)
              </label>
            </div>
            {form.metric !== 'profit' && <p className="small muted" style={{ margin: 0 }}>
              The monthly targets are also saved on the Goals screen and replace any goal already there for these months.</p>}
            <p style={{ display: 'flex', gap: 8 }}>
              <button type="button" className="button primary" disabled={busy || !(Number(form.target) > 0)} onClick={save}>Save goal</button>
              <button type="button" className="button ghost" disabled={busy} onClick={() => setAdding(false)}>Cancel</button>
            </p>
          </div>
        )}

        {v.goals.length === 0 && !adding && <p className="muted">No yearly goal yet.</p>}
        {v.goals.map((g) => {
          const st = STATUS[g.status];
          const pct = Math.max(0, Math.min(100, Math.round(100 * g.actual / g.yearly_target)));
          const markPct = Math.max(0, Math.min(100, Math.round(100 * g.expected / g.yearly_target)));
          const isOpen = open === g.id;
          return (
            <div key={g.id} className="card" style={{ marginBottom: 8, borderColor: g.status === 'behind' || g.status === 'far_behind' ? 'var(--warn)' : undefined }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
                <b>{metric(g.metric)?.label} {g.year}: {show(g.metric, g.yearly_target)}</b>
                <b style={{ color: st.color }}>{st.text}{g.pace_pct != null && g.status !== 'not_started' ? ` (${Math.round(g.pace_pct)}% of pace)` : ''}</b>
              </div>
              <div style={{ position: 'relative', height: 10, background: 'var(--line, #e5e7eb)', borderRadius: 5, margin: '8px 0' }}
                role="img" aria-label={`${pct}% of the yearly goal reached, ${markPct}% expected by today`}>
                <div style={{ width: `${pct}%`, height: '100%', background: st.color, borderRadius: 5 }} />
                {g.year === v.year && <div style={{ position: 'absolute', left: `${markPct}%`, top: -3, bottom: -3, width: 2, background: 'var(--text, #111)' }} />}
              </div>
              <div className="small">
                So far {show(g.metric, g.actual)}{g.year === v.year ? `, by today you should have ${show(g.metric, g.expected)}` : ''}.
                {g.projected != null && g.status !== 'done' && <> At this pace the year ends at {show(g.metric, g.projected)}.</>}
                {(g.status === 'behind' || g.status === 'far_behind') && g.need_per_week != null && g.weeks_left
                  ? <b> To still get there: {show(g.metric, g.need_per_week)} a week for {g.weeks_left} more weeks.</b> : null}
              </div>
              <div className="small muted">{g.shape_used === 'last_year' ? 'Months follow last year’s shape.' : 'Months are split evenly (last year has too little to go on, or you chose even).'}</div>
              <p style={{ display: 'flex', gap: 8, margin: '6px 0 0' }}>
                <button type="button" className="button small" onClick={() => setOpen(isOpen ? null : g.id)}>{isOpen ? 'Hide months and weeks' : 'Months and weeks'}</button>
                {v.can_edit && <button type="button" className="button small ghost" disabled={busy} onClick={() => remove(g)}>Remove</button>}
              </p>
              {isOpen && (
                <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap', marginTop: 8 }}>
                  <div className="table-wrap"><table>
                    <thead><tr><th>Month</th><th>Target</th><th>Actual</th></tr></thead>
                    <tbody>{g.months.map((m) => (
                      <tr key={m.month}><td>{monthLabel(m.month)}</td><td>{show(g.metric, m.target)}</td>
                        <td>{new Date(m.month) > new Date() ? <span className="muted">—</span> : show(g.metric, m.actual)}</td></tr>
                    ))}</tbody>
                  </table></div>
                  <div className="table-wrap"><table>
                    <thead><tr><th>Week</th><th>Target</th><th>Actual</th></tr></thead>
                    <tbody>{g.weeks.map((w) => (
                      <tr key={w.start} style={w.current ? { fontWeight: 600 } : undefined}>
                        <td>{formatDate(w.start)}{w.current ? ' (this week)' : ''}</td><td>{show(g.metric, w.target)}</td>
                        <td>{w.actual == null ? <span className="muted">—</span> : show(g.metric, w.actual)}</td></tr>
                    ))}</tbody>
                  </table></div>
                </div>
              )}
            </div>
          );
        })}
      </Card>
    </div>
  );
}
