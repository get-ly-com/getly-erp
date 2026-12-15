import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { money } from '@/lib/api';

// Payroll Anomaly Watch (migration 5930): the owner's check on a pay run against the one before it. Put it where the run is read,
// before it is approved. Owner only; for anyone else, or before 5930 is applied, nothing is drawn.

type Finding = { kind: string; severity: 'high' | 'medium'; employee_id: string | null; name: string; amount: number; detail: string };
type Watch = {
  currency: string; threshold_pct: number; sentence: string; total: number; high: number; time_tracked: boolean;
  run: { id: string; run_number: number; status: string } | null; previous: { run_number: number } | null; findings: Finding[];
};

const KIND: Record<string, string> = {
  pay_change: 'Pay moved', no_attendance: 'Paid, no attendance', terminated: 'Paid after leaving', shared_bank: 'Shared bank account', new_joiner: 'First pay',
};
const LIMITS = [10, 20, 30, 50];

export default function PayrollWatchCard({ tenant, runId, link }: { tenant: string; runId?: string; link?: boolean }) {
  const [w, setW] = useState<Watch | null>(null);
  const [pct, setPct] = useState(20);
  const [open, setOpen] = useState(false);

  useEffect(() => {
    let live = true;
    setW(null);
    rpc<Watch>('analytics', 'payroll_watch', { p_run: runId ?? null, p_threshold: pct }).then((d) => live && setW(d)).catch(() => live && setW(null));
    return () => { live = false; };
  }, [tenant, runId, pct]);

  if (!w || !w.run) return null;
  const m = (v: number) => money(Number(v) || 0, w.currency);
  const shown = open ? w.findings : w.findings.slice(0, 5);
  const bad = w.high > 0;

  return (
    <section className="card stack" id="payroll-watch" aria-label="Payroll watch">
      <div className="row" style={{ justifyContent: 'space-between', alignItems: 'center', flexWrap: 'wrap', gap: 8 }}>
        <NewTag /><strong>Payroll watch</strong>
        <label className="muted">Flag pay changes over{' '}
          <select value={pct} onChange={(e) => setPct(Number(e.target.value))} aria-label="Pay change limit in percent">
            {LIMITS.map((l) => <option key={l} value={l}>{l}%</option>)}
          </select>
        </label>
      </div>
      <p style={{ margin: 0, color: bad ? 'var(--danger, #b42318)' : undefined }}>{w.sentence}</p>
      {w.total > 0 && (
        <ul className="stack" style={{ paddingLeft: 18, margin: 0 }}>
          {shown.map((f, i) => (
            <li key={`${f.kind}-${f.employee_id ?? f.name}-${i}`}>
              <strong style={{ color: f.severity === 'high' ? 'var(--danger, #b42318)' : undefined }}>{KIND[f.kind] ?? f.kind}</strong>
              {' · '}{f.name}{f.kind === 'pay_change' ? ` (${f.amount > 0 ? '+' : ''}${m(f.amount)})` : ''}
              <div className="muted">{f.detail}</div>
            </li>
          ))}
        </ul>
      )}
      {w.findings.length > 5 && <button type="button" onClick={() => setOpen(!open)}>{open ? 'Show fewer' : `Show all ${w.findings.length}`}</button>}
      {w.total > 0 && w.findings.length < w.total && <p className="muted" style={{ margin: 0 }}>Showing the first {w.findings.length} of {w.total}.</p>}
      {!w.time_tracked && <p className="muted" style={{ margin: 0 }}>No attendance or rota is recorded this month, so the paid-but-absent check was skipped.</p>}
      {link && w.run && <Link href={`/dashboard/hr/payroll/${w.run.id}`}>Open run {w.run.run_number}</Link>}
    </section>
  );
}
