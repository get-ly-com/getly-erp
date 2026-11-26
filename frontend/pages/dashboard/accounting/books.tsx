import { useCallback, useEffect, useState } from 'react';
import {
  FilterPills, PageHead, Statement, StatementEmpty, StatementHeading, StatementLine, StatementSpacer, StatementTotal, StatusPill, styles
} from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import kit from '@/styles/accounting.module.css';
import FieldError from '@/components/FieldError';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rows as readRows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Books() {
  return <AppShell><BooksApp /></AppShell>;
}

type Rule = { id: string; asset_account_id: string; account_code: string; account_name: string; method: string; life_months: number | null; annual_rate: number | null };
type Book = {
  id: string; code: string; name: string; basis: string; currency: string; is_primary: boolean; is_active: boolean;
  lock_date: string | null; notes: string | null; entries: number;
  exclusions: { id: string; source_type: string; reason: string | null }[]; asset_rules: Rule[];
};
type Account = { id: string; code: string; name: string; type: string };
type Tab = 'books' | 'journal' | 'tb' | 'bs' | 'pl' | 'differences';

const BASIS: Record<string, string> = { ifrs: 'IFRS', local_gaap: 'Local GAAP', tax: 'Tax', management: 'Management' };
const SOURCES: [string, string][] = [
  ['lease', 'Leases (IFRS 16)'], ['lease_period', 'Lease periods'], ['lease_modification', 'Lease changes'],
  ['ecl', 'Expected credit loss (IFRS 9)'], ['oci', 'Other comprehensive income'], ['hedge', 'Hedge accounting'],
  ['deferred_tax', 'Deferred tax'], ['impairment', 'Impairment'], ['fx_revaluation', 'Currency revaluation'],
  ['employee_benefit', 'Employee benefits (IAS 19)'], ['provision', 'Provisions'], ['depreciation', 'Register depreciation']
];
const sourceName = (s: string) => SOURCES.find(([k]) => k === s)?.[1] || s;
const startOfYear = () => `${today().slice(0, 4)}-01-01`;
const cents = (v: number) => Math.round(v * 100);

function BooksApp() {
  const [books, setBooks] = useState<Book[]>([]);
  const [accounts, setAccounts] = useState<Account[]>([]);
  const [bookId, setBookId] = useState('');
  const [tab, setTab] = useState<Tab>('books');
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);

  const load = useCallback(async () => {
    try {
      const list = await rpc<Book[]>('accounting', 'list_books');
      setBooks(list);
      setBookId((cur) => cur && list.some((b) => b.id === cur) ? cur : (list[0]?.id || ''));
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    load();
    readRows<Account>('accounting', 'accounts', (q) => q.eq('is_active', true).order('code'))
      .then(setAccounts).catch(() => setAccounts([]));
  }, [load]);

  const book = books.find((b) => b.id === bookId);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Books" line="Keep extra sets of books next to your main IFRS ledger, such as local rules or tax, without changing the main ledger.">
        {book && <StatusPill status={book.is_primary ? 'paid' : 'draft'} label={book.is_primary ? 'Main ledger' : BASIS[book.basis]} />}
      </PageHead>

      <div className="report-filters">
        <label>Book
          <select value={bookId} onChange={(e) => setBookId(e.target.value)}>
            {books.map((b) => <option key={b.id} value={b.id}>{b.code} - {b.name}</option>)}
          </select>
        </label>
      </div>

      <FilterPills<Tab> label="View" value={tab} onChange={setTab} options={[
        { id: 'books', label: 'Books' }, { id: 'journal', label: 'Adjustments' },
        { id: 'tb', label: 'Trial balance' }, { id: 'bs', label: 'Balance sheet' },
        { id: 'pl', label: 'Profit and loss' }, { id: 'differences', label: 'Differences' }
      ]} />

      {error && <ErrorNotice title="Books didn’t load" message={error} onRetry={load} />}
      {!loading && (() => {
        const unlocked = books.filter((b) => !b.is_primary && b.is_active && !b.lock_date);
        const noRules = books.filter((b) => !b.is_primary && b.is_active && b.basis === 'tax' && b.asset_rules.length === 0);
        if (!unlocked.length && !noRules.length) return null;
        return (
          <div className={`card ${kit.attention}`} role="note" aria-label="Needs attention">
            <strong>Needs attention</strong>
            <ul>
              {unlocked.length > 0 && <li><b>{unlocked.length}</b> {unlocked.length === 1 ? 'book has' : 'books have'} no lock date, so finished periods can still change: {unlocked.map((b) => b.code).join(', ')}. <button type="button" className="link" onClick={() => setTab('books')}>Edit books</button></li>}
              {noRules.length > 0 && <li><b>{noRules.length}</b> tax {noRules.length === 1 ? 'book uses' : 'books use'} the register’s depreciation unchanged. Add a rule if tax lives differ: {noRules.map((b) => b.code).join(', ')}.</li>}
            </ul>
          </div>
        );
      })()}
      {loading ? <SkeletonTable rows={6} columns={4} /> : (
        <>
          {tab === 'books' && <BookList books={books} accounts={accounts} reload={load} onOpen={(id) => { setBookId(id); setTab('tb'); }} />}
          {tab === 'journal' && book && <Adjustments book={book} accounts={accounts} reload={load} />}
          {tab === 'tb' && book && <BookTrialBalance book={book} />}
          {tab === 'bs' && book && <BookBalanceSheet book={book} />}
          {tab === 'pl' && book && <BookProfitLoss book={book} />}
          {tab === 'differences' && book && <Differences book={book} />}
        </>
      )}
    </div>
  );
}

// ---------------------------------------------------------------- book list

function BookList({ books, accounts, reload, onOpen }: { books: Book[]; accounts: Account[]; reload: () => Promise<void>; onOpen: (id: string) => void }) {
  const { busy, run } = useSubmit();
  const [form, setForm] = useState({ id: '', code: '', name: '', basis: 'local_gaap', currency: '', lock_date: '', is_active: true, notes: '' });
  const [rule, setRule] = useState({ book: '', account: '', method: 'straight_line', life: '', rate: '' });
  const [excl, setExcl] = useState({ book: '', source: 'lease', reason: '' });
  const [depDate, setDepDate] = useState(today());
  const assetAccounts = accounts.filter((a) => a.type === 'asset');

  const save = () => run(async () => {
    try {
      await rpc('accounting', 'save_book', {
        p_book: form.id || null, p_code: form.code, p_name: form.name, p_basis: form.basis, p_currency: form.currency || null,
        p_lock_date: form.lock_date || null, p_active: form.is_active, p_notes: form.notes
      });
      toast.success(form.id ? 'Book updated' : 'Book added');
      setForm({ id: '', code: '', name: '', basis: 'local_gaap', currency: '', lock_date: '', is_active: true, notes: '' });
      await reload();
    } catch (err: any) { toast.error(err.message); }
  });

  const saveRule = (bookId: string, accountId: string, method: string | null, life?: string, rate?: string) => run(async () => {
    try {
      await rpc('accounting', 'save_book_asset_rule', {
        p_book: bookId, p_asset_account: accountId, p_method: method,
        p_life_months: life ? Number(life) : null, p_annual_rate: rate ? Number(rate) : null
      });
      toast.success(method ? 'Depreciation rule saved' : 'Rule removed');
      setRule({ book: '', account: '', method: 'straight_line', life: '', rate: '' });
      await reload();
    } catch (err: any) { toast.error(err.message); }
  });

  const setExclusion = (bookId: string, source: string, excluded: boolean, reason = '') => run(async () => {
    try {
      await rpc('accounting', 'set_book_exclusion', { p_book: bookId, p_source_type: source, p_excluded: excluded, p_reason: reason });
      toast.success(excluded ? 'Left out of this book' : 'Included again');
      setExcl({ book: '', source: 'lease', reason: '' });
      await reload();
    } catch (err: any) { toast.error(err.message); }
  });

  const runDep = (bookId: string) => run(async () => {
    try {
      const r = await rpc<{ assets: number; difference: number }>('accounting', 'run_book_depreciation', { p_book: bookId, p_through: depDate });
      toast.success(r.assets ? `Posted a depreciation difference of ${money(r.difference)} for ${r.assets} asset(s)` : 'Already up to date. Nothing new to post');
      await reload();
    } catch (err: any) { toast.error(err.message); }
  });

  return (
    <div className="stack">
      {books.map((b) => (
        <div className="card" key={b.id}>
          <div className={styles.statementHead}>
            <div>
              <h2>{b.code} - {b.name}</h2>
              <p className="muted">
                {BASIS[b.basis]} · {b.currency} · {b.entries} adjustment(s)
                {b.lock_date ? ` · locked up to ${formatDate(b.lock_date)}` : ''}{!b.is_active ? ' · inactive' : ''}
              </p>
            </div>
            <div style={{ display: 'flex', gap: 8 }}>
              <button className="btn small" onClick={() => onOpen(b.id)}>Open reports</button>
              <button className="btn small" aria-label={`Edit ${b.name}`} onClick={() => setForm({
                id: b.id, code: b.code, name: b.name, basis: b.basis, currency: b.currency,
                lock_date: b.lock_date || '', is_active: b.is_active, notes: b.notes || ''
              })}>Edit</button>
            </div>
          </div>
          {b.is_primary ? (
            <p className="muted">This is your main ledger. It is exactly what the journal holds. Other books start from it and add their own adjustments.</p>
          ) : (
            <>
              <h3>Left out of this book</h3>
              <p className="muted">Entries of these kinds from the main ledger do not count in this book. Use it for IFRS-only items your local rules do not follow.</p>
              <table className="table">
                <tbody>
                  {b.exclusions.length === 0 && <tr><td className="muted">Nothing is left out</td></tr>}
                  {b.exclusions.map((x) => (
                    <tr key={x.id}>
                      <td>{sourceName(x.source_type)}</td><td className="muted">{x.reason}</td>
                      <td className="num"><button className="btn small" disabled={busy} onClick={() => setExclusion(b.id, x.source_type, false)}>Include again</button></td>
                    </tr>
                  ))}
                </tbody>
              </table>
              {excl.book === b.id ? (
                <div className="report-filters">
                  <label>Kind of entry
                    <select value={excl.source} onChange={(e) => setExcl({ ...excl, source: e.target.value })}>
                      {SOURCES.map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                    </select>
                  </label>
                  <label>Reason<input value={excl.reason} onChange={(e) => setExcl({ ...excl, reason: e.target.value })} /></label>
                  <button className="btn primary" disabled={busy} onClick={() => setExclusion(b.id, excl.source, true, excl.reason)}>Leave out</button>
                  <button className="btn" onClick={() => setExcl({ ...excl, book: '' })}>Cancel</button>
                </div>
              ) : <button className="btn" onClick={() => setExcl({ book: b.id, source: 'lease', reason: '' })}>Leave out a kind of entry</button>}

              <h3 style={{ marginTop: 16 }}>Depreciation in this book</h3>
              <p className="muted">Set a different method or life per asset account. Running it posts only the difference from the asset register, and running it again posts nothing new.</p>
              <table className="table">
                <thead><tr><th>Asset account</th><th>Method</th><th className="num">Life (months)</th><th className="num">Yearly rate</th><th /></tr></thead>
                <tbody>
                  {b.asset_rules.length === 0 && <tr><td colSpan={5} className="muted">Same as the asset register</td></tr>}
                  {b.asset_rules.map((r) => (
                    <tr key={r.id}>
                      <td>{r.account_code} {r.account_name}</td>
                      <td>{r.method === 'straight_line' ? 'Straight line' : r.method === 'declining_balance' ? 'Reducing balance' : 'No depreciation'}</td>
                      <td className="num">{r.life_months ?? '-'}</td>
                      <td className="num">{r.annual_rate != null ? `${(Number(r.annual_rate) * 100).toFixed(1)}%` : '-'}</td>
                      <td className="num"><button className="btn small" disabled={busy} aria-label={`Remove rule for ${r.account_code} ${r.account_name}`} onClick={async () => (await confirmDialog(`Remove the depreciation rule for ${r.account_code} ${r.account_name}? This book goes back to the asset register's depreciation.`)) && saveRule(b.id, r.asset_account_id, null)}>Remove</button></td>
                    </tr>
                  ))}
                </tbody>
              </table>
              {rule.book === b.id ? (
                <div className="report-filters">
                  <label>Asset account
                    <select value={rule.account} onChange={(e) => setRule({ ...rule, account: e.target.value })}>
                      <option value="">Choose…</option>
                      {assetAccounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
                    </select>
                  </label>
                  <label>Method
                    <select value={rule.method} onChange={(e) => setRule({ ...rule, method: e.target.value })}>
                      <option value="straight_line">Straight line</option>
                      <option value="declining_balance">Reducing balance</option>
                      <option value="none">No depreciation</option>
                    </select>
                  </label>
                  <label>Life (months)<input type="number" min={1} value={rule.life} onChange={(e) => setRule({ ...rule, life: e.target.value })} /></label>
                  {rule.method === 'declining_balance' && (
                    <label>Yearly rate (0.25 = 25%)<input type="number" step="0.01" min={0} max={1} value={rule.rate} onChange={(e) => setRule({ ...rule, rate: e.target.value })} /></label>
                  )}
                  <button className="btn primary" disabled={busy || !rule.account} onClick={() => saveRule(b.id, rule.account, rule.method, rule.life, rule.rate)}>Save rule</button>
                  <button className="btn" onClick={() => setRule({ ...rule, book: '' })}>Cancel</button>
                </div>
              ) : <button className="btn" onClick={() => setRule({ book: b.id, account: '', method: 'straight_line', life: '', rate: '' })}>Add a depreciation rule</button>}
              {b.asset_rules.length > 0 && (
                <div className="report-filters" style={{ marginTop: 12 }}>
                  <label>Up to<input type="date" value={depDate} onChange={(e) => e.target.value && setDepDate(e.target.value)} /></label>
                  <button className="btn" disabled={busy} onClick={() => runDep(b.id)}>Post depreciation difference</button>
                </div>
              )}
            </>
          )}
        </div>
      ))}

      <div className="card">
        <h2>{form.id ? 'Edit book' : 'Add a book'}</h2>
        <div className="report-filters">
          <label>Code<input value={form.code} onChange={(e) => setForm({ ...form, code: e.target.value })} placeholder="TAX" /></label>
          <label>Name<input value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder="Tax book" /></label>
          <label>Follows
            <select value={form.basis} onChange={(e) => setForm({ ...form, basis: e.target.value })}>
              {Object.entries(BASIS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
          <label>Currency<input value={form.currency} onChange={(e) => setForm({ ...form, currency: e.target.value })} placeholder="USD" /></label>
          <label>Locked up to<input type="date" value={form.lock_date} onChange={(e) => setForm({ ...form, lock_date: e.target.value })} /></label>
          <label>Notes<input value={form.notes} onChange={(e) => setForm({ ...form, notes: e.target.value })} /></label>
          <label><input type="checkbox" checked={form.is_active} onChange={(e) => setForm({ ...form, is_active: e.target.checked })} /> Active</label>
          <button className="btn primary" disabled={busy} onClick={save}>{form.id ? 'Save' : 'Add book'}</button>
          {form.id && <button className="btn" onClick={() => setForm({ id: '', code: '', name: '', basis: 'local_gaap', currency: '', lock_date: '', is_active: true, notes: '' })}>Cancel</button>}
        </div>
      </div>
    </div>
  );
}

// ---------------------------------------------------------------- adjustments journal

type Entry = {
  id: string; entry_number: number; entry_date: string; memo: string | null; source: string;
  primary_entry_number: number | null; reversal_of: string | null; reversed: boolean; total: number;
  lines: { account_id: string; code: string; name: string; debit: number; credit: number; memo: string | null }[];
};

function Adjustments({ book, accounts, reload }: { book: Book; accounts: Account[]; reload: () => Promise<void> }) {
  const [entries, setEntries] = useState<Entry[] | null>(null);
  const [date, setDate] = useState(today());
  const [memo, setMemo] = useState('');
  const [lines, setLines] = useState([{ account: '', debit: '', credit: '' }, { account: '', debit: '', credit: '' }]);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setEntries(await rpc<Entry[]>('accounting', 'book_journal', { p_book: book.id, p_from: null, p_to: null }));
    } catch (err: any) { toast.error(err.message); }
  }, [book.id]);
  useEffect(() => { load(); }, [load]);

  const dr = lines.reduce((s, l) => s + cents(Number(l.debit) || 0), 0) / 100;
  const cr = lines.reduce((s, l) => s + cents(Number(l.credit) || 0), 0) / 100;

  const post = () => run(async () => {
    try {
      await rpc('accounting', 'post_book_entry', {
        p_book: book.id, p_date: date, p_memo: memo,
        p_lines: lines.filter((l) => l.account).map((l) => ({ account_id: l.account, debit: Number(l.debit) || 0, credit: Number(l.credit) || 0 })),
        p_primary_entry: null
      });
      toast.success('Adjustment posted');
      setMemo('');
      setLines([{ account: '', debit: '', credit: '' }, { account: '', debit: '', credit: '' }]);
      await Promise.all([load(), reload()]);
    } catch (err: any) { toast.error(err.message); }
  });

  const reverse = (id: string) => run(async () => {
    try {
      await rpc('accounting', 'reverse_book_entry', { p_entry: id, p_date: today() });
      toast.success('Adjustment reversed');
      await Promise.all([load(), reload()]);
    } catch (err: any) { toast.error(err.message); }
  });

  if (book.is_primary) {
    return <div className="card"><p className="muted">The main ledger has no separate adjustments. Post to it from the journal. Pick another book to see its adjustments.</p></div>;
  }

  return (
    <div className="stack">
      <div className="card">
        <h2>New adjustment in {book.name}</h2>
        <div className="report-filters">
          <label>Date<input type="date" value={date} onChange={(e) => setDate(e.target.value)} /></label>
          <label>Memo<input value={memo} onChange={(e) => setMemo(e.target.value)} placeholder="Why this book differs" /></label>
        </div>
        <table className="table">
          <thead><tr><th>Account</th><th className="num">Debit</th><th className="num">Credit</th></tr></thead>
          <tbody>
            {lines.map((l, i) => (
              <tr key={i}>
                <td>
                  <select value={l.account} onChange={(e) => setLines(lines.map((x, j) => j === i ? { ...x, account: e.target.value } : x))}>
                    <option value="">Choose an account…</option>
                    {accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
                  </select>
                </td>
                <td className="num"><input type="number" step="0.01" value={l.debit} onChange={(e) => setLines(lines.map((x, j) => j === i ? { ...x, debit: e.target.value, credit: '' } : x))} /></td>
                <td className="num"><input type="number" step="0.01" value={l.credit} onChange={(e) => setLines(lines.map((x, j) => j === i ? { ...x, credit: e.target.value, debit: '' } : x))} /></td>
              </tr>
            ))}
            <tr><td><strong>Total</strong></td><td className="num"><strong>{money(dr)}</strong></td><td className="num"><strong>{money(cr)}</strong></td></tr>
          </tbody>
        </table>
        <div className="report-filters">
          <button className="btn" onClick={() => setLines([...lines, { account: '', debit: '', credit: '' }])}>Add a line</button>
          <button className="btn primary" disabled={busy || dr === 0 || dr !== cr} aria-describedby={dr !== cr ? 'books-balance-error' : undefined} onClick={post}>Post adjustment</button>
          {dr !== cr && <FieldError id="books-balance-error" alert>Debits and credits must be equal</FieldError>}
        </div>
      </div>

      <div className="card table-wrap" aria-live="polite">
        <h2>Adjustments</h2>
        {!entries ? <SkeletonTable rows={4} columns={5} /> : (
          <table className={`table ${kit.collapse}`}>
            <thead><tr><th>#</th><th>Date</th><th>Memo</th><th className={kit.lo}>Lines</th><th className="num">Amount</th><th /></tr></thead>
            <tbody>
              {entries.length === 0 && <tr><td colSpan={6} className="muted">No adjustments yet</td></tr>}
              {entries.map((e) => (
                <tr key={e.id}>
                  <td>{e.entry_number}</td>
                  <td>{formatDate(e.entry_date)}</td>
                  <td>
                    {e.memo}
                    {e.source === 'depreciation_rule' && <span className="muted"> (depreciation rule)</span>}
                    {e.primary_entry_number && <span className="muted"> · adjusts journal #{e.primary_entry_number}</span>}
                    {e.reversed && <span className="muted"> · reversed</span>}
                  </td>
                  <td className={`muted ${kit.lo}`}>{e.lines.map((l) => `${l.code} ${Number(l.debit) ? 'Dr' : 'Cr'} ${money(Number(l.debit) || Number(l.credit))}`).join(', ')}</td>
                  <td className="num">{money(e.total)}</td>
                  <td className="num">
                    {!e.reversed && !e.reversal_of && <button className="btn small" disabled={busy} aria-label={`Reverse adjustment ${e.entry_number}`} onClick={async () => (await confirmDialog(`Reverse adjustment #${e.entry_number}? A reversing entry is posted today in ${book.name}.`)) && reverse(e.id)}>Reverse</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}

// ---------------------------------------------------------------- reports

const GROUPS = [['asset', 'Assets'], ['liability', 'Liabilities'], ['equity', 'Equity'], ['revenue', 'Revenue'], ['expense', 'Expenses']];

function BookTrialBalance({ book }: { book: Book }) {
  const [asOf, setAsOf] = useState(today());
  const [data, setData] = useState<any[] | null>(null);

  useEffect(() => {
    setData(null);
    rpc<any[]>('accounting', 'book_trial_balance', { p_book: book.id, p_as_of: asOf })
      .then(setData).catch((err) => { toast.error(err.message); setData([]); });
  }, [book.id, asOf]);

  const balances = (data || []).map((row) => {
    const net = Number(row.debit) - Number(row.credit);
    return { ...row, dr: net > 0 ? net : 0, cr: net < 0 ? -net : 0 };
  }).filter((r) => r.dr || r.cr);
  const total = (list: any[], f: 'dr' | 'cr') => list.reduce((s, r) => s + cents(r[f]), 0) / 100;
  const balanced = total(balances, 'dr') === total(balances, 'cr');

  return (
    <div className="stack">
      <div className="report-filters">
        <label>As of<input type="date" value={asOf} onChange={(e) => e.target.value && setAsOf(e.target.value)} /></label>
        {data && <StatusPill status={balanced ? 'paid' : 'overdue'} label={balanced ? 'In balance' : 'Out of balance'} />}
      </div>
      {!data ? <SkeletonTable rows={10} columns={3} /> : (
        <div className="card table-wrap">
          <div className={styles.statementHead}><div><h2>Trial balance · {book.name}</h2><p className="muted">As of {formatDate(asOf)}</p></div></div>
          <Statement columns={['Account', 'Debit', 'Credit']}>
            {balances.length === 0 && <StatementEmpty text="Nothing has been posted yet" span={3} />}
            {GROUPS.map(([type, name]) => {
              const rs = balances.filter((r) => r.type === type);
              if (!rs.length) return null;
              return (
                <GroupRows key={type} name={name} span={3}>
                  {rs.map((r) => <StatementLine key={r.account_id} code={r.code} label={r.name} values={[r.dr, r.cr]} blankZero />)}
                  <StatementTotal label={`Total ${name.toLowerCase()}`} values={[total(rs, 'dr'), total(rs, 'cr')]} />
                </GroupRows>
              );
            })}
            <StatementSpacer span={3} />
            <StatementTotal grand label="Total" values={[total(balances, 'dr'), total(balances, 'cr')]} />
          </Statement>
        </div>
      )}
    </div>
  );
}

function GroupRows({ name, span, children }: { name: string; span: number; children: React.ReactNode }) {
  return <><StatementHeading title={name} span={span} />{children}</>;
}

function BookBalanceSheet({ book }: { book: Book }) {
  const [asOf, setAsOf] = useState(today());
  const [data, setData] = useState<any>(null);

  useEffect(() => {
    setData(null);
    rpc('accounting', 'book_balance_sheet', { p_book: book.id, p_as_of: asOf })
      .then(setData).catch((err) => toast.error(err.message));
  }, [book.id, asOf]);

  return (
    <div className="stack">
      <div className="report-filters">
        <label>As of<input type="date" value={asOf} onChange={(e) => e.target.value && setAsOf(e.target.value)} /></label>
        {data && <StatusPill status={data.balanced ? 'paid' : 'overdue'} label={data.balanced ? 'Balanced' : 'Does not balance'} />}
      </div>
      {!data ? <SkeletonTable rows={10} columns={2} /> : (
        <div className="card table-wrap">
          <div className={styles.statementHead}><div><h2>Balance sheet · {book.name}</h2><p className="muted">As of {formatDate(asOf)}</p></div></div>
          <Statement>
            <StatementHeading title="Assets" />
            {data.assets.map((r: any) => <StatementLine key={r.account_id} code={r.code} label={r.name} values={[Number(r.amount)]} />)}
            <StatementTotal label="Total assets" values={[Number(data.total_assets)]} />
            <StatementSpacer />
            <StatementHeading title="Liabilities" />
            {data.liabilities.map((r: any) => <StatementLine key={r.account_id} code={r.code} label={r.name} values={[Number(r.amount)]} />)}
            <StatementTotal label="Total liabilities" values={[Number(data.total_liabilities)]} />
            <StatementSpacer />
            <StatementHeading title="Equity" />
            {data.equity.map((r: any) => <StatementLine key={r.account_id} code={r.code} label={r.name} values={[Number(r.amount)]} />)}
            <StatementLine label="Earnings not yet closed" values={[Number(data.earnings)]} />
            <StatementTotal label="Total equity" values={[Number(data.total_equity)]} />
            <StatementSpacer />
            <StatementTotal grand label="Liabilities and equity" values={[Number(data.total_liabilities) + Number(data.total_equity)]} />
          </Statement>
        </div>
      )}
    </div>
  );
}

function BookProfitLoss({ book }: { book: Book }) {
  const [from, setFrom] = useState(startOfYear());
  const [to, setTo] = useState(today());
  const [data, setData] = useState<any>(null);

  useEffect(() => {
    setData(null);
    rpc('accounting', 'book_profit_and_loss', { p_book: book.id, p_from: from, p_to: to })
      .then(setData).catch((err) => toast.error(err.message));
  }, [book.id, from, to]);

  return (
    <div className="stack">
      <div className="report-filters">
        <label>From<input type="date" value={from} onChange={(e) => e.target.value && setFrom(e.target.value)} /></label>
        <label>To<input type="date" value={to} onChange={(e) => e.target.value && setTo(e.target.value)} /></label>
      </div>
      {!data ? <SkeletonTable rows={10} columns={2} /> : (
        <div className="card table-wrap">
          <div className={styles.statementHead}><div><h2>Profit and loss · {book.name}</h2><p className="muted">{formatDate(from)} to {formatDate(to)}</p></div></div>
          <Statement>
            <StatementHeading title="Revenue" />
            {data.revenue.length === 0 && <StatementEmpty />}
            {data.revenue.map((r: any) => <StatementLine key={r.account_id} code={r.code} label={r.name} values={[Number(r.amount)]} />)}
            <StatementTotal label="Total revenue" values={[Number(data.total_revenue)]} />
            <StatementSpacer />
            <StatementHeading title="Expenses" />
            {data.expenses.length === 0 && <StatementEmpty />}
            {data.expenses.map((r: any) => <StatementLine key={r.account_id} code={r.code} label={r.name} values={[Number(r.amount)]} />)}
            <StatementTotal label="Total expenses" values={[Number(data.total_expenses)]} />
            <StatementSpacer />
            <StatementTotal grand label="Net income" values={[Number(data.net_income)]} />
          </Statement>
        </div>
      )}
    </div>
  );
}

function Differences({ book }: { book: Book }) {
  const [from, setFrom] = useState(startOfYear());
  const [to, setTo] = useState(today());
  const [data, setData] = useState<any>(null);

  useEffect(() => {
    setData(null);
    rpc('accounting', 'book_differences', { p_book: book.id, p_from: from, p_to: to })
      .then(setData).catch((err) => toast.error(err.message));
  }, [book.id, from, to]);

  const changed = (data?.rows || []).filter((r: any) => Number(r.difference) !== 0 || Number(r.balance_difference) !== 0);

  return (
    <div className="stack">
      <div className="report-filters">
        <label>From<input type="date" value={from} onChange={(e) => e.target.value && setFrom(e.target.value)} /></label>
        <label>To<input type="date" value={to} onChange={(e) => e.target.value && setTo(e.target.value)} /></label>
      </div>
      {book.is_primary && <p className="muted">Pick another book to compare it with the main ledger.</p>}
      {!data ? <SkeletonTable rows={8} columns={6} /> : (
        <div className="card table-wrap">
          <div className={styles.statementHead}>
            <div>
              <h2>Main ledger vs {book.name}</h2>
              <p className="muted">
                {formatDate(from)} to {formatDate(to)} · {data.accounts_different} account(s) differ · profit is {money(Math.abs(Number(data.profit_difference)))} {Number(data.profit_difference) < 0 ? 'lower' : 'higher'} in this book.
                Amounts are debit minus credit.
              </p>
            </div>
          </div>
          <table className="table">
            <thead>
              <tr>
                <th>Account</th><th className="num">Main ledger</th><th className="num">This book</th><th className="num">Difference</th>
                <th className="num">From adjustments</th><th className="num">From items left out</th><th className="num">Balance difference at end</th>
              </tr>
            </thead>
            <tbody>
              {changed.length === 0 && <tr><td colSpan={7} className="muted">No differences in this period</td></tr>}
              {changed.map((r: any) => (
                <tr key={r.account_id}>
                  <td>{r.code} {r.name}</td>
                  <td className="num">{money(Number(r.primary_movement))}</td>
                  <td className="num">{money(Number(r.book_movement))}</td>
                  <td className="num"><strong>{money(Number(r.difference))}</strong></td>
                  <td className="num">{money(Number(r.from_adjustments))}</td>
                  <td className="num">{money(Number(r.from_exclusions))}</td>
                  <td className="num">{money(Number(r.balance_difference))}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
