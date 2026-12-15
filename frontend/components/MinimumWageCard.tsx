import { useEffect, useState } from 'react';
import Link from 'next/link';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Minimum wage check (migration 7320): employees paid below the home country's minimum wage figure from the country pack.
// Payroll users only; for anyone else, or before 7320 is applied, or when the pack has no figure, nothing is drawn.

type Flagged = { employee_id: string; name: string; job_title: string | null; employment_type: string | null;
  pay_type: string; monthly_pay: number; floor_monthly: number; short_by: number; verdict: 'below' | 'check' };
type Check = {
  status: 'below' | 'check' | 'ok' | 'no_pay' | 'no_rule' | 'no_country' | 'currency_differs';
  country?: string; currency: string; checked?: number; below?: number; to_check?: number; ok?: number;
  monthly_shortfall?: number; employees?: Flagged[]; sentence: string;
  rule?: { amount: number; per: string; quote: string };
};

const SHOWN_STATUSES: Check['status'][] = ['below', 'check', 'ok'];

export default function MinimumWageCard() {
  const [c, setC] = useState<Check | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Check>('analytics', 'mw7320_check').then((d) => live && setC(d)).catch(() => live && setC(null));
    return () => { live = false; };
  }, []);

  if (!c || !SHOWN_STATUSES.includes(c.status)) return null;
  const late = c.status === 'below';
  const money = (v: number) => compactMoney(Number(v) || 0, c.currency);
  const names = (c.employees ?? []).filter((e) => e.verdict === 'below').slice(0, 5);

  return (
    <section className="card stack" id="min-wage" aria-label="Minimum wage check">
      <span className="muted">Minimum wage check</span>
      <strong style={{ fontSize: 22, color: late ? 'var(--danger, #b42318)' : undefined }}>
        {late ? `${c.below} below minimum` : c.status === 'check' ? `${c.to_check} to check` : 'All at or above'}
      </strong>
      <p style={{ margin: 0 }}>{c.sentence}</p>
      {!!names.length && (
        <p className="muted" style={{ margin: 0 }}>
          {names.map((e) => `${e.name} ${money(e.monthly_pay)} (minimum ${money(e.floor_monthly)})`).join(', ')}
        </p>
      )}
      {c.rule && (
        <p className="muted" style={{ margin: 0 }}>
          Rule from the {c.country} country pack: &ldquo;{c.rule.quote}&rdquo;
        </p>
      )}
      <Link href="/dashboard/hr/payroll-rules" className="muted">Check payroll rules</Link>
    </section>
  );
}
