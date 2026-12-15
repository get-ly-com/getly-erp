import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Cash Not Banked (migration 7400): cash counted at till close against cash deposits that reached the bank, by day and till.
// Owners, admins and accountants only; for anyone else, or before 7400 is applied, nothing is drawn.

type Day = { date: string; taken: number; not_banked: number; late: boolean };
type Till = { till: string; taken: number; not_banked: number; late_not_banked: number; days: number };
type Report = {
  currency: string; days: number; grace_days: number; source: 'statement' | 'ledger';
  taken: number; banked: number; not_banked: number; late_not_banked: number; gap: boolean;
  earlier_cash_banked: number; sentence: string; rule: string; by_day: Day[]; by_till: Till[];
};

export default function CashNotBanked({ tenant }: { tenant: string }) {
  const [r, setR] = useState<Report | null>(null);

  useEffect(() => {
    let live = true;
    setR(null);
    rpc<Report>('commerce', 'cash_not_banked').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant]);

  if (!r || Number(r.taken) <= 0) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, r.currency);
  const gapDays = r.by_day.filter((d) => d.late && Number(d.not_banked) > 0).slice(0, 7);

  return (
    <section className="card stack" id="cash-not-banked" aria-label="Cash not banked">
      <span className="muted">Cash not banked · last {r.days} days</span>
      <strong style={{ fontSize: 28, color: r.gap ? 'var(--danger, #b42318)' : undefined }}>
        {r.gap ? m(r.late_not_banked) : 'All banked'}
      </strong>
      <p style={{ margin: 0 }}>{r.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        Taken {m(r.taken)} · banked {m(r.banked)} · waiting {m(r.not_banked)}
        {r.source === 'ledger' ? ' · from the books (no bank statement imported)' : ' · from the bank statement'}
      </p>
      {r.by_till.length > 1 && (
        <p className="muted" style={{ margin: 0 }}>
          By till: {r.by_till.slice(0, 4).map((t) => `${t.till} ${m(t.late_not_banked)} not banked of ${m(t.taken)}`).join(', ')}
        </p>
      )}
      {r.gap && gapDays.length > 0 && (
        <p className="muted" style={{ margin: 0 }}>
          Days with cash not banked: {gapDays.map((d) => `${d.date} ${m(d.not_banked)}`).join(', ')}
        </p>
      )}
      <p className="muted" style={{ margin: 0, fontSize: 12 }}>{r.rule}</p>
    </section>
  );
}
