import { useCallback, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Account matching (8002): pair debits with the credits that clear them on clearing, suspense and accrual accounts.
// Suggestions follow fixed rules (same amount required, closer dates and same description score higher) and say why.

type Account = { id: string; code: string; name: string; type: string; open_lines: number; open_net: number; matched: number };
type Side = { number: number; date: string; memo: string };
type Suggestion = { debit_line: string; credit_line: string; amount: number; score: number; strength: 'strong' | 'good' | 'weak'; why: string; debit: Side; credit: Side };
type Open = { id: string; number: number; date: string; memo: string; debit: number; credit: number; age_days: number };
type Matched = { id: string; amount: number; score: number | null; why: string; on: string; debit_number: number; credit_number: number };
type Review = { base: string; open: { lines: number; net: number }; suggestions: Suggestion[]; unmatched: Open[]; matched: Matched[] };

const STRENGTH: Record<Suggestion['strength'], string> = { strong: 'Strong', good: 'Good', weak: 'Weak' };

export default function AccountMatching() {
  return <AppShell><MatchingApp /></AppShell>;
}

function MatchingApp() {
  const [list, setList] = useState<{ base: string; accounts: Account[]; can_edit: boolean } | null>(null);
  const [account, setAccount] = useState('');
  const [review, setReview] = useState<Review | null>(null);
  const [error, setError] = useState('');
  const [picked, setPicked] = useState<{ debit?: string; credit?: string }>({});
  const { busy, run } = useSubmit();

  const loadList = useCallback(async () => {
    try {
      setList(await rpc('analytics', 'gl8002_accounts'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);

  const loadReview = useCallback(async () => {
    if (!account) { setReview(null); return; }
    try {
      setReview(await rpc<Review>('analytics', 'gl8002_review', { p_account: account, p_days: 45 }));
      setPicked({});
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [account]);

  useEffect(() => { loadList(); }, [loadList]);
  useEffect(() => { loadReview(); }, [loadReview]);

  const refresh = async () => { await Promise.all([loadReview(), loadList()]); };

  const confirm = (debit: string, credit: string, score: number | null, why: string) => run(async () => {
    try {
      await rpc('analytics', 'gl8002_confirm', { p_debit_line: debit, p_credit_line: credit, p_score: score, p_why: why });
      toast.success('Matched');
      await refresh();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  const acceptStrong = () => run(async () => {
    const strong = review?.suggestions.filter((s) => s.strength === 'strong') ?? [];
    let done = 0;
    for (const s of strong) {
      try {
        await rpc('analytics', 'gl8002_confirm', { p_debit_line: s.debit_line, p_credit_line: s.credit_line, p_score: s.score, p_why: s.why });
        done += 1;
      } catch (err: any) {
        toast.error(`Entry #${s.debit.number} not matched`, { detail: err.message });
      }
    }
    toast.success(`${done} strong ${done === 1 ? 'pair' : 'pairs'} matched`);
    await refresh();
  });

  const undo = (m: Matched) => run(async () => {
    try {
      await rpc('analytics', 'gl8002_unmatch', { p_match: m.id });
      toast.success('Match undone');
      await refresh();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  const base = review?.base ?? list?.base;
  const canEdit = !!list?.can_edit;
  const strongCount = review?.suggestions.filter((s) => s.strength === 'strong').length ?? 0;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Account matching" line="Clearing, suspense and accrual accounts should come back to zero. Pair each amount in with the amount that clears it, and see what is still open." />

      {error && <ErrorNotice message={error} onRetry={refresh} />}

      {!list ? (!error && <SkeletonTable rows={4} columns={4} />) : list.accounts.length === 0 ? (
        <div className="card"><EmptyState icon="check" title="Nothing open" line="Every line on your asset and liability accounts is matched." /></div>
      ) : (
        <div className="card">
          <label>Account
            <select value={account} onChange={(e) => setAccount(e.target.value)}>
              <option value="">Choose an account</option>
              {list.accounts.map((a) => (
                <option key={a.id} value={a.id}>{a.code} {a.name}: {a.open_lines} open, {money(a.open_net, list.base)}</option>
              ))}
            </select>
          </label>
          {review && <p className="muted small">{review.open.lines} open lines, net {money(review.open.net, base)} still to clear.</p>}
        </div>
      )}

      {review && (
        <>
          <div className="card table-wrap" aria-live="polite">
            <div className="row-actions">
              <h2>Suggested pairs</h2>
              {canEdit && strongCount > 0 && <button className="primary" disabled={busy} onClick={acceptStrong}>Match all {strongCount} strong</button>}
            </div>
            {review.suggestions.length === 0 ? <p className="muted">No pairs with the same amount within 45 days.</p> : (
              <table>
                <thead><tr><th>Amount</th><th>Amount in</th><th>Amount out</th><th>How sure</th><th>Why</th><th /></tr></thead>
                <tbody>
                  {review.suggestions.map((s) => (
                    <tr key={s.debit_line}>
                      <td className="num">{money(s.amount, base)}</td>
                      <td className="wrap">#{s.debit.number} {formatDate(s.debit.date)} {s.debit.memo}</td>
                      <td className="wrap">#{s.credit.number} {formatDate(s.credit.date)} {s.credit.memo}</td>
                      <td>{STRENGTH[s.strength]} ({s.score})</td>
                      <td className="wrap">{s.why}</td>
                      <td>{canEdit && <button className="small" disabled={busy} onClick={() => confirm(s.debit_line, s.credit_line, s.score, s.why)}>Match</button>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </div>

          <div className="card table-wrap">
            <div className="row-actions">
              <h2>Still open</h2>
              {canEdit && picked.debit && picked.credit && (
                <button className="primary" disabled={busy} onClick={() => confirm(picked.debit!, picked.credit!, null, 'Matched by hand')}>Match the two picked lines</button>
              )}
            </div>
            {review.unmatched.length === 0 ? <p className="muted">Nothing else open.</p> : (
              <>
                {canEdit && <p className="muted small">Pick one amount in and one amount out of the same size to match them by hand.</p>}
                <table>
                  <thead><tr>{canEdit && <th />}<th>Date</th><th>Entry</th><th>Description</th><th className="num">In</th><th className="num">Out</th><th className="num">Days open</th></tr></thead>
                  <tbody>
                    {review.unmatched.map((u) => {
                      const side = u.debit > 0 ? 'debit' : 'credit';
                      return (
                        <tr key={u.id}>
                          {canEdit && <td><input type="checkbox" aria-label={`Pick entry ${u.number}`} checked={picked[side] === u.id}
                            onChange={(e) => setPicked({ ...picked, [side]: e.target.checked ? u.id : undefined })} /></td>}
                          <td>{formatDate(u.date)}</td>
                          <td>#{u.number}</td>
                          <td className="wrap">{u.memo}</td>
                          <td className="num">{u.debit ? money(u.debit, base) : ''}</td>
                          <td className="num">{u.credit ? money(u.credit, base) : ''}</td>
                          <td className="num">{u.age_days}</td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </>
            )}
          </div>

          {review.matched.length > 0 && (
            <div className="card table-wrap">
              <h2>Recently matched</h2>
              <table>
                <thead><tr><th>Entries</th><th className="num">Amount</th><th>Why</th><th>When</th><th /></tr></thead>
                <tbody>
                  {review.matched.map((m) => (
                    <tr key={m.id}>
                      <td>#{m.debit_number} with #{m.credit_number}</td>
                      <td className="num">{money(m.amount, base)}</td>
                      <td className="wrap">{m.why}</td>
                      <td>{formatDate(m.on)}</td>
                      <td>{canEdit && <button className="small" disabled={busy} onClick={() => undo(m)}>Undo</button>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}
    </div>
  );
}
