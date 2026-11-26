import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import k from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// The teller's till for the day. Open it with the starting cash, take member deposits and
// withdrawals through it, then close it with a cash count. Any difference posts to Cash Over and Short.

export default function Teller() {
  return <AppShell><TellerApp /></AppShell>;
}

type Option = { id: string; name: string };
type Mine = { id: string; cash_account: string; business_date: string; opening_cash: number; expected: number; deposits: number; withdrawals: number; pending: number;
  txns: { id: string; kind: string; amount: number; status: string; account: number; member: string; created_at: string }[] };
type Session = { id: string; teller: string; business_date: string; status: string; opening_cash: number; expected: number; counted: number | null; difference: number | null; cash_account: string };
type Data = { mine: Mine | null; sessions: Session[]; accounts: { id: string; number: number; member: string; kind: string; balance: number; maturity_date: string | null }[];
  cash_accounts: Option[]; approval_limit: number };

const NOTES = ['5000', '1000', '500', '100', '50', '20', '10', '5', '1'];

function TellerApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [opening, setOpening] = useState<null | { cash: string; amount: string }>(null);
  const [txn, setTxn] = useState({ account_id: '', kind: 'deposit', amount: '', reference: '' });
  const [closing, setClosing] = useState<null | { counts: Record<string, string>; other: string; note: string }>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setData(await rpc<Data>('accounting', 'teller_overview')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);
  const act = (fn: () => Promise<void>) => run(async () => { try { setError(''); await fn(); await load(); } catch (err: any) { setError(err.message); } });

  const saveOpen = (e: FormEvent) => { e.preventDefault(); if (!opening) return; act(async () => {
    await rpc('accounting', 'open_teller_session', { p_cash_account: opening.cash, p_opening: Number(opening.amount) }); toast.success('Till opened'); setOpening(null);
  }); };
  const saveTxn = async (e: FormEvent) => { e.preventDefault(); if (!data?.mine) return;
    const acct = data.accounts.find((a) => a.id === txn.account_id);
    if (!(await confirmDialog(`${txn.kind === 'deposit' ? 'Take in' : 'Pay out'} ${money(Number(txn.amount))} for account ${acct?.number} (${acct?.member})?`))) return;
    act(async () => {
      const r = await rpc<{ status: string }>('accounting', 'request_deposit_txn', { p_data: { ...txn, session_id: data.mine!.id } });
      toast.success(r.status === 'pending' ? 'Waiting for approval' : 'Posted', r.status === 'pending' ? { detail: `Above ${money(data.approval_limit)}: a manager must approve it on the Deposits page` } : undefined);
      setTxn({ ...txn, amount: '', reference: '' });
    });
  };
  const counted = closing ? NOTES.reduce((n, k) => n + Number(k) * Number(closing.counts[k] || 0), 0) + Number(closing.other || 0) : 0;
  const saveClose = async (e: FormEvent) => { e.preventDefault(); if (!data?.mine || !closing) return;
    const diff = counted - Number(data.mine.expected);
    if (!(await confirmDialog(`Close the till with ${money(counted)} counted?${Math.abs(diff) >= 0.005 ? ` The ${diff < 0 ? 'shortage' : 'overage'} of ${money(Math.abs(diff))} posts to Cash Over and Short.` : ''}`))) return;
    const count: Record<string, number> = {};
    NOTES.forEach((k) => { if (Number(closing.counts[k])) count[k] = Number(closing.counts[k]); });
    if (Number(closing.other)) count.other = Number(closing.other);
    act(async () => {
      const r = await rpc<{ difference: number }>('accounting', 'close_teller_session', { p_session: data.mine!.id, p_counted: counted, p_count: count, p_note: closing.note });
      toast.success('Till closed', { detail: Number(r.difference) === 0 ? 'Cash balanced' : `Difference ${money(r.difference)}` }); setClosing(null);
    });
  };

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Teller didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={4} columns={5} />}</div>;
  const m = data.mine;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Teller" line="Your till for the day: open with your starting cash, take deposits and withdrawals, and close with a cash count.">
        {!m && <button className="primary" onClick={() => setOpening({ cash: data.cash_accounts[0]?.id || '', amount: '' })}>Open my till</button>}
        {m && <button onClick={() => setClosing({ counts: {}, other: '', note: '' })}>Close and count</button>}
      </PageHead>
      {error && <ErrorNotice title="Something went wrong" message={error} onRetry={load} />}
      {(() => {
        const stale = data.sessions.filter((s) => s.status === 'open' && s.id !== m?.id);
        const off = data.sessions.filter((s) => s.difference != null && Math.abs(Number(s.difference)) >= 0.005);
        const items = [
          m && m.pending > 0 && <li key="p"><b>{m.pending}</b> {m.pending === 1 ? 'transaction is' : 'transactions are'} waiting for a manager’s approval on the Deposits page.</li>,
          stale.length > 0 && <li key="o"><b>{stale.length}</b> other {stale.length === 1 ? 'till is' : 'tills are'} still open.</li>,
          off.length > 0 && <li key="d"><b>{off.length}</b> recent {off.length === 1 ? 'till' : 'tills'} closed with a cash difference.</li>,
        ].filter(Boolean);
        return items.length > 0 && <div className={`card ${k.attention}`} role="note" aria-label="Needs attention"><strong>Needs attention</strong><ul>{items}</ul></div>;
      })()}

      {opening && (
        <form className="card" onSubmit={saveOpen}>
          <h2>Open my till</h2>
          <div className="form-grid">
            <label>Cash account<select required value={opening.cash} onChange={(e) => setOpening({ ...opening, cash: e.target.value })}>
              {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></label>
            <label>Starting cash<input required type="number" min="0" step="0.01" value={opening.amount} onChange={(e) => setOpening({ ...opening, amount: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setOpening(null)}>Cancel</button><button className="primary" disabled={busy}>Open</button></div>
        </form>
      )}

      {m ? (
        <>
          <div className="stats">
            <div className="card"><span className="muted small">Till</span><strong>{m.cash_account}</strong><span className="muted small">{formatDate(m.business_date)}</span></div>
            <div className="card"><span className="muted small">Started with</span><strong>{money(m.opening_cash)}</strong></div>
            <div className="card"><span className="muted small">In / out</span><strong>{money(m.deposits)} / {money(m.withdrawals)}</strong></div>
            <div className="card"><span className="muted small">Should be in the till</span><strong>{money(m.expected)}</strong>{m.pending > 0 && <span className="muted small">{m.pending} waiting for approval</span>}</div>
          </div>

          {closing ? (
            <form className="card" onSubmit={saveClose}>
              <h2>Count the cash</h2>
              <div className="form-grid">
                {NOTES.map((k) => <label key={k}>{k} ×<input type="number" min="0" step="1" value={closing.counts[k] || ''} onChange={(e) => setClosing({ ...closing, counts: { ...closing.counts, [k]: e.target.value } })} /></label>)}
                <label>Coins and other (amount)<input type="number" min="0" step="0.01" value={closing.other} onChange={(e) => setClosing({ ...closing, other: e.target.value })} /></label>
                <label>Note<input maxLength={500} value={closing.note} onChange={(e) => setClosing({ ...closing, note: e.target.value })} /></label>
              </div>
              <p>Counted <strong>{money(counted)}</strong> · expected {money(m.expected)} · difference <strong>{money(counted - Number(m.expected))}</strong></p>
              <div className="form-actions"><button type="button" onClick={() => setClosing(null)}>Cancel</button><button className="primary" disabled={busy}>Close till</button></div>
            </form>
          ) : (
            <form className="card" onSubmit={saveTxn}>
              <h2>Cash at the counter</h2>
              <div className="form-grid">
                <label>Account<select required value={txn.account_id} onChange={(e) => setTxn({ ...txn, account_id: e.target.value })}>
                  <option value="">Choose an account</option>
                  {data.accounts.map((a) => <option key={a.id} value={a.id}>{a.number} · {a.member} · {money(a.balance)}</option>)}</select></label>
                <label>Type<select value={txn.kind} onChange={(e) => setTxn({ ...txn, kind: e.target.value })}><option value="deposit">Deposit (cash in)</option><option value="withdrawal">Withdrawal (cash out)</option></select></label>
                <label>Amount<input required type="number" min="0.01" step="0.01" value={txn.amount} onChange={(e) => setTxn({ ...txn, amount: e.target.value })} /></label>
                <label>Reference<input maxLength={120} value={txn.reference} onChange={(e) => setTxn({ ...txn, reference: e.target.value })} /></label>
              </div>
              <div className="form-actions"><button className="primary" disabled={busy}>Record</button></div>
            </form>
          )}

          {m.txns.length > 0 && (
            <div className="card table-wrap">
              <table className={k.collapse}>
                <thead><tr><th className={k.lo}>Time</th><th>Account</th><th>What</th><th className="num">Amount</th></tr></thead>
                <tbody>{m.txns.map((t) => (
                  <tr key={t.id} className={t.status !== 'posted' ? 'muted' : ''}>
                    <td className={k.lo}>{new Date(t.created_at).toLocaleTimeString()}</td><td>{t.account} · {t.member}</td>
                    <td>{t.kind === 'deposit' ? 'Deposit' : 'Withdrawal'}{t.status !== 'posted' && <span className="badge"> {t.status === 'pending' ? 'Waiting' : 'Rejected'}</span>}</td>
                    <td className="num">{money(t.amount)}</td>
                  </tr>))}
                </tbody>
              </table>
            </div>
          )}
        </>
      ) : !opening && <EmptyState title="Your till is closed" line="Open your till with the cash you start the day with. Each teller has their own till." />}

      {data.sessions.length > 0 && (
        <div className="card table-wrap">
          <strong>Recent tills</strong>
          <table className={k.collapse}>
            <thead><tr><th>Date</th><th>Teller</th><th className={k.lo}>Till</th><th className={`num ${k.lo}`}>Expected</th><th className={`num ${k.lo}`}>Counted</th><th className="num">Difference</th></tr></thead>
            <tbody>{data.sessions.map((s) => (
              <tr key={s.id}>
                <td>{formatDate(s.business_date)}{s.status === 'open' && <span className="badge"> Open</span>}</td><td>{s.teller}</td><td className={k.lo}>{s.cash_account}</td>
                <td className={`num ${k.lo}`}>{money(s.expected)}</td><td className={`num ${k.lo}`}>{s.counted == null ? '—' : money(s.counted)}</td>
                <td className="num">{s.difference == null ? '—' : Number(s.difference) === 0 ? 'Balanced' : <strong>{money(s.difference)}</strong>}</td>
              </tr>))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
