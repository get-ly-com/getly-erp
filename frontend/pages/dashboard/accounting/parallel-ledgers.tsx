import { FormEvent, useCallback, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Parallel ledgers (8001): keep IFRS, US GAAP, local or tax books next to the main books. Each book is the main books
// plus its own balanced adjustments, so the trial balance and profit can be read under every set of rules at once.

type Book = { id: string; code: string; name: string; standard: string; notes: string | null; active: boolean; adjustments: number };
type Acc = { id: string; code: string; name: string; type: string; main: number; books: Record<string, number> };
type Adj = { id: string; book_id: string; date: string; amount: number; reason: string; debit: string; credit: string };
type View = { base: string; as_of: string; books: Book[]; accounts: Acc[]; profit: { main: number; books: Record<string, number> }; recent: Adj[]; can_edit: boolean };

const STANDARDS: Record<string, string> = {
  ifrs: 'IFRS', us_gaap: 'US GAAP', local_gaap: 'Local rules', tax: 'Tax', management: 'Management', other: 'Other'
};

export default function ParallelLedgers() {
  return <AppShell><LedgersApp /></AppShell>;
}

function LedgersApp() {
  const [asOf, setAsOf] = useState(today());
  const [view, setView] = useState<View | null>(null);
  const [error, setError] = useState('');
  const [onlyDiff, setOnlyDiff] = useState(true);
  const [form, setForm] = useState<'book' | 'adj' | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setView(await rpc<View>('analytics', 'gl8001_trial_balance', { p_as_of: asOf }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [asOf]);
  useEffect(() => { load(); }, [load]);

  const remove = (adj: Adj) => run(async () => {
    try {
      await rpc('analytics', 'gl8001_delete_adjustment', { p_id: adj.id });
      toast.success('Adjustment removed', { detail: adj.reason });
      await load();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  const books = view?.books.filter((b) => b.active) ?? [];
  const base = view?.base;
  const rows = (view?.accounts ?? []).filter((a) => !onlyDiff || books.some((b) => Math.abs((a.books[b.id] ?? a.main) - a.main) >= 0.01));
  const bookName = (id: string) => view?.books.find((b) => b.id === id)?.code ?? '';

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Parallel ledgers" line="Report the same year under IFRS, US GAAP, local or tax rules. Everyday entries go in once; each ledger only holds its own differences.">
        {view?.can_edit && <button onClick={() => setForm('book')}>New ledger</button>}
        {view?.can_edit && books.length > 0 && <button className="primary" onClick={() => setForm('adj')}>Add adjustment</button>}
      </PageHead>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {!view ? (!error && <SkeletonTable rows={5} columns={4} />) : view.books.length === 0 ? (
        <div className="card">
          <EmptyState icon="book" title="No parallel ledgers yet" line="Add one for each set of rules you report under, for example IFRS for the group and local rules for the tax office."
            action={view.can_edit ? { label: 'New ledger', onClick: () => setForm('book') } : undefined} />
        </div>
      ) : (
        <>
          <div className="card">
            <div className="form-grid">
              <label>Balances as of<input type="date" value={asOf} onChange={(e) => setAsOf(e.target.value)} /></label>
              <label className="check"><input type="checkbox" checked={onlyDiff} onChange={(e) => setOnlyDiff(e.target.checked)} /> Only accounts that differ</label>
            </div>
            <p className="muted small">
              Profit to date: main books {money(view.profit.main, base)}
              {books.map((b) => <span key={b.id}> · {b.code} {money(view.profit.books[b.id] ?? view.profit.main, base)}</span>)}
            </p>
          </div>

          <div className="card table-wrap" aria-live="polite">
            {rows.length === 0 ? (
              <EmptyState icon="check" title="Every ledger agrees with the main books" line="Add an adjustment where a rule is different, for example a lease or a depreciation rate." compact />
            ) : (
              <table>
                <thead><tr><th>Account</th><th className="num">Main books</th>{books.map((b) => <th key={b.id} className="num">{b.code}</th>)}</tr></thead>
                <tbody>
                  {rows.map((a) => (
                    <tr key={a.id}>
                      <td className="wrap">{a.code} {a.name}</td>
                      <td className="num">{money(a.main, base)}</td>
                      {books.map((b) => <td key={b.id} className="num">{money(a.books[b.id] ?? a.main, base)}</td>)}
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
            <p className="muted small">Positive = debit balance, negative = credit balance.</p>
          </div>

          <div className="card table-wrap">
            <h2>Adjustments</h2>
            {view.recent.length === 0 ? <p className="muted">No adjustments yet.</p> : (
              <table>
                <thead><tr><th>Date</th><th>Ledger</th><th>Debit</th><th>Credit</th><th className="num">Amount</th><th>Why</th><th /></tr></thead>
                <tbody>
                  {view.recent.map((r) => (
                    <tr key={r.id}>
                      <td>{formatDate(r.date)}</td>
                      <td>{bookName(r.book_id)}</td>
                      <td className="wrap">{r.debit}</td>
                      <td className="wrap">{r.credit}</td>
                      <td className="num">{money(r.amount, base)}</td>
                      <td className="wrap">{r.reason}</td>
                      <td>{view.can_edit && <button className="small" disabled={busy} onClick={() => remove(r)}>Remove</button>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </div>
        </>
      )}

      {form === 'book' && <BookForm onClose={() => setForm(null)} onSaved={load} />}
      {form === 'adj' && view && <AdjForm books={books} onClose={() => setForm(null)} onSaved={load} />}
    </div>
  );
}

function BookForm({ onClose, onSaved }: { onClose: () => void; onSaved: () => Promise<void> }) {
  const [f, setF] = useState({ code: '', name: '', standard: 'ifrs', notes: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        await rpc('analytics', 'gl8001_save_book', { p_id: null, p_code: f.code, p_name: f.name, p_standard: f.standard, p_notes: f.notes, p_active: true });
        await onSaved();
        toast.success('Ledger added', { detail: f.name });
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="New parallel ledger" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Short code<input required maxLength={12} placeholder="IFRS" value={f.code} onChange={(e) => setF({ ...f, code: e.target.value })} /></label>
          <label>Name<input required maxLength={80} placeholder="Group reporting (IFRS)" value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} /></label>
          <label>Rules<select value={f.standard} onChange={(e) => setF({ ...f, standard: e.target.value })}>
            {Object.entries(STANDARDS).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
          </select></label>
          <label>Notes<input maxLength={1000} value={f.notes} onChange={(e) => setF({ ...f, notes: e.target.value })} /></label>
        </div>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button disabled={busy} className="primary">Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function AdjForm({ books, onClose, onSaved }: { books: Book[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const [accounts, setAccounts] = useState<{ id: string; code: string; name: string }[]>([]);
  const [f, setF] = useState({ book: books[0]?.id ?? '', date: today(), debit: '', credit: '', amount: '', reason: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => {
    api.get('/api/accounting/accounts').then(setAccounts).catch((err: any) => setError(err.message));
  }, []);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        await rpc('analytics', 'gl8001_add_adjustment', {
          p_book: f.book, p_date: f.date, p_debit: f.debit, p_credit: f.credit, p_amount: Number(f.amount), p_reason: f.reason
        });
        await onSaved();
        toast.success('Adjustment added', { detail: f.reason });
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const pickAccount = (label: string, key: 'debit' | 'credit') => (
    <label>{label}<select required value={f[key]} onChange={(e) => setF({ ...f, [key]: e.target.value })}>
      <option value="">Choose an account</option>
      {accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
    </select></label>
  );
  return (
    <Modal title="Add adjustment" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Ledger<select value={f.book} onChange={(e) => setF({ ...f, book: e.target.value })}>
            {books.map((b) => <option key={b.id} value={b.id}>{b.code} {b.name}</option>)}
          </select></label>
          <label>Date<input type="date" required value={f.date} onChange={(e) => setF({ ...f, date: e.target.value })} /></label>
          {pickAccount('Debit account', 'debit')}
          {pickAccount('Credit account', 'credit')}
          <label>Amount<input type="number" required min="0.01" step="0.01" value={f.amount} onChange={(e) => setF({ ...f, amount: e.target.value })} /></label>
          <label>Why<input required maxLength={500} placeholder="Lease shown as an asset under IFRS 16" value={f.reason} onChange={(e) => setF({ ...f, reason: e.target.value })} /></label>
        </div>
        <p className="muted small">This only changes the chosen ledger. The main books stay as they are.</p>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button disabled={busy} className="primary">Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
