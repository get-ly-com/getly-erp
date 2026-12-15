import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

// Self-closing books (5470): on a chosen day each month, post what is already scheduled through last month end
// (recurring journals, accruals, prepayments, depreciation, optional FX revaluation), re-run the close checklist,
// lock the month if nothing blocks and auto-lock is on, and tell owners what only a person can do.
// Managers see it and can run it now; only an owner changes the settings or undoes a lock. Hides until 5470 is applied.

type Step = { key: string; label: string; status: 'done' | 'failed' | 'off' | 'waiting'; detail?: string };
type Run = {
  id: string; month_end: string; ran_at: string; how: 'scheduled' | 'by_hand'; steps: Step[];
  blocking: { label: string; detail: string; link: string }[]; locked: boolean; prev_lock: string | null; lock_undone_at: string | null;
};
type Settings = { enabled: boolean; run_day: number; auto_lock: boolean; fx: boolean; set_at: string | null; set_by: string | null };
type View = { is_owner: boolean; settings: Settings; last_month_end: string; lock_date: string | null; next_run: string | null; runs: Run[] };

const MARK: Record<Step['status'], { sign: string; color: string }> = {
  done: { sign: '✓', color: 'var(--good)' },
  failed: { sign: '✕', color: 'var(--bad)' },
  waiting: { sign: '…', color: 'var(--warn)' },
  off: { sign: '–', color: 'var(--muted)' }
};

export default function SelfClose() {
  const [v, setV] = useState<View | null>(null);
  const [form, setForm] = useState<Settings | null>(null);
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => {
    rpc<View>('accounting', 'self_close_view').then((x) => { setV(x); setForm(x.settings); }).catch(() => setV(null));
  }, []);
  useEffect(load, [load]);

  if (!v || !form) return null;
  const changed = form.enabled !== v.settings.enabled || form.run_day !== v.settings.run_day
    || form.auto_lock !== v.settings.auto_lock || form.fx !== v.settings.fx;
  const last = v.runs[0];
  const locked = v.lock_date != null && v.lock_date >= v.last_month_end;

  const act = async (fn: () => Promise<void>, ok: string) => {
    setBusy(true);
    try { await fn(); toast.success(ok); load(); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    finally { setBusy(false); }
  };
  const save = () => act(async () => {
    await rpc('accounting', 'self_close_set', { p_enabled: form.enabled, p_run_day: form.run_day, p_auto_lock: form.auto_lock, p_fx: form.fx });
  }, form.enabled ? `On. It runs on day ${form.run_day} of each month.` : 'Saved');
  const runNow = () => act(async () => { await rpc('accounting', 'self_close_now'); }, 'Close run finished');
  const undo = async (r: Run) => {
    const ok = await confirmDialog(`Reopen the month ending ${formatDate(r.month_end)}? The lock goes back to ${r.prev_lock ? formatDate(r.prev_lock) : 'no lock'}. Entries already posted stay.`, { confirmLabel: 'Reopen' });
    if (ok) act(async () => { await rpc('accounting', 'self_close_undo_lock', { p_run: r.id }); }, 'Month reopened');
  };
  const tick = (key: 'enabled' | 'auto_lock' | 'fx', label: string, hint: string) => (
    <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
      <input type="checkbox" checked={form[key]} disabled={!v.is_owner || busy} onChange={(e) => setForm({ ...form, [key]: e.target.checked })} />
      <span><b>{label}</b><br /><span className="muted small">{hint}</span></span>
    </label>
  );

  return (
    <section id="self-close" className="card" style={{ marginBottom: 16 }}>
      <div style={{ display: 'flex', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap' }}>
        <h3 style={{ margin: 0 }}><NewTag />Self-closing books</h3>
        <span className="muted small">
          {v.settings.enabled && v.next_run ? `Next run ${formatDate(v.next_run)}` : 'Off'}
          {v.settings.set_by ? ` · set by ${v.settings.set_by}` : ''}
        </span>
      </div>
      <p className="muted">
        Each month it posts what is already scheduled (recurring journals, accruals, prepayments, depreciation), checks the close,
        and locks the month when nothing is left. It tells you what only you can do.
      </p>

      <div style={{ display: 'grid', gap: 10, gridTemplateColumns: 'repeat(auto-fit, minmax(240px, 1fr))' }}>
        {tick('enabled', 'Close my books each month', 'Runs for last month, once a month.')}
        {tick('auto_lock', 'Lock the month when it is clean', 'Only when the checklist has nothing blocking. You can reopen in one tap.')}
        {tick('fx', 'Revalue foreign currency', 'Receivables, payables and bank accounts at month-end rates.')}
        <label className="stack" style={{ gap: 4 }}>
          <span className="small"><b>Day of the month</b></span>
          <select value={form.run_day} disabled={!v.is_owner || busy} onChange={(e) => setForm({ ...form, run_day: Number(e.target.value) })} style={{ width: 120 }}>
            {Array.from({ length: 10 }, (_, i) => i + 1).map((d) => <option key={d} value={d}>Day {d}</option>)}
          </select>
        </label>
      </div>
      <p style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
        {v.is_owner && changed && <button type="button" className="button primary" disabled={busy} onClick={save}>Save</button>}
        {!locked && <button type="button" className="button" disabled={busy} onClick={runNow}>Close {formatDate(v.last_month_end)} now</button>}
        {locked && <span className="muted small">Books are locked through {formatDate(v.lock_date!)}.</span>}
        {!v.is_owner && <span className="muted small">Only an owner can change these settings.</span>}
      </p>

      {last && (
        <>
          <h4 style={{ marginBottom: 6 }}>Last run: {formatDate(last.month_end)} <span className="muted small">({last.how === 'scheduled' ? 'on its own' : 'by hand'}, {formatDate(last.ran_at)})</span></h4>
          <ul style={{ listStyle: 'none', padding: 0, margin: 0 }}>
            {last.steps.map((s) => (
              <li key={s.key} style={{ display: 'flex', gap: 8, padding: '3px 0' }}>
                <span style={{ color: MARK[s.status].color, width: 16, fontWeight: 700 }}>{MARK[s.status].sign}</span>
                <span>{s.label}{s.detail ? <span className="muted small"> · {s.detail}</span> : null}</span>
              </li>
            ))}
          </ul>
          {last.blocking.length > 0 && (
            <>
              <h4 style={{ marginBottom: 6 }}>Only you can do these</h4>
              <ul>{last.blocking.map((b) => <li key={b.label}><b>{b.label}</b> <span className="muted small">{b.detail}</span></li>)}</ul>
            </>
          )}
          {v.is_owner && last.locked && !last.lock_undone_at && v.lock_date === last.month_end && (
            <p><button type="button" className="button small ghost" disabled={busy} onClick={() => undo(last)}>Undo the lock</button></p>
          )}
        </>
      )}
    </section>
  );
}
