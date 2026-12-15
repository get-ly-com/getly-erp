import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';
import { toast } from '@/components/Toast';

// Bank Balance Guard (migration 5980): each bank account on its own, the first day it goes below zero or past its overdraft
// limit, and a transfer from an account with cash to spare. Same items and dates as Cash weather (13-week forecast).
// Owners, admins and accountants only; for anyone else, or before 5980 is applied, nothing is drawn.

type Account = {
  id: string; code: string; name: string; petty: boolean; is_main: boolean;
  balance: number; overdraft_limit: number; in_30d: number; out_30d: number; in_total: number; out_total: number;
  assumed_in: number; assumed_out: number; out_by_kind: Record<string, number>;
  low: number; low_on: string | null; below_zero_on: string | null; over_limit_on: string | null;
  status: 'ok' | 'overdraft' | 'short'; covered: number; short_left: number | null; spare: number;
};
type Transfer = { from_id: string; from_name: string; to_id: string; to_name: string; amount: number; by: string };
type Guard = {
  currency: string; headline: string; accounts: Account[]; transfers: Transfer[]; uncovered: number;
  short_count: number; company_short: boolean; basis: string;
};

const KIND_LABEL: Record<string, string> = {
  bill: 'bills', payment_run: 'payment runs', payroll: 'payroll', lease: 'leases', recurring_bill: 'recurring bills', adjustment: 'adjustments',
};
const day = (iso: string | null) => (iso ? new Date(`${iso}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' }) : '');

export default function BankBalanceGuard({ tenant }: { tenant: string }) {
  const [g, setG] = useState<Guard | null>(null);
  const [editing, setEditing] = useState<string | null>(null);
  const [draft, setDraft] = useState('');

  const load = useCallback(() => {
    let live = true;
    setG(null);
    rpc<Guard>('analytics', 'bank_guard').then((d) => live && setG(d)).catch(() => live && setG(null));
    return () => { live = false; };
  }, [tenant]);

  useEffect(() => load(), [load]);

  if (!g || !Array.isArray(g.accounts)) return null;
  const accounts = g.accounts.filter((a) => !a.petty);
  if (!accounts.length) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, g.currency);
  const bad = g.short_count > 0;

  const saveLimit = async (a: Account) => {
    const value = Number(draft);
    if (!Number.isFinite(value) || value < 0) { toast.error('Enter an overdraft limit of zero or more'); return; }
    try {
      await rpc('analytics', 'bank_guard_set_limit', { p_account: a.id, p_limit: value });
      toast.success('Overdraft limit saved', { detail: `${a.name}: ${m(value)}` });
      setEditing(null);
      load();
    } catch (err: any) {
      toast.error('Could not save the limit', { detail: err?.message });
    }
  };

  return (
    <section className="card stack" id="bank-guard" aria-label="Bank balance guard">
      <span><NewTag /><span className="muted">Bank balance guard</span></span>
      <strong style={{ fontSize: 18, color: bad ? 'var(--danger, #b42318)' : undefined }}>{g.headline}</strong>

      {!!g.transfers.length && (
        <div className="stack" style={{ gap: 4 }}>
          <span className="muted">Suggested transfers</span>
          {g.transfers.map((t, i) => (
            <p key={i} style={{ margin: 0 }}>
              Move <strong>{m(t.amount)}</strong> from {t.from_name} to {t.to_name} by {day(t.by)}.
            </p>
          ))}
          {g.uncovered > 0 && (
            <p className="muted" style={{ margin: 0 }}>
              {m(g.uncovered)} is still short after that. Collect overdue invoices or delay bills (see Cash weather).
            </p>
          )}
        </div>
      )}
      {!g.transfers.length && bad && (
        <p className="muted" style={{ margin: 0 }}>
          {g.company_short
            ? 'The company as a whole runs short, so moving cash between accounts will not fix it. See Cash weather for what will.'
            : 'No other account has cash to spare after its own bills.'}
        </p>
      )}

      <div style={{ overflowX: 'auto' }}>
        <table className="table" aria-label="Bank accounts">
          <thead>
            <tr><th>Account</th><th style={{ textAlign: 'right' }}>Balance</th><th style={{ textAlign: 'right' }}>Out, 30 days</th>
              <th style={{ textAlign: 'right' }}>In, 30 days</th><th>13-week outlook</th></tr>
          </thead>
          <tbody>
            {accounts.map((a) => {
              const kinds = Object.entries(a.out_by_kind || {}).filter(([, v]) => v > 0)
                .map(([k, v]) => `${KIND_LABEL[k] || k} ${m(v)}`).join(', ');
              const first = a.over_limit_on || a.below_zero_on;
              return (
                <tr key={a.id}>
                  <td>
                    {a.code} {a.name}{a.is_main ? ' (main)' : ''}
                    <div className="muted" style={{ fontSize: 12 }}>
                      {editing === a.id ? (
                        <span>
                          <input type="number" min={0} step="1" value={draft} aria-label={`Overdraft limit for ${a.name}`}
                            onChange={(e) => setDraft(e.target.value)} style={{ width: 110 }} />{' '}
                          <button className="link" onClick={() => saveLimit(a)}>Save</button>{' '}
                          <button className="link" onClick={() => setEditing(null)}>Cancel</button>
                        </span>
                      ) : (
                        <button className="link" onClick={() => { setEditing(a.id); setDraft(String(a.overdraft_limit || 0)); }}>
                          {a.overdraft_limit > 0 ? `Overdraft limit ${m(a.overdraft_limit)}` : 'Set overdraft limit'}
                        </button>
                      )}
                    </div>
                  </td>
                  <td style={{ textAlign: 'right', color: a.balance < 0 ? 'var(--danger, #b42318)' : undefined }}>{m(a.balance)}</td>
                  <td style={{ textAlign: 'right' }}>{m(a.out_30d)}</td>
                  <td style={{ textAlign: 'right' }}>{m(a.in_30d)}</td>
                  <td>
                    {a.status === 'ok' ? (
                      <span>Stays above zero (lowest {m(a.low)})</span>
                    ) : (
                      <span style={{ color: a.status === 'short' ? 'var(--danger, #b42318)' : 'var(--warn, #b54708)' }}>
                        {a.status === 'short'
                          ? (a.overdraft_limit > 0 ? `Past its limit on ${day(first)}` : `Below zero on ${day(first)}`)
                          : `In overdraft from ${day(first)}`}
                        {` (lowest ${m(a.low)}${a.low_on ? ` on ${day(a.low_on)}` : ''})`}
                      </span>
                    )}
                    {!!kinds && <div className="muted" style={{ fontSize: 12 }}>Going out: {kinds}</div>}
                  </td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
      <p className="muted" style={{ margin: 0, fontSize: 12 }}>
        {g.basis}
        {accounts.some((a) => a.assumed_out + a.assumed_in > 0)
          ? ' Items with no account of their own (recurring documents, first-time suppliers and customers) are counted on the main account.'
          : ''}
      </p>
    </section>
  );
}
