import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { timeZone } from '@/components/HrWork';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { Rules } from '@/lib/qrAttendance';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/qrAttendance.module.css';

const DAYS = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
type NumberKey = 'late_grace' | 'early_grace' | 'late_exit_grace' | 'half_day_hours' | 'break_minutes' | 'min_gap_seconds' | 'log_days';
const NUMBERS: { key: NumberKey; label: string; min: number; max: number; step?: number; help: string }[] = [
  { key: 'late_grace', label: 'Late after (minutes)', min: 0, max: 180, help: 'Arriving this many minutes after the start still counts as on time.' },
  { key: 'early_grace', label: 'Left early after (minutes)', min: 0, max: 180, help: 'Leaving this many minutes before the end is fine.' },
  { key: 'late_exit_grace', label: 'Late exit grace (minutes)', min: 0, max: 180, help: 'Staying up to this long after the end isn’t counted as extra in +/-. Hours for pay don’t change.' },
  { key: 'half_day_hours', label: 'Half day under (hours)', min: 0, max: 12, step: 0.25, help: 'Fewer hours than this is a half day.' },
  { key: 'break_minutes', label: 'Unpaid break (minutes)', min: 0, max: 240, help: 'Taken off the planned hours. People who stay in and don’t scan out for it aren’t given extra time.' },
  { key: 'min_gap_seconds', label: 'Wait between scans (seconds)', min: 60, max: 3600, help: 'Stops a second scan by mistake from checking someone out.' },
  { key: 'log_days', label: 'Keep the scan log (days)', min: 30, max: 730, help: 'Older scans are deleted. Attendance itself is kept.' }
];
const zones = (): string[] => { try { return (Intl as any).supportedValuesOf('timeZone'); } catch { return []; } };

export default function QrRules() {
  const [rules, setRules] = useState<Rules | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const load = useCallback(async () => {
    try { setRules(await rpc<Rules>('hr', 'qr_rules_get')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  const options = useMemo(() => Array.from(new Set([...(rules ? [rules.time_zone] : []), timeZone(), 'UTC', ...zones()])), [rules]);
  const set = (patch: Partial<Rules>) => setRules((r) => (r ? { ...r, ...patch } : r));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const { can_manage: _m, screens: _s, ...data } = rules!;
        setRules(await rpc<Rules>('hr', 'qr_rules_save', { p_data: data }));
        setError('');
        toast.success('Attendance rules saved');
      } catch (err: any) { setError(err.message); }
    });
  };

  if (!rules) return error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonTable rows={5} columns={2} />;
  return (
    <form className="card stack" onSubmit={submit}>
      <div><h2>Usual working day</h2><p className="muted">People on a published rota are judged by their shifts instead. Public holidays and approved leave are never marked absent.</p></div>
      <div className="form-grid">
        <label>Starts<input type="time" required value={rules.start_time.slice(0, 5)} onChange={(e) => set({ start_time: e.target.value })} /></label>
        <label>Ends<input type="time" required value={rules.end_time.slice(0, 5)} onChange={(e) => set({ end_time: e.target.value })} /></label>
        <label>Time zone<select value={rules.time_zone} onChange={(e) => set({ time_zone: e.target.value })}>{options.map((z) => <option key={z} value={z}>{z.replace(/_/g, ' ')}</option>)}</select></label>
      </div>
      <fieldset className={s.days}><legend>Working days</legend>
        {DAYS.map((name, i) => <label key={name}><input type="checkbox" checked={rules.work_days.includes(i + 1)} onChange={(e) => set({ work_days: e.target.checked ? [...rules.work_days, i + 1].sort() : rules.work_days.filter((d) => d !== i + 1) })} />{name}</label>)}
      </fieldset>
      <div className={`form-grid ${s.numbers}`}>
        {NUMBERS.map((n) => <label key={n.key}>{n.label}<input type="number" required min={n.min} max={n.max} step={n.step || 1} value={rules[n.key] as any} onChange={(e) => set({ [n.key]: e.target.value } as any)} /><span className="muted small">{n.help}</span></label>)}
      </div>
      <label className={s.check}><input type="checkbox" checked={rules.qr_only} disabled={!rules.qr_only && rules.screens === 0} onChange={(e) => set({ qr_only: e.target.checked })} />
        <span>Staff can only record time by scanning<br /><span className="muted small">Turns off the clock-in button and changing your own time for staff. Managers can still fix a missed scan, and the PIN kiosk and guard shift check-in still work.{rules.screens === 0 ? ' Add a screen first.' : ''}</span></span></label>
      {error && <p className="error" role="alert">{error}</p>}
      <div className="form-actions"><button className="primary" disabled={busy}>Save</button></div>
    </form>
  );
}
