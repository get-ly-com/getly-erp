import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import Link from 'next/link';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Audit readiness score (migration 5990): 0-100 from six weighted checks, each with the screen that fixes it.
// Owners, admins and accountants only; for anyone else, or before 5990 is applied, nothing is drawn.

type Check = {
  key: string; label: string; weight: number; applicable: boolean; points: number | null; lost: number;
  status: 'ok' | 'warn' | 'fail' | 'na'; detail: string; link: string; amount: number;
};
type Readiness = {
  currency: string; score: number | null; grade: string; change: number | null; previous_date: string | null;
  checks: Check[]; top_fix: Check | null;
};

const TONE: Record<Check['status'], string> = {
  ok: 'var(--ok, #067647)', warn: 'var(--warn, #b54708)', fail: 'var(--danger, #b42318)', na: 'var(--muted, #667085)'
};
const MARK: Record<Check['status'], string> = { ok: 'Done', warn: 'Needs a look', fail: 'Fix first', na: 'Not checked' };

export default function AuditReadiness({ tenant }: { tenant: string }) {
  const [d, setD] = useState<Readiness | null>(null);

  useEffect(() => {
    let live = true;
    setD(null);
    rpc<Readiness>('analytics', 'audit_readiness').then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [tenant]);

  if (!d || d.score == null) return null;
  const late = d.score < 75;
  const checks = [...d.checks].sort((a, b) => b.lost - a.lost);
  const m = (v: number) => compactMoney(Number(v) || 0, d.currency);

  return (
    <section className="card stack" id="audit-ready" aria-label="Audit readiness">
      <span><NewTag /><span className="muted">Audit readiness</span></span>
      <strong style={{ fontSize: 28, color: late ? 'var(--danger, #b42318)' : undefined }}>{d.score} out of 100</strong>
      <span className="muted" style={{ margin: 0 }}>
        {d.grade}
        {d.change != null && d.change !== 0 ? ` · ${d.change > 0 ? 'up' : 'down'} ${Math.abs(d.change)} since last week` : ''}
      </span>
      <div role="progressbar" aria-valuemin={0} aria-valuemax={100} aria-valuenow={d.score} aria-label="Audit readiness score"
        style={{ height: 8, borderRadius: 4, background: 'var(--border, #e4e7ec)', overflow: 'hidden' }}>
        <div style={{ width: `${d.score}%`, height: '100%', background: late ? 'var(--warn, #b54708)' : 'var(--ok, #067647)' }} />
      </div>
      <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 8 }}>
        {checks.map((c) => (
          <li key={c.key} style={{ display: 'grid', gap: 2 }}>
            <span style={{ display: 'flex', justifyContent: 'space-between', gap: 8 }}>
              <strong style={{ fontWeight: 600 }}>{c.label}</strong>
              <span style={{ color: TONE[c.status], whiteSpace: 'nowrap' }}>{MARK[c.status]}</span>
            </span>
            <span className="muted" style={{ margin: 0 }}>
              {c.detail}{c.status !== 'ok' && c.status !== 'na' && c.amount > 0 ? ` (${m(c.amount)})` : ''}
              {c.status !== 'ok' && c.status !== 'na' && <> <Link href={c.link}>Fix this</Link></>}
            </span>
          </li>
        ))}
      </ul>
    </section>
  );
}
