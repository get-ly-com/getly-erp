import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Bank reconciliation lag (migration 6830): bank lines still unmatched after 7, 30 and 60 days, per bank account.
// Owners, admins and accountants only; for anyone else, or before 6830 is applied, nothing is drawn.

type Bucket = { lines: number; money: number };
type Account = {
  account_id: string; code: string; name: string; lines: number; money: number; money_in: number; money_out: number;
  over_7: Bucket; over_30: Bucket; over_60: Bucket; oldest: string; oldest_days: number; last_reconciled: string | null;
};
type Lag = {
  currency: string; sentence: string; accounts: Account[];
  total: { lines: number; money: number; over_7: Bucket; over_30: Bucket; over_60: Bucket; accounts: number; oldest_days: number | null };
};

export default function RecLagCard() {
  const [d, setD] = useState<Lag | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Lag>('accounting', 'rl6830_rec_lag').then((r) => live && setD(r)).catch(() => live && setD(null));
    return () => { live = false; };
  }, []);

  if (!d || !d.total || d.total.lines === 0) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, d.currency);
  const late = d.total.over_60.lines > 0;
  const cell = (b: Bucket) => (b.lines ? `${b.lines} · ${m(b.money)}` : '–');

  return (
    <section className="card stack" id="rec-lag" aria-label="Bank reconciliation lag">
      <span className="muted">Bank reconciliation lag</span>
      <strong style={{ fontSize: 24, color: late ? 'var(--danger, #b42318)' : undefined }}>
        {d.total.lines} line{d.total.lines === 1 ? '' : 's'} · {m(d.total.money)}
      </strong>
      <p style={{ margin: 0 }}>{d.sentence}</p>
      <div style={{ overflowX: 'auto' }}>
        <table className="table">
          <thead>
            <tr><th>Account</th><th>8-30 days</th><th>31-60 days</th><th>Over 60 days</th><th>Oldest</th><th>Last reconciled</th></tr>
          </thead>
          <tbody>
            {d.accounts.slice(0, 8).map((a) => (
              <tr key={a.account_id}>
                <td>{a.code} {a.name}</td>
                <td>{cell(a.over_7)}</td>
                <td>{cell(a.over_30)}</td>
                <td style={{ color: a.over_60.lines ? 'var(--danger, #b42318)' : undefined }}>{cell(a.over_60)}</td>
                <td>{a.oldest_days} days</td>
                <td>{a.last_reconciled ?? 'Never'}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </section>
  );
}
