import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Time insights (8310): where the hours went, billable share, tips to bill more, and breaches of the company's
// time rules. Rules only, each tip and breach says why. Managers see everyone; others see their own time.

type Rules = {
  max_day_hours: number; max_week_hours: number; min_week_hours: number;
  note_required: boolean; weekend_allowed: boolean; submit_within_days: number;
};
type Person = { user_id: string; email: string | null; hours: number; billable_hours: number; value: number };
type Proj = { id: string | null; name: string; billing_type: string | null; hours: number; billable_hours: number; value: number };
type Tip = { kind: string; entries: number; hours: number; why: string };
type Breach = { rule: string; user_id: string; email: string | null; on: string; hours: number; why: string };
type View = {
  is_manager: boolean; base: string; rules: Rules;
  totals: { hours: number; billable_hours: number; value: number; entries: number; people: number };
  people: Person[]; projects: Proj[]; weekdays: { day: number; hours: number }[]; tips: Tip[]; breaches: Breach[];
};

const TIP_TITLE: Record<string, string> = {
  no_rate: 'Billable time with no rate',
  unbilled: 'Approved time not billed yet',
  non_billable_tm: 'Free time on paid-by-the-hour projects',
  draft_late: 'Time not sent for approval'
};
const RULE_TITLE: Record<string, string> = {
  day_over: 'Too many hours in a day',
  week_over: 'Too many hours in a week',
  week_under: 'Too few hours in a week',
  no_note: 'Missing note',
  weekend: 'Weekend work',
  late_submit: 'Sent late'
};
const DAYS = ['', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const h = (n: number) => `${Math.round(Number(n || 0) * 10) / 10} h`;
const pct = (part: number, whole: number) => (whole > 0 ? Math.round((part / whole) * 100) : 0);
const daysAgo = (n: number) => {
  const d = new Date(`${today()}T00:00:00`);
  d.setDate(d.getDate() - n);
  return new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
};

export default function TimeInsights() {
  return <AppShell><TimeInsightsApp /></AppShell>;
}

function TimeInsightsApp() {
  const [from, setFrom] = useState(() => daysAgo(29));
  const [to, setTo] = useState(() => today());
  const [view, setView] = useState<View | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Rules | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setView(await rpc<View>('projects', 'ti8310_insights', { p_from: from, p_to: to }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [from, to]);

  useEffect(() => { setView(null); load(); }, [load]);

  const saveRules = (event: FormEvent) => {
    event.preventDefault();
    if (!editing) return;
    return run(async () => {
      try {
        await rpc('projects', 'ti8310_save_rules', { p_rules: editing });
        toast.success('Time rules saved');
        setEditing(null);
        load();
      } catch (err: any) {
        toast.error('That didn’t work', { detail: err.message });
      }
    });
  };

  const t = view?.totals;
  const maxDay = Math.max(1, ...(view?.weekdays || []).map((w) => Number(w.hours)));

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Time insights</h1>
          <p className="muted">Where the hours went, how much of it you can bill, and any time that breaks your company’s rules.
            {view && !view.is_manager && ' You are seeing your own time only.'}</p>
        </div>
        <div className="row-actions">
          <label className="small">From <input type="date" value={from} max={to} onChange={(e) => setFrom(e.target.value)} /></label>
          <label className="small">To <input type="date" value={to} min={from} onChange={(e) => setTo(e.target.value)} /></label>
        </div>
      </div>
      <ErrorNotice message={error} onRetry={load} />

      {!view ? (error ? null : <SkeletonTable rows={5} columns={4} />) : t && t.entries === 0 ? (
        <div className="card"><EmptyState icon="inbox" title="No time in these dates" line="Time logged on the Timesheet shows here." /></div>
      ) : t && (
        <>
          <div className="stats">
            <div className="card"><div className="stat-label">Hours logged</div><div className="stat-value">{h(t.hours)}</div><div className="muted">{t.entries} entries · {t.people} {t.people === 1 ? 'person' : 'people'}</div></div>
            <div className="card"><div className="stat-label">Billable</div><div className="stat-value">{pct(t.billable_hours, t.hours)}%</div><div className="muted">{h(t.billable_hours)} of {h(t.hours)}</div></div>
            <div className="card"><div className="stat-label">Billable value</div><div className="stat-value">{money(t.value, view.base)}</div><div className="muted">Hours × the rate on each entry</div></div>
            <div className="card"><div className="stat-label">Rule breaches</div><div className="stat-value">{view.breaches.length}</div><div className="muted">{view.breaches.length ? 'Listed below' : 'All time follows your rules'}</div></div>
          </div>

          {view.tips.length > 0 && (
            <div className="card">
              <h2 style={{ marginTop: 0 }}>Ways to bill more</h2>
              <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
                {view.tips.map((tip) => (
                  <li key={tip.kind}>
                    <b>{TIP_TITLE[tip.kind] || tip.kind}</b> · {tip.entries} {tip.entries === 1 ? 'entry' : 'entries'}, {h(tip.hours)}
                    <div className="muted small">Why: {tip.why}</div>
                  </li>
                ))}
              </ul>
            </div>
          )}

          <div className="card table-wrap">
            <h2 style={{ marginTop: 0 }}>By project</h2>
            <table>
              <thead><tr><th>Project</th><th>Hours</th><th>Billable</th><th>Value</th></tr></thead>
              <tbody>{view.projects.map((p) => (
                <tr key={p.id || 'none'}>
                  <td>{p.name}{p.billing_type === 'time_materials' && <div className="muted small">Billed by the hour</div>}</td>
                  <td className="num">{h(p.hours)}</td>
                  <td className="num">{pct(p.billable_hours, p.hours)}%</td>
                  <td className="num">{money(p.value, view.base)}</td>
                </tr>
              ))}</tbody>
            </table>
          </div>

          {view.is_manager && (
            <div className="card table-wrap">
              <h2 style={{ marginTop: 0 }}>By person</h2>
              <table>
                <thead><tr><th>Person</th><th>Hours</th><th>Billable</th><th>Value</th></tr></thead>
                <tbody>{view.people.map((p) => (
                  <tr key={p.user_id}>
                    <td>{p.email || 'Former member'}</td>
                    <td className="num">{h(p.hours)}</td>
                    <td className="num">{pct(p.billable_hours, p.hours)}%</td>
                    <td className="num">{money(p.value, view.base)}</td>
                  </tr>
                ))}</tbody>
              </table>
            </div>
          )}

          <div className="card">
            <h2 style={{ marginTop: 0 }}>By day of the week</h2>
            <div className="stack" style={{ gap: 6 }}>
              {view.weekdays.map((w) => (
                <div key={w.day} style={{ display: 'grid', gridTemplateColumns: '48px 1fr 64px', gap: 8, alignItems: 'center' }}>
                  <span>{DAYS[w.day]}</span>
                  <span aria-hidden="true" style={{ height: 10, borderRadius: 5, background: 'var(--accent, #4f46e5)', width: `${Math.round((Number(w.hours) / maxDay) * 100)}%` }} />
                  <span className="num">{h(w.hours)}</span>
                </div>
              ))}
            </div>
          </div>

          <div className="card table-wrap">
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'baseline', gap: 12 }}>
              <h2 style={{ marginTop: 0 }}>Time rules</h2>
              {view.is_manager && !editing && <button type="button" className="small" onClick={() => setEditing(view.rules)}>Change rules</button>}
            </div>
            <p className="muted small">
              Up to {view.rules.max_day_hours} h a day and {view.rules.max_week_hours} h a week
              {Number(view.rules.min_week_hours) > 0 && `, at least ${view.rules.min_week_hours} h a week`}
              {view.rules.note_required && ', a note on every entry'}
              {!view.rules.weekend_allowed && ', no weekend work'}
              , sent within {view.rules.submit_within_days} days.
            </p>
            {editing && <RulesForm rules={editing} onChange={setEditing} onSubmit={saveRules} onCancel={() => setEditing(null)} busy={busy} />}
            {view.breaches.length === 0 ? (
              <EmptyState compact icon="check" title="No breaches" line="All time in these dates follows the rules." />
            ) : (
              <table>
                <thead><tr><th>Rule</th>{view.is_manager && <th>Person</th>}<th>Date</th><th>Hours</th><th>Why</th></tr></thead>
                <tbody>{view.breaches.map((b, i) => (
                  <tr key={`${b.rule}-${b.user_id}-${b.on}-${i}`}>
                    <td>{RULE_TITLE[b.rule] || b.rule}</td>
                    {view.is_manager && <td>{b.email || 'Former member'}</td>}
                    <td>{formatDate(b.on)}</td>
                    <td className="num">{h(b.hours)}</td>
                    <td className="small">{b.why}</td>
                  </tr>
                ))}</tbody>
              </table>
            )}
          </div>
        </>
      )}
    </div>
  );
}

type FormProps = { rules: Rules; onChange: (r: Rules) => void; onSubmit: (e: FormEvent) => void; onCancel: () => void; busy: boolean };

function RulesForm({ rules, onChange, onSubmit, onCancel, busy }: FormProps) {
  const num = (key: keyof Rules) => (e: React.ChangeEvent<HTMLInputElement>) => onChange({ ...rules, [key]: Number(e.target.value) });
  return (
    <form onSubmit={onSubmit} style={{ marginBottom: 16 }}>
      <div className="form-grid">
        <label>Most hours in a day<input type="number" min={1} max={24} step={0.5} required value={rules.max_day_hours} onChange={num('max_day_hours')} /></label>
        <label>Most hours in a week<input type="number" min={1} max={168} step={0.5} required value={rules.max_week_hours} onChange={num('max_week_hours')} /></label>
        <label>Fewest hours in a week (0 = no minimum)<input type="number" min={0} max={168} step={0.5} required value={rules.min_week_hours} onChange={num('min_week_hours')} /></label>
        <label>Send for approval within (days)<input type="number" min={1} max={60} required value={rules.submit_within_days} onChange={num('submit_within_days')} /></label>
        <label><input type="checkbox" checked={rules.note_required} onChange={(e) => onChange({ ...rules, note_required: e.target.checked })} /> Every entry needs a note</label>
        <label><input type="checkbox" checked={rules.weekend_allowed} onChange={(e) => onChange({ ...rules, weekend_allowed: e.target.checked })} /> Weekend work is allowed</label>
      </div>
      <div className="row-actions">
        <button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save rules'}</button>
        <button type="button" className="ghost" onClick={onCancel}>Cancel</button>
      </div>
    </form>
  );
}
