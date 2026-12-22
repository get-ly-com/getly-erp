import { FormEvent, useEffect, useRef, useState } from 'react';
import { Amount, PageHead, StatusPill, styles } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import FeeFinder from '@/components/FeeFinder';
import BankImport from '@/components/BankImport';
import BankRuleSplits, { RuleSplit, cleanSplits } from '@/components/BankRuleSplits';
import ReconciliationHistory from '@/components/ReconciliationHistory';
import BankBalanceGuard from '@/components/BankBalanceGuard';
import RecLagCard from '@/components/RecLagCard';
import BankFeeWatch from '@/components/BankFeeWatch';
import { celebrate } from '@/components/Celebrate';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, ApiError, formatDate, money, today } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import Segmented from '@/components/ui/Segmented';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Banking() {
  return <AppShell><BankingApp /></AppShell>;
}

function BankingApp() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const [accounts, setAccounts] = useState<any[]>([]);
  const [accountId, setAccountId] = useState('');
  const [tab, setTab] = useState<'lines' | 'reconcile' | 'rules' | 'feeds'>('lines');
  const [error, setError] = useState('');
  const [ready, setReady] = useState(false);

  useEffect(() => {
    api.get('/api/accounting/accounts')
      .then((rows) => {
        const banks = rows.filter((account: any) => account.is_cash && account.is_active);
        setAccounts(rows.filter((account: any) => account.is_active));
        if (banks[0]) setAccountId(banks[0].id);
      })
      .catch((err) => setError(err.message))
      .finally(() => setReady(true));
  }, []);

  const banks = accounts.filter((account) => account.is_cash);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Banking" line="Match your bank statement to your books, then reconcile to lock it in." />
      <RecLagCard />

      <div className="report-filters">
        <label>Account
          <select value={accountId} onChange={(e) => setAccountId(e.target.value)}>
            {banks.map((account) => (
              <option key={account.id} value={account.id}>{account.code} {account.name}</option>
            ))}
          </select>
        </label>
      </div>

      {account?.isManager && tenant && <FeeFinder tenant={tenant} />}
      {account?.isManager && tenant && <BankBalanceGuard tenant={tenant} />}

      <div className="tabs" role="tablist" aria-label="Banking">
        <button role="tab" aria-selected={tab === 'lines'} className={tab === 'lines' ? 'active' : ''} onClick={() => setTab('lines')}>Statement lines</button>
        <button role="tab" aria-selected={tab === 'reconcile'} className={tab === 'reconcile' ? 'active' : ''} onClick={() => setTab('reconcile')}>Reconcile</button>
        <button role="tab" aria-selected={tab === 'rules'} className={tab === 'rules' ? 'active' : ''} onClick={() => setTab('rules')}>Rules</button>
        <button role="tab" aria-selected={tab === 'feeds'} className={tab === 'feeds' ? 'active' : ''} onClick={() => setTab('feeds')}>Bank feeds</button>
      </div>

      {error && <ErrorNotice title="Bank accounts didn’t load" message={error} />}
      {['owner', 'admin', 'accountant'].includes(account?.role ?? '') && <BankFeeWatch />}

      {!ready && <SkeletonTable rows={6} columns={4} />}
      {ready && !accountId && tab !== 'rules' && tab !== 'feeds' && (
        <div className="card">
          <EmptyState
            icon="bank"
            title="No bank account yet"
            line="Add a bank or cash account to your chart of accounts, then import its statement here."
            action={{ label: 'Open chart of accounts', href: '/dashboard/accounting/accounts' }}
          />
        </div>
      )}
      {accountId && tab === 'lines' && <StatementLines key={accountId} accountId={accountId} accounts={accounts} />}
      {accountId && tab === 'reconcile' && <Reconcile key={accountId} accountId={accountId} />}
      {tab === 'rules' && <Rules accounts={accounts} />}
      {tab === 'feeds' && <Feeds onSynced={(id) => { if (id) setAccountId(id); setTab('lines'); }} />}
    </div>
  );
}

const unmatchedIn = (rows: any[]) => rows.filter((line) => line.status === 'unmatched').length;

function StatementLines({ accountId, accounts }: { accountId: string; accounts: any[] }) {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [lines, setLines] = useState<any[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [importing, setImporting] = useState(false);
  const [posting, setPosting] = useState<any>(null);
  const [ruleHits, setRuleHits] = useState<Record<string, any>>({});
  const [suggestions, setSuggestions] = useState<any[]>([]);
  const [show, setShow] = useState<'all' | 'unmatched' | 'matched' | 'ignored'>('all');
  const [q, setQ] = useState('');
  const head = useRef<HTMLDivElement>(null);

  const load = async () => {
    try {
      const [lineRows, hits] = await Promise.all([
        api.get(`/api/accounting/bank/lines?account_id=${accountId}`),
        api.get(`/api/accounting/bank/rules/matches?account_id=${accountId}`)
      ]);
      setLines(lineRows);
      setRuleHits(Object.fromEntries(hits.map((hit: any) => [hit.line_id, hit])));
      setSuggestions(await rpc<any[]>('accounting', 'bank_suggestions_for', { p_account: accountId }).catch(() => []));
      setError('');
      return lineRows as any[];
    } catch (err: any) {
      setError(err.message);
      return null;
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    load();
  }, []);

  // The last line to sort out is a real win: the statement and the books agree
  const cheerIfDone = (before: number, after: any[] | null) => {
    if (!after || before === 0 || after.length === 0 || unmatchedIn(after) > 0) return false;
    celebrate({ from: head.current });
    toast.success('Statement fully matched', { detail: 'Every line is matched or sorted. Your books agree with the bank.' });
    return true;
  };

  const { busy, run: once } = useSubmit();
  // One action at a time, so a double click cannot repeat it
  const run = (action: () => Promise<unknown>, title?: string, detail?: string, undo?: () => void) => once(async () => {
    const before = unmatchedIn(lines);
    try {
      await action();
      const after = await load();
      if (cheerIfDone(before, after)) return;
      if (title) toast.success(title, { detail, action: undo ? { label: 'Undo', onClick: undo } : undefined });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const match = (line: any) => run(
    () => api.post(`/api/accounting/bank/lines/${line.id}/match`, { journal_line_id: line.suggested_line_id }),
    'Matched', `${money(line.amount)} on ${formatDate(line.line_date)} now ties to ${line.suggested_memo || 'its entry'}.`,
    () => run(() => api.post(`/api/accounting/bank/lines/${line.id}/unmatch`, {}), 'Match undone')
  );
  const ignore = (line: any) => run(
    () => api.post(`/api/accounting/bank/lines/${line.id}/ignore`, { ignored: true }),
    'Line ignored', 'It stays out of matching. Restore it any time.',
    () => run(() => api.post(`/api/accounting/bank/lines/${line.id}/ignore`, { ignored: false }), 'Line restored')
  );

  const suggest = () => once(async () => {
    try {
      const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
      const response = await fetch('/api/banking/suggest', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
        body: JSON.stringify({ tenant, account: accountId })
      });
      const json = await response.json().catch(() => null);
      if (!response.ok) throw new ApiError(json?.error || 'That didn’t work. Please try again.', response.status);
      await load();
      if (!json.looked_at) toast.info('Nothing for AI to look at', { detail: 'Every unmatched line already has a match, a rule or a suggestion.' });
      else toast.success(`${json.suggested} ${json.suggested === 1 ? 'suggestion' : 'suggestions'} ready`, {
        detail: `AI looked at ${json.looked_at} ${json.looked_at === 1 ? 'line' : 'lines'}. Nothing is posted until you accept.`
      });
    } catch (err: any) {
      toast.error('AI matching didn’t work', { detail: err.message });
    }
  });
  const decide = (suggestion: any, accept: boolean) => run(
    () => rpc('accounting', accept ? 'accept_bank_suggestion' : 'reject_bank_suggestion', { p_suggestion: suggestion.id }),
    accept ? 'Done' : undefined,
    accept ? `${money(suggestion.amount)} is now ${suggestion.kind === 'account' ? `posted to ${suggestion.target}` : `paid against ${suggestion.target}`}.` : undefined
  );

  const toReview = unmatchedIn(lines);
  const hitCount = Object.keys(ruleHits).length;
  const needle = q.trim().toLowerCase();
  const shownLines = lines.filter((line) => (show === 'all' || line.status === show)
    && (!needle || `${line.description || ''} ${line.amount}`.toLowerCase().includes(needle)));
  const staleCutoff = new Date(Date.now() - 30 * 86400000).toISOString().slice(0, 10);
  const stale = lines.filter((line) => line.status === 'unmatched' && String(line.line_date) < staleCutoff).length;

  return (
    <>
      <div className="page-head" ref={head}>
        <span className="muted">
          {loading ? '' : lines.length === 0 ? 'No lines yet' : toReview === 0 ? 'All caught up' : `${toReview} ${toReview === 1 ? 'line' : 'lines'} to review`}
        </span>
        <div className="row-actions">
          {hitCount > 0 && (
            <button disabled={busy} onClick={async () => {
              if ((await confirmDialog(`Post ${hitCount} lines using your bank rules?`))) {
                const before = unmatchedIn(lines);
                once(async () => {
                  try {
                    const result = await api.post('/api/accounting/bank/rules/apply', { account_id: accountId });
                    const after = await load();
                    if (cheerIfDone(before, after) && !result.skipped) return;
                    toast.success(`Posted ${result.posted} ${result.posted === 1 ? 'line' : 'lines'}`, {
                      detail: result.skipped ? `${result.skipped} could not be posted, for example because their date is locked.` : 'Your rules did the sorting.'
                    });
                  } catch (err: any) {
                    setError(err.message);
                  }
                });
              }
            }}>Post {hitCount} with rules</button>
          )}
          {canEdit && toReview > 0 && <button disabled={busy} onClick={suggest}>Suggest matches with AI</button>}
          <button className="primary" onClick={() => setImporting(true)}>Import statement</button>
        </div>
      </div>

      {error && <ErrorNotice title="Statement lines didn’t load" message={error} onRetry={load} />}

      {!loading && (stale > 0 || hitCount > 0) && (
        <div className={`card ${styles.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {stale > 0 && <li>{stale} unmatched {stale === 1 ? 'line is' : 'lines are'} over 30 days old. <button type="button" className="small" onClick={() => { setShow('unmatched'); setQ(''); }}>Show unmatched</button></li>}
            {hitCount > 0 && <li>{hitCount} {hitCount === 1 ? 'line matches' : 'lines match'} a bank rule and can be posted in one go.</li>}
          </ul>
        </div>
      )}

      {suggestions.length > 0 && (
        <div className="card table-wrap" aria-live="polite">
          <h2>AI suggestions <span className="muted small">Check each one. Nothing is posted until you accept.</span></h2>
          <table>
            <thead><tr><th>Date</th><th>Statement line</th><th className="num">Amount</th><th>Suggestion</th><th className="num">Sure</th><th /></tr></thead>
            <tbody>
              {suggestions.map((s) => (
                <tr key={s.id}>
                  <td>{formatDate(s.line_date)}</td>
                  <td className="wrap">{s.description}</td>
                  <td className="num"><Amount value={s.amount} /></td>
                  <td className="wrap">
                    {s.kind === 'account' ? 'Post to ' : 'Payment of '}<strong>{s.target}</strong>
                    {s.reason && <span className={styles.rowSub}>{s.reason}</span>}
                  </td>
                  <td className="num"><span className={`badge ${s.confidence >= 85 ? 'approved' : s.confidence >= 60 ? 'pending' : 'draft'}`}>{s.confidence}%</span></td>
                  <td>
                    {canEdit && (
                      <div className="row-actions">
                        <button className="small" disabled={busy} onClick={() => decide(s, true)}>Accept</button>
                        <button className="small ghost" disabled={busy} onClick={() => decide(s, false)}>Reject</button>
                      </div>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {loading ? <SkeletonTable rows={6} columns={4} /> : lines.length === 0 ? (
        <div className="card">
          <EmptyState
            icon="bank"
            title="No statement lines yet"
            line="Download a CSV statement from your bank and import it. We suggest a match for each line."
            action={canEdit ? { label: 'Import statement', onClick: () => setImporting(true) } : undefined}
          />
        </div>
      ) : (
        <div className="card table-wrap">
          <div className={styles.listBar}>
            <label className={styles.search}><span className="sr-only">Search statement lines</span>
              <input type="search" placeholder="Search description or amount" value={q} onChange={(e) => setQ(e.target.value)} />
            </label>
            <Segmented size="sm" label="Line status" value={show} onChange={setShow} options={[
              { value: 'all', label: `All ${lines.length}` },
              { value: 'unmatched', label: `To review ${toReview}` },
              { value: 'matched', label: `Matched ${lines.filter((line) => line.status === 'matched').length}` },
              { value: 'ignored', label: `Ignored ${lines.filter((line) => line.status === 'ignored').length}` }
            ]} />
          </div>
          {shownLines.length === 0 ? (
            <EmptyState compact icon="search" title="No lines match" line="Try another search or status."
              action={{ label: 'Clear filters', onClick: () => { setQ(''); setShow('all'); } }} />
          ) : (
          <table className={styles.collapse}>
            <thead><tr><th className={styles.lo}>Date</th><th>Description</th><th className="num">Amount</th><th>Status</th><th /></tr></thead>
            <tbody>
              {shownLines.map((line) => (
                <tr key={line.id}>
                  <td className={styles.lo}>{formatDate(line.line_date)}</td>
                  <td className="wrap">
                    {line.description}
                    {line.status === 'matched' && <span className={styles.rowSub}>{line.matched_memo}</span>}
                    {line.suggested_line_id && <span className={styles.rowSub}>Looks like: {line.suggested_memo}, {formatDate(line.suggested_date)}</span>}
                    {ruleHits[line.id] && <span className={styles.rowSub}>Rule “{ruleHits[line.id].rule_name}”: post to {ruleHits[line.id].account_label}</span>}
                  </td>
                  <td className="num"><Amount value={line.amount} /></td>
                  <td><StatusPill status={line.reconciled ? 'reconciled' : line.status} /></td>
                  <td>
                    <div className="row-actions">
                      {line.suggested_line_id && <button className="small" disabled={busy} onClick={() => match(line)}>Match</button>}
                      {ruleHits[line.id] && (
                        <button className="small" disabled={busy} onClick={() => run(
                          () => api.post('/api/accounting/bank/rules/apply', { account_id: accountId, line_ids: [line.id] }),
                          'Posted with your rule', `${money(line.amount)} went to ${ruleHits[line.id].account_label}.`
                        )}>Use rule</button>
                      )}
                      {line.status === 'unmatched' && (
                        <>
                          <button className="small" onClick={() => setPosting(line)}>Post</button>
                          <button className="small" disabled={busy} onClick={() => ignore(line)}>Ignore</button>
                        </>
                      )}
                      {line.status === 'ignored' && (
                        <button className="small" disabled={busy} onClick={() => run(() => api.post(`/api/accounting/bank/lines/${line.id}/ignore`, { ignored: false }), 'Line restored', 'It is back in the list to review.')}>Restore</button>
                      )}
                      {line.status === 'matched' && !line.reconciled && (
                        <button className="small" disabled={busy} onClick={() => run(() => api.post(`/api/accounting/bank/lines/${line.id}/unmatch`, {}), 'Match undone', 'The line is back in the list to review.')}>Unmatch</button>
                      )}
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          )}
        </div>
      )}

      {importing && (
        <BankImport
          accountId={accountId}
          onClose={() => setImporting(false)}
          onSaved={async (message) => {
            toast.success('Statement imported', { detail: message });
            await load();
          }}
        />
      )}
      {posting && (
        <PostForm
          line={posting}
          accounts={accounts.filter((account) => account.id !== accountId && !['1200', '2000'].includes(account.code))}
          onClose={() => setPosting(null)}
          onSaved={async () => {
            const before = unmatchedIn(lines);
            const after = await load();
            if (!cheerIfDone(before, after)) toast.success('Posted to the books', { detail: `${money(posting.amount)} on ${formatDate(posting.line_date)} is recorded.` });
          }}
        />
      )}
    </>
  );
}

function PostForm({ line, accounts, onClose, onSaved }: { line: any; accounts: any[]; onClose: () => void; onSaved: () => void }) {
  const [accountId, setAccountId] = useState('');
  const [memo, setMemo] = useState(line.description);
  const [error, setError] = useState('');

  const { busy, run: once } = useSubmit();
  const save = () => once(async () => {
    try {
      await api.post(`/api/accounting/bank/lines/${line.id}/post`, { account_id: accountId, memo });
      await onSaved();
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <Modal title={`Post ${money(line.amount)} to the books`} onClose={onClose}>
      <p className="muted">Use this for money the books don't have yet, such as a bank fee. Customer and vendor money should be matched to its payment instead.</p>
      <div className="form-grid">
        <label>Account
          <select required value={accountId} onChange={(e) => setAccountId(e.target.value)}>
            <option value="">Choose an account</option>
            {accounts.map((account) => <option key={account.id} value={account.id}>{account.code} {account.name}</option>)}
          </select>
        </label>
        <label>Description<input value={memo} onChange={(e) => setMemo(e.target.value)} /></label>
      </div>
      {error && <ErrorNotice message={error} />}
      <div className="form-actions">
        <button className="primary" disabled={busy || !accountId} onClick={save}>Post</button>
        <button type="button" onClick={onClose}>Cancel</button>
      </div>
    </Modal>
  );
}

function Reconcile({ accountId }: { accountId: string }) {
  const [asOf, setAsOf] = useState(today());
  const [balance, setBalance] = useState('');
  const [status, setStatus] = useState<any>(null);
  const [error, setError] = useState('');
  const [finished, setFinished] = useState(0);
  const finishButton = useRef<HTMLButtonElement>(null);

  const load = async () => {
    try {
      setStatus(await api.get(`/api/accounting/bank/reconcile?account_id=${accountId}&as_of=${asOf}`));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, [asOf]);

  const { busy, run: once } = useSubmit();
  // One action at a time, so a double click cannot repeat it
  const run = (action: () => Promise<unknown>, title?: string, detail?: string) => once(async () => {
    try {
      await action();
      await load();
      if (title) toast.success(title, { detail });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const unclear = async (item: any) => {
    if ((await confirmDialog('Unclear this item? If it was posted from a statement line, that entry is reversed.'))) {
      run(() => api.post(`/api/accounting/bank/lines/${item.bank_line_id}/unmatch`, {}), 'Item uncleared', 'It is back in the list of items not cleared yet.');
    }
  };

  // Reconciling to the bank's own balance is a real win, so it gets a small celebration
  const finish = () =>
    once(async () => {
      try {
        await api.post('/api/accounting/bank/reconcile', { account_id: accountId, statement_date: asOf, statement_balance: balance });
        await load();
        celebrate({ from: finishButton.current });
        toast.success(`Reconciled to ${formatDate(asOf)}`, { detail: 'Your books match the bank. Cleared items up to that date are now locked.' });
        setBalance('');
        setFinished((n) => n + 1);
      } catch (err: any) {
        setError(err.message);
      }
    });

  if (!status) return error ? <ErrorNotice message={error} onRetry={load} /> : <><SkeletonStats count={3} /><SkeletonTable rows={4} columns={4} /></>;

  const cents = (value: unknown) => Math.round(Number(value) * 100);
  const difference = (cents(balance) - cents(status.cleared_balance)) / 100;

  return (
    <>
      <div className="report-filters">
        <label>Statement date<input type="date" value={asOf} onChange={(e) => e.target.value && setAsOf(e.target.value)} /></label>
        <label>Statement ending balance<input type="number" step="0.01" value={balance} onChange={(e) => setBalance(e.target.value)} /></label>
      </div>

      {status.last_reconciled && <p className="muted">Last reconciled to {formatDate(status.last_reconciled)}</p>}
      {error && <ErrorNotice message={error} onRetry={load} />}

      <div className="stats">
        <div className="card"><div className="stat-label">Book balance</div><div className="stat-value"><Amount value={status.book_balance} /></div></div>
        <div className="card"><div className="stat-label">Cleared</div><div className="stat-value"><Amount value={status.cleared_balance} /></div></div>
        <div className="card">
          <div className="stat-label">Difference</div>
          <div className="stat-value">{balance === '' ? <span className="muted">Enter the balance</span> : difference === 0 ? <span style={{ color: 'var(--good)' }}>{money(0)}</span> : <Amount value={difference} />}</div>
        </div>
      </div>

      <div className="form-actions">
        <button ref={finishButton} className="primary" disabled={busy || balance === '' || difference !== 0} onClick={finish}>Finish reconciliation</button>
        {balance !== '' && difference !== 0 && <span className="muted">Clear items until the difference is zero.</span>}
      </div>

      <div className="card table-wrap">
        <h2>Not cleared yet</h2>
        {status.uncleared.length === 0 ? (
          <EmptyState compact tone="done" icon="paid" title="Everything has cleared" line="Nothing is waiting on the bank." />
        ) : (
          <table>
            <thead><tr><th>#</th><th>Date</th><th>Description</th><th className="num">Amount</th><th /></tr></thead>
            <tbody>
              {status.uncleared.map((item: any) => (
                <tr key={item.id}>
                  <td>{item.entry_number}</td>
                  <td>{formatDate(item.entry_date)}</td>
                  <td className="wrap">{item.memo}</td>
                  <td className="num"><Amount value={item.amount} /></td>
                  <td className="num"><button className="small" disabled={busy} onClick={() => run(() => api.post('/api/accounting/bank/clear', { journal_line_id: item.id }), 'Cleared', `${money(item.amount)} counts toward the cleared balance.`)}>Clear</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      <div className="card table-wrap">
        <h2>Cleared</h2>
        {status.cleared.length === 0 ? (
          <EmptyState compact icon="bank" title="Nothing cleared yet" line="Items you clear since the last reconciliation show up here." />
        ) : (
          <table>
            <thead><tr><th>#</th><th>Date</th><th>Description</th><th className="num">Amount</th><th /></tr></thead>
            <tbody>
              {status.cleared.map((item: any) => (
                <tr key={item.bank_line_id}>
                  <td>{item.entry_number}</td>
                  <td>{formatDate(item.entry_date)}</td>
                  <td className="wrap">{item.memo}</td>
                  <td className="num"><Amount value={item.amount} /></td>
                  <td className="num"><button className="small" disabled={busy} onClick={() => unclear(item)}>Unclear</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      <ReconciliationHistory accountId={accountId} refreshKey={finished} />
    </>
  );
}

const DIRECTIONS: Record<string, string> = { any: 'Money in or out', in: 'Money in', out: 'Money out' };
const blankRule = { name: '', match_text: '', direction: 'out', min_amount: '', max_amount: '', bank_account_id: '', account_id: '', memo: '', position: '100', is_active: true, splits: [] as RuleSplit[] };

// Rules post routine statement lines, such as bank fees or subscriptions, without choosing an account each time
function Rules({ accounts }: { accounts: any[] }) {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [rules, setRules] = useState<any[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [form, setForm] = useState<any>(null);

  const load = async () => {
    try {
      setRules(await api.get('/api/accounting/bank/rules'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const { busy, run: once } = useSubmit();
  // One action at a time, so a double click cannot repeat it
  const run = (action: () => Promise<unknown>, title?: string, detail?: string, undo?: () => void) => once(async () => {
    try {
      await action();
      await load();
      if (title) toast.success(title, { detail, action: undo ? { label: 'Undo', onClick: undo } : undefined });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const setActive = (rule: any, is_active: boolean, undoing = false): Promise<unknown> => run(
    () => api.post('/api/accounting/bank/rules', { ...rule, is_active }),
    undoing ? (is_active ? 'Rule resumed' : 'Rule paused') : is_active ? `${rule.name} resumed` : `${rule.name} paused`,
    undoing ? undefined : is_active ? 'It suggests postings again.' : 'It stops suggesting postings until you resume it.',
    undoing ? undefined : () => { setActive(rule, !is_active, true); }
  );

  const amounts = (rule: any) => {
    if (rule.min_amount === null && rule.max_amount === null) return 'Any amount';
    if (rule.min_amount === null) return `Up to ${money(rule.max_amount)}`;
    if (rule.max_amount === null) return `${money(rule.min_amount)} or more`;
    return `${money(rule.min_amount)} to ${money(rule.max_amount)}`;
  };

  return (
    <>
      <div className="page-head">
        <span className="muted">Statement lines whose description contains the words you give are suggested for posting to the rule&apos;s account. Rules are tried in order and the first that fits wins. Lines that look like a recorded payment are always left for matching.</span>
        <button className="primary" onClick={() => setForm(blankRule)}>New rule</button>
      </div>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {loading ? <SkeletonTable rows={4} columns={5} /> : rules.length === 0 ? (
        <div className="card">
          <EmptyState
            icon="sparkle"
            title="No rules yet"
            line="Add one for bank fees, card charges or anything else that turns up every month. We sort them for you after that."
            action={canEdit ? { label: 'New rule', onClick: () => setForm(blankRule) } : undefined}
          />
        </div>
      ) : (
      <div className="card table-wrap">
        {(
          <table>
            <thead><tr><th>Order</th><th>Rule</th><th>Description contains</th><th>When</th><th>Post to</th><th /></tr></thead>
            <tbody>
              {rules.map((rule) => (
                <tr key={rule.id}>
                  <td>{rule.position}</td>
                  <td className="wrap">{rule.name}{!rule.is_active && <> <StatusPill status="paused" /></>}</td>
                  <td className="wrap">&ldquo;{rule.match_text}&rdquo;</td>
                  <td className="wrap">
                    {DIRECTIONS[rule.direction]} · {amounts(rule)}
                    {rule.bank_account && <div className="muted">Only {rule.bank_account.code} {rule.bank_account.name}</div>}
                  </td>
                  <td className="wrap">{rule.account?.code} {rule.account?.name}{rule.splits?.length > 0 && <div className="muted">What is left after {rule.splits.length} {rule.splits.length === 1 ? 'split' : 'splits'}</div>}{rule.memo && <div className="muted">As &ldquo;{rule.memo}&rdquo;</div>}</td>
                  <td>
                    <div className="row-actions">
                      <button onClick={() => setForm({
                        ...rule,
                        min_amount: rule.min_amount ?? '',
                        max_amount: rule.max_amount ?? '',
                        bank_account_id: rule.bank_account_id || '',
                        memo: rule.memo || '',
                        position: String(rule.position)
                      })}>Edit</button>
                      <button disabled={busy} onClick={() => setActive(rule, !rule.is_active)}>{rule.is_active ? 'Pause' : 'Resume'}</button>
                      <button className="small danger" onClick={async () => {
                        if ((await confirmDialog(`Delete the rule "${rule.name}"? Lines already posted stay as they are.`))) {
                          run(() => api.delete(`/api/accounting/bank/rules/${rule.id}`), 'Rule deleted', 'Lines it already posted stay as they are.');
                        }
                      }}>Delete</button>
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
      )}

      {form && <RuleForm initial={form} accounts={accounts} onClose={() => setForm(null)} onSaved={load} />}
    </>
  );
}

function RuleForm({ initial, accounts, onClose, onSaved }: { initial: any; accounts: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState<any>(initial);
  const [error, setError] = useState('');
  const set = (field: string, value: unknown) => setForm({ ...form, [field]: value });
  const banks = accounts.filter((account) => account.is_cash);
  const targets = accounts.filter((account) => account.id !== form.bank_account_id && !['1200', '2000'].includes(account.code));

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const { id, name, match_text, direction, min_amount, max_amount, bank_account_id, account_id, memo, position, is_active } = form;
        const rule = { id, name, match_text, direction, min_amount, max_amount, bank_account_id, account_id, memo, position, is_active };
        const splits = cleanSplits(form.splits);
        if (splits.length || initial.splits?.length) await rpc('accounting', 'save_split_bank_rule', { p_rule: { ...rule, splits } });
        else await api.post('/api/accounting/bank/rules', rule);
        toast.success(id ? 'Rule saved' : 'Rule added', { detail: `Lines with “${match_text}” will be suggested for posting.` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={form.id ? 'Edit bank rule' : 'New bank rule'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={80} placeholder="Bank fees" value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Description contains<input required maxLength={120} placeholder="fee" value={form.match_text} onChange={(e) => set('match_text', e.target.value)} /></label>
          <label>Applies to
            <select value={form.direction} onChange={(e) => set('direction', e.target.value)}>
              {Object.entries(DIRECTIONS).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
          <label>Bank account
            <select value={form.bank_account_id} onChange={(e) => set('bank_account_id', e.target.value)}>
              <option value="">Any bank account</option>
              {banks.map((account) => <option key={account.id} value={account.id}>{account.code} {account.name}</option>)}
            </select>
          </label>
          <label>Smallest amount<input type="number" min="0" step="0.01" placeholder="Any" value={form.min_amount} onChange={(e) => set('min_amount', e.target.value)} /></label>
          <label>Largest amount<input type="number" min="0" step="0.01" placeholder="Any" value={form.max_amount} onChange={(e) => set('max_amount', e.target.value)} /></label>
          <label>{form.splits?.length ? 'Post the rest to' : 'Post to account'}
            <select required value={form.account_id} onChange={(e) => set('account_id', e.target.value)}>
              <option value="">Choose an account</option>
              {targets.map((account) => <option key={account.id} value={account.id}>{account.code} {account.name}</option>)}
            </select>
          </label>
          <label>Description in the books<input maxLength={200} placeholder="Keep the bank's wording" value={form.memo} onChange={(e) => set('memo', e.target.value)} /></label>
          <label>Order<input type="number" min="0" max="9999" step="1" value={form.position} onChange={(e) => set('position', e.target.value)} /></label>
        </div>
        <BankRuleSplits splits={form.splits || []} accounts={targets} onChange={(splits) => set('splits', splits)} />
        <p className="muted">Amounts are compared without their sign, so 50 matches both 50 coming in and 50 going out.</p>
        <label className="check">
          <input type="checkbox" checked={form.is_active} onChange={(e) => set('is_active', e.target.checked)} />
          Active
        </label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button disabled={busy} className="primary">Save rule</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// Calls this site's banking routes as the signed-in person
async function bankingRoute<T = any>(path: string, body: Record<string, unknown> = {}): Promise<T> {
  const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  const response = await fetch(`/api/banking/${path}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
    body: JSON.stringify({ tenant, ...body })
  }).catch(() => { throw new ApiError('We can’t reach ErpJoy right now. Check your connection and try again.', 0); });
  const json = await response.json().catch(() => null);
  if (!response.ok) throw new ApiError(json?.error || 'That didn’t work. Please try again.', response.status);
  return json as T;
}

const LEAN_SCRIPT = 'https://cdn.leantech.me/link/loader/prod/sa/latest/lean-link-loader.min.js';
const loadLean = () => new Promise<any>((resolve, reject) => {
  const w = window as any;
  if (w.Lean) return resolve(w.Lean);
  const tag = document.createElement('script');
  tag.src = LEAN_SCRIPT;
  tag.async = true;
  tag.onload = () => (w.Lean ? resolve(w.Lean) : reject(new Error('Lean didn’t load')));
  tag.onerror = () => reject(new Error('Lean’s connect screen couldn’t load. Check your connection and try again.'));
  document.head.appendChild(tag);
});

function Feeds({ onSynced }: { onSynced: (accountId?: string) => void }) {
  const account = useAccount();
  const manager = account?.role === 'owner' || account?.role === 'admin';
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setData(await rpc('accounting', 'feed_overview')); setError(''); }
    catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); loadLean().catch(() => null); }, []);

  const connect = () => run(async () => {
    try {
      const [Lean, start] = await Promise.all([loadLean(), bankingRoute<any>('lean/start')]);
      await new Promise<void>((resolve) => {
        Lean.connect({
          app_token: start.app_token,
          customer_id: start.customer_id,
          access_token: start.access_token,
          permissions: ['identity', 'accounts', 'balance', 'transactions'],
          account_type: 'BUSINESS',
          sandbox: start.sandbox,
          callback: async ({ status, message }: { status: string; message?: string }) => {
            try {
              if (status === 'SUCCESS') {
                const { saved } = await bankingRoute<{ saved: number }>('lean/finish');
                toast.success('Bank connected', { detail: saved ? `${saved} ${saved === 1 ? 'account' : 'accounts'} found. Choose where each one goes in your books.` : 'Choose where each account goes in your books.' });
                await load();
              } else if (status !== 'CANCELLED') {
                toast.error('The bank didn’t connect', { detail: message || status });
              }
            } catch (err: any) {
              toast.error('The bank connected, but its accounts couldn’t be read', { detail: err.message });
            } finally {
              resolve();
            }
          }
        });
      });
    } catch (err: any) {
      toast.error('Couldn’t open the bank connection', { detail: err.message });
    }
  });

  const link = (feed: any, accountId: string) => run(async () => {
    try { await rpc('accounting', 'link_feed_account', { p_feed: feed.id, p_account: accountId || null }); await load(); }
    catch (err: any) { toast.error('Not linked', { detail: err.message }); }
  });

  const remove = (feed: any) => run(async () => {
    if (!(await confirmDialog(`Stop syncing ${feed.bank_name} ${feed.account_name}? Lines already imported stay in your books.`))) return;
    try { await rpc('accounting', 'remove_feed', { p_feed: feed.id }); await load(); }
    catch (err: any) { toast.error('Not removed', { detail: err.message }); }
  });

  const sync = (feed?: any) => run(async () => {
    try {
      const result = await bankingRoute<any>('lean/sync', { feed: feed?.id || null });
      await load();
      if (result.failed) toast.error(`${result.failed} ${result.failed === 1 ? 'account' : 'accounts'} didn’t sync`, { detail: 'See the message next to each account.' });
      if (result.added) {
        toast.success(`${result.added} new ${result.added === 1 ? 'line' : 'lines'} from the bank`, {
          detail: 'They are in Statement lines, ready to match. Try “Suggest matches with AI”.',
          action: { label: 'Open', onClick: () => onSynced(feed?.account_id) }
        });
      } else if (!result.failed) toast.info('Up to date', { detail: 'There was nothing new from the bank.' });
    } catch (err: any) {
      toast.error('Sync didn’t work', { detail: err.message });
    }
  });

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!data) return <SkeletonTable rows={3} columns={4} />;
  const linked = data.feeds.filter((f: any) => f.account_id && f.status === 'connected');

  return (
    <>
      <div className="page-head">
        <span className="muted">Statement lines arrive straight from your bank through Lean open banking, regulated by SAMA. ErpJoy never sees your bank login.</span>
        <div className="row-actions">
          {linked.length > 0 && <button disabled={busy} onClick={() => sync()}>Sync all now</button>}
          {manager && <button className="primary" disabled={busy} onClick={connect}>Connect a bank</button>}
        </div>
      </div>
      {!manager && <p className="notice">Only owners and admins can connect banks. Anyone who can edit can sync.</p>}
      {data.feeds.length === 0 ? (
        <div className="card">
          <EmptyState icon="bank" title="No bank connected yet"
            line="Connect your bank once and new transactions arrive by themselves. No more downloading CSV statements."
            action={manager ? { label: 'Connect a bank', onClick: connect } : undefined} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Bank account</th><th>Goes to</th><th>Last sync</th><th /></tr></thead>
            <tbody>
              {data.feeds.map((f: any) => (
                <tr key={f.id}>
                  <td>
                    <strong>{f.bank_name}</strong> · {f.account_name} {f.account_hint}
                    {f.currency && <span className={styles.rowSub}>{f.currency}</span>}
                  </td>
                  <td>
                    {manager ? (
                      <select aria-label={`Ledger account for ${f.account_name}`} value={f.account_id || ''} disabled={busy} onChange={(e) => link(f, e.target.value)}>
                        <option value="">Not linked yet</option>
                        {data.cash_accounts.map((a: any) => <option key={a.id} value={a.id}>{a.label}</option>)}
                      </select>
                    ) : (f.account_label || <span className="muted">Not linked yet</span>)}
                  </td>
                  <td className="small">
                    {f.status === 'reconnect' ? <span className="badge overdue">Reconnect needed</span>
                      : f.last_error ? <span className="badge failed">Didn’t sync</span>
                      : f.last_sync_at ? formatDate(f.last_sync_at) : <span className="muted">Not yet</span>}
                    {f.last_error && <span className={styles.rowSub}>{f.last_error}</span>}
                    {!f.last_error && f.last_result && <span className={styles.rowSub}>{f.last_result.added} new of {f.last_result.received}</span>}
                  </td>
                  <td>
                    <div className="row-actions">
                      {f.account_id && f.status === 'connected' && <button className="small" disabled={busy} onClick={() => sync(f)}>Sync</button>}
                      {f.status === 'reconnect' && manager && <button className="small" disabled={busy} onClick={connect}>Reconnect</button>}
                      {manager && <button className="small ghost" disabled={busy} onClick={() => remove(f)}>Remove</button>}
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </>
  );
}
