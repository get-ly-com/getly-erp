import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { money } from '@/lib/api';

// Payroll change bridge (migration 6540): why gross pay moved against the pay run before, by cause, and who moved most.
// Shown on a pay run page. Owners, admins and accountants who run payroll only; for anyone else, when there is no earlier
// run, or before 6540 is applied, nothing is drawn.

type Step = { key: string; label: string; amount: number; people: number };
type Mover = { employee_id: string; name: string; kind: 'joiner' | 'leaver' | 'stayed'; change: number; reason: string };
type Bridge = {
  has_run: boolean; has_previous?: boolean; currency: string; sentence: string;
  run?: { period_start: string; gross: number }; previous?: { period_start: string; gross: number };
  gross_change?: number; gross_change_pct?: number | null; steps?: Step[]; movers?: Mover[];
};

const REASON: Record<string, string> = {
  joiner: 'New this month', leaver: 'Not on this run', raises: 'Pay rate changed', hours_days: 'Days or hours worked',
  unpaid_leave: 'Unpaid leave', overtime: 'Overtime', allowances: 'Allowances and additions', other: 'Other'
};

const signed = (v: number, cur: string) => `${v > 0 ? '+' : v < 0 ? '−' : ''}${money(Math.abs(v), cur)}`;

export default function PayrollChangeBridge({ runId }: { runId: string }) {
  const [b, setB] = useState<Bridge | null>(null);

  useEffect(() => {
    let live = true;
    setB(null);
    rpc<Bridge>('hr', 'payroll_change_bridge', { p_run: runId }).then((d) => live && setB(d)).catch(() => live && setB(null));
    return () => { live = false; };
  }, [runId]);

  if (!b || !b.has_run || !b.has_previous || !b.steps || !b.movers) return null;
  const cur = b.currency;
  const steps = b.steps.filter((s) => Number(s.amount) !== 0);
  const biggest = Math.max(1, ...steps.map((s) => Math.abs(Number(s.amount))));

  return (
    <section className="card stack" id="payroll-bridge" aria-label="Why payroll changed">
      <strong>Why payroll changed</strong>
      <p style={{ margin: 0 }}>{b.sentence}</p>
      {steps.length > 0 && (
        <table>
          <thead><tr><th>Cause</th><th className="num">People</th><th className="num">Change in gross pay</th><th aria-hidden /></tr></thead>
          <tbody>
            {steps.map((s) => (
              <tr key={s.key}>
                <td>{s.label}</td>
                <td className="num">{s.people}</td>
                <td className="num" style={{ color: s.amount < 0 ? 'var(--ok, #067647)' : undefined }}>{signed(Number(s.amount), cur)}</td>
                <td style={{ width: '25%' }}>
                  <div style={{ height: 6, borderRadius: 3, background: s.amount < 0 ? 'var(--ok, #067647)' : 'var(--warn, #b54708)',
                    width: `${Math.max(4, (100 * Math.abs(Number(s.amount))) / biggest)}%` }} />
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      {b.movers.length > 0 && (
        <>
          <span><NewTag /><span className="muted">People whose pay moved most</span></span>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {b.movers.slice(0, 5).map((m) => (
              <li key={m.employee_id}>{m.name || 'Unnamed'}: {signed(Number(m.change), cur)} <span className="muted">({REASON[m.reason] || m.reason})</span></li>
            ))}
          </ul>
        </>
      )}
    </section>
  );
}
