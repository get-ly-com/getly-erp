import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Bank fee watch (migration 7080): bank charges by bank account and month, with sudden jumps flagged.
// Owners, admins and accountants only; for anyone else, or before 7080 is applied, nothing is drawn.

type Month = { month: string; fees: number; lines: number; avg_before: number | null; flag: 'jump' | 'new' | null };
type Account = { account_id: string | null; code: string | null; name: string; months: Month[]; six_month_total: number; last_month: number; this_month: number };
type Flag = { account_id: string | null; name: string; month: string; fees: number; avg_before: number; kind: 'jump' | 'new'; extra: number };
type Watch = { currency: string; accounts: Account[]; flags: Flag[]; six_month_total: number; last_month_total: number; sentence: string };

const monthName = (iso: string) => new Date(`${iso}T00:00:00`).toLocaleDateString(undefined, { month: 'short' });

export default function BankFeeWatch() {
  const [w, setW] = useState<Watch | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Watch>('accounting', 'bf7080_bank_fees').then((d) => live && setW(d)).catch(() => live && setW(null));
    return () => { live = false; };
  }, []);

  if (!w || !w.accounts?.length) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, w.currency);

  return (
    <section className="card stack" id="bank-fees" aria-label="Bank fee watch">
      <span className="muted">Bank fee watch</span>
      <strong style={{ fontSize: 24 }}>{m(w.last_month_total)} <span className="muted" style={{ fontSize: 14 }}>bank charges last month</span></strong>
      <p style={{ margin: 0 }}>{w.sentence}</p>
      <div style={{ overflowX: 'auto' }}>
        <table className="table">
          <thead>
            <tr>
              <th scope="col">Account</th>
              {w.accounts[0].months.map((x) => <th scope="col" key={x.month} style={{ textAlign: 'right' }}>{monthName(x.month)}</th>)}
            </tr>
          </thead>
          <tbody>
            {w.accounts.slice(0, 6).map((a) => (
              <tr key={a.account_id ?? 'none'}>
                <td>{a.code ? `${a.code} ` : ''}{a.name}</td>
                {a.months.map((x) => (
                  <td key={x.month} style={{ textAlign: 'right', color: x.flag ? 'var(--danger, #b42318)' : undefined, fontWeight: x.flag ? 600 : undefined }}
                    title={x.flag ? `${x.flag === 'new' ? 'New charges' : 'Jump'}: about ${m(x.avg_before ?? 0)} a month before` : undefined}>
                    {x.fees ? m(x.fees) : '·'}
                  </td>
                ))}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {!!w.flags.length && (
        <p className="muted" style={{ margin: 0 }}>
          Flagged: {w.flags.slice(0, 3).map((f) => `${f.name} ${monthName(f.month)} ${m(f.fees)} (${f.kind === 'new' ? 'new' : `+${m(f.extra)}`})`).join(', ')}
        </p>
      )}
    </section>
  );
}
