import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import p from '@/styles/planning.module.css';

// "What else changes" under the business simulator (migration 5202, planning.sim_ripple): the same scenario's
// effect on employer payroll costs and end-of-service, VAT, cash tied up in stock, and approval load.
// Rules only, no AI. Hides itself while the function isn't installed or the person may not use it.

type Section = { applies: boolean; say: string };
type Ripple = {
  enough_data: boolean; currency: string; end_cash?: number; end_cash_after_ripple?: number;
  payroll?: Section & { extra_total: number }; vat?: Section & { extra_vat: number; cross_month: string | null };
  stock?: Section & { extra_tied_up: number }; approvals?: Section & { load_factor: number };
  assumptions?: string[];
};

const SECTIONS: { key: 'payroll' | 'vat' | 'stock' | 'approvals'; title: string }[] = [
  { key: 'payroll', title: 'Payroll on-costs' },
  { key: 'vat', title: 'VAT' },
  { key: 'stock', title: 'Stock' },
  { key: 'approvals', title: 'Approvals' }
];

type Props = { levers: Record<string, unknown>; months: number; baseMonths: number };

export default function SimRipple({ levers, months, baseMonths }: Props) {
  const [res, setRes] = useState<Ripple | null>(null);
  const [hidden, setHidden] = useState(false);

  useEffect(() => {
    if (hidden) return undefined;
    const t = setTimeout(async () => {
      try {
        setRes(await rpc<Ripple>('planning', 'sim_ripple', { p_levers: levers, p_months: months, p_base_months: baseMonths }));
      } catch {
        // Not installed yet, not allowed, or a lever the simulator above already reports: keep the last result.
        if (!res) setHidden(true);
      }
    }, 450);
    return () => clearTimeout(t);
    // res is read only to decide whether to hide on the first failure
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [levers, months, baseMonths, hidden]);

  if (hidden || !res || !res.enough_data) return null;
  const cur = res.currency;
  const endCash = res.end_cash ?? 0;
  const after = res.end_cash_after_ripple ?? endCash;
  const gap = after - endCash;

  return (
    <section aria-labelledby="sim-ripple-title">
      <h4 id="sim-ripple-title">What else changes</h4>
      <p className="muted small" style={{ marginTop: 0 }}>
        The same scenario, followed through the rest of the company.
        {Math.abs(gap) >= 1 && (
          <> Counting payroll on-costs and stock, cash at the end would be <b className={gap < 0 ? p.bad : undefined}>{money(after, cur)}</b>
            {' '}({gap < 0 ? '−' : '+'}{money(Math.abs(gap), cur)} against the line above).</>
        )}
      </p>
      <dl className="small">
        {SECTIONS.map(({ key, title }) => {
          const s = res[key];
          if (!s) return null;
          return (
            <div key={key} style={{ marginBottom: 8 }}>
              <dt><b>{title}</b></dt>
              <dd style={{ margin: 0 }} className={s.applies ? undefined : 'muted'}>{s.say}</dd>
            </div>
          );
        })}
      </dl>
      {(res.assumptions || []).length > 0 && (
        <details>
          <summary className="small">How these are worked out</summary>
          <ol className="small">{res.assumptions!.map((a) => <li key={a}>{a}</li>)}</ol>
        </details>
      )}
    </section>
  );
}
