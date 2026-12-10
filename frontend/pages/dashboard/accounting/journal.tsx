import { FormEvent, useEffect, useState } from 'react';
import { useRouter } from 'next/router';
import ErrorNotice from '@/components/ErrorNotice';
import AccountingNav from '@/components/AccountingNav';
import { Amount, PageHead, StatusPill, styles } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import k from '@/styles/accounting.module.css';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { parseJournalRows } from '@/lib/journalPaste';
import { confirmDialog } from '@/components/ConfirmDialog';

const blankLine = { account_id: '', cost_center_id: '', debit: '', credit: '' };

const SOURCE_LABELS: Record<string, string> = {
  invoice_payment: 'payment', invoice_cost: 'cost of sales', payroll_payment: 'wages paid', payroll_tax: 'payroll tax paid'
};
const sourceLabel = (source: string) => {
  const text = SOURCE_LABELS[source] || source.replace(/_/g, ' ');
  return text.charAt(0).toUpperCase() + text.slice(1);
};
const cents = (value: unknown) => Math.round(Number(value || 0) * 100);

export default function Journal() {
  return <AppShell><JournalApp /></AppShell>;
}

function JournalApp() {
  const [entries, setEntries] = useState<any[]>([]);
  const [accounts, setAccounts] = useState<any[]>([]);
  const [costCenters, setCostCenters] = useState<any[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [creating, setCreating] = useState(false);
  const canEdit = useAccount()?.canEdit;
  const [q, setQ] = useState('');
  const [kind, setKind] = useState<'all' | 'manual' | 'auto'>('all');
  // ?q= opens the journal searched, for example ?q=42 from a posted payout
  const router = useRouter();
  useEffect(() => {
    if (router.isReady && typeof router.query.q === 'string') setQ(router.query.q);
  }, [router.isReady, router.query.q]);

  const load = async () => {
    try {
      const [entryRows, accountRows, centerRows] = await Promise.all([
        api.get('/api/accounting/journal'),
        api.get('/api/accounting/accounts'),
        api.get('/api/accounting/cost-centers')
      ]);
      setCostCenters(centerRows.filter((center: any) => center.is_active));
      setEntries(entryRows);
      setAccounts(accountRows.filter((account: any) => account.is_active));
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
  const reverse = (entry: any) => once(async () => {
    if (!(await confirmDialog(`Reverse entry #${entry.entry_number}? A new entry will cancel it out.`))) return;
    try {
      await api.post(`/api/accounting/journal/${entry.id}/reverse`, {});
      await load();
      toast.success('Entry reversed', { detail: `A new entry cancels out #${entry.entry_number}` });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const manualCount = entries.filter((x) => x.source_type === 'manual').length;
  const needle = q.trim().toLowerCase();
  const shown = entries.filter((x) => (kind === 'all' || (kind === 'manual') === (x.source_type === 'manual'))
    && (!needle || String(x.entry_number) === needle || `${x.memo || ''} ${sourceLabel(x.source_type)} ${x.lines.map((l: any) => `${l.account.code} ${l.account.name}`).join(' ')}`.toLowerCase().includes(needle)));
  const clearFilters = () => { setQ(''); setKind('all'); };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Journal" line="Every entry in your books, newest first. Add one by hand for adjustments the app doesn't post for you.">
        {canEdit && <button className="primary" onClick={() => setCreating(true)}>New journal entry</button>}
      </PageHead>

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {loading ? <SkeletonTable rows={8} columns={6} /> : entries.length === 0 ? (
        <div className="card">
          <EmptyState icon="accounting" title="No journal entries yet" line="Invoices, bills and payments post here by themselves. Add an entry by hand for anything else."
            action={canEdit ? { label: 'New journal entry', onClick: () => setCreating(true) } : undefined} />
        </div>
      ) : (
        <div className="card table-wrap" aria-live="polite">
          <div className={k.listBar}>
            <label className={k.search}><span className="sr-only">Search journal</span><input type="search" placeholder="Search memo, account or number" value={q} onChange={(e) => setQ(e.target.value)} /></label>
            <Segmented label="Entry source" size="sm" value={kind} onChange={setKind} options={[
              { value: 'all', label: `All (${entries.length})` }, { value: 'manual', label: `By hand (${manualCount})` }, { value: 'auto', label: `Automatic (${entries.length - manualCount})` }]} />
          </div>
          {shown.length === 0 ? <EmptyState icon="search" title="No entries match" line="Try another search or source." action={{ label: 'Clear filters', onClick: clearFilters }} /> : (
          <table className={k.collapse}>
            <thead>
              <tr><th className={k.lo}>#</th><th>Date</th><th>Description</th><th>Account</th><th className="num">Debit</th><th className="num">Credit</th><th /></tr>
            </thead>
            <tbody>
              {shown.flatMap((entry) => entry.lines.map((line: any, index: number) => (
                <tr key={line.id}>
                  <td className={k.lo}>{index === 0 ? entry.entry_number : ''}</td>
                  <td>{index === 0 ? formatDate(entry.entry_date) : ''}</td>
                  <td className="wrap">
                    {index === 0 && <>{entry.memo} <span className="badge">{sourceLabel(entry.source_type)}</span></>}
                    {index === 0 && entry.reversed && <> <StatusPill status="void" label="Reversed" /></>}
                  </td>
                  <td><span className="muted">{line.account.code}</span> {line.account.name}</td>
                  <td className="num"><Amount value={line.debit} blankZero /></td>
                  <td className="num"><Amount value={line.credit} blankZero /></td>
                  <td>
                    {index === 0 && entry.source_type === 'manual' && !entry.reversal_of && !entry.reversed && (
                      <div className="row-actions"><button className="small" disabled={busy || !canEdit} onClick={() => reverse(entry)}>Reverse</button></div>
                    )}
                  </td>
                </tr>
              )))}
              <tr className={styles.totalRow}>
                <td className={k.lo} />
                <td colSpan={3}>Total{shown.length !== entries.length ? ` (${shown.length} of ${entries.length} entries)` : ''}</td>
                <td className="num"><Amount strong value={shown.reduce((sum, entry) => sum + entry.lines.reduce((inner: number, line: any) => inner + cents(line.debit), 0), 0) / 100} /></td>
                <td className="num"><Amount strong value={shown.reduce((sum, entry) => sum + entry.lines.reduce((inner: number, line: any) => inner + cents(line.credit), 0), 0) / 100} /></td>
                <td />
              </tr>
            </tbody>
          </table>
          )}
        </div>
      )}

      {creating && <EntryForm accounts={accounts} costCenters={costCenters} onClose={() => setCreating(false)} onSaved={load} />}
    </div>
  );
}

function EntryForm({ accounts, costCenters, onClose, onSaved }: { accounts: any[]; costCenters: any[]; onClose: () => void; onSaved: () => void }) {
  const [date, setDate] = useState(today());
  const [memo, setMemo] = useState('');
  const [lines, setLines] = useState([blankLine, blankLine]);
  const [error, setError] = useState('');
  const [pasting, setPasting] = useState(false);
  const [pasteErrors, setPasteErrors] = useState<string[]>([]);

  // Nothing is added unless every row reads cleanly, so an entry is never half pasted
  const paste = (text: string) => {
    const { lines: rows, errors } = parseJournalRows(text, accounts);
    setPasteErrors(errors);
    if (errors.length || !rows.length) return;
    const typed = lines.filter((line) => line.account_id || line.debit || line.credit);
    const next = [...typed, ...rows];
    setLines(next.length < 2 ? [...next, blankLine] : next);
    setPasting(false);
  };

  const setLine = (index: number, field: string, value: string) =>
    setLines(lines.map((line, i) => (i === index ? { ...line, [field]: value } : line)));

  const total = (field: 'debit' | 'credit') =>
    lines.reduce((sum, line) => sum + Math.round(Number(line[field] || 0) * 100), 0) / 100;

  const balanced = total('debit') === total('credit') && total('debit') > 0;

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await api.post('/api/accounting/journal', {
          entry_date: date,
          memo,
          lines: lines.map(({ account_id, cost_center_id, debit, credit }) => ({
            account_id,
            cost_center_id: cost_center_id || null,
            debit: Number(debit || 0),
            credit: Number(credit || 0)
          }))
        });
        await onSaved();
        toast.success('Entry posted', { detail: `${memo}, ${money(total('debit'))} on ${formatDate(date)}` });
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="New journal entry" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Date<input required type="date" value={date} onChange={(e) => setDate(e.target.value)} /></label>
          <label>Description<input required value={memo} onChange={(e) => setMemo(e.target.value)} /></label>
        </div>
        <div className="lines">
          {lines.map((line, index) => (
            <div className="journal-line" key={index}>
              <select required aria-label="Account" value={line.account_id} onChange={(e) => setLine(index, 'account_id', e.target.value)}>
                <option value="">Choose account</option>
                {accounts.map((account) => <option key={account.id} value={account.id}>{account.code} {account.name}</option>)}
              </select>
              <select aria-label="Cost center" value={line.cost_center_id} onChange={(e) => setLine(index, 'cost_center_id', e.target.value)}>
                <option value="">No center</option>
                {costCenters.map((center) => <option key={center.id} value={center.id}>{center.code}</option>)}
              </select>
              <input aria-label="Debit" placeholder="Debit" type="number" min="0" step="0.01" value={line.debit} onChange={(e) => setLine(index, 'debit', e.target.value)} />
              <input aria-label="Credit" placeholder="Credit" type="number" min="0" step="0.01" value={line.credit} onChange={(e) => setLine(index, 'credit', e.target.value)} />
              <button type="button" aria-label="Remove line" disabled={lines.length === 2} onClick={() => setLines(lines.filter((_, i) => i !== index))}>×</button>
            </div>
          ))}
        </div>
        <button type="button" onClick={() => setLines([...lines, blankLine])}>Add line</button>{' '}
        <button type="button" aria-expanded={pasting} onClick={() => { setPasting(!pasting); setPasteErrors([]); }}>Paste from a spreadsheet</button>
        {pasting && (
          <label>Copy three columns (account, debit, credit) and paste them here
            <textarea rows={4} autoFocus value="" onChange={() => {}} onPaste={(e) => { e.preventDefault(); paste(e.clipboardData.getData('text')); }} placeholder={'6100\t1500\t\n1000\t\t1500'} />
          </label>
        )}
        {pasteErrors.length > 0 && <ul className="error" role="alert">{pasteErrors.slice(0, 5).map((message) => <li key={message}>{message}</li>)}</ul>}
        <p>Debits <strong><Amount value={total('debit')} /></strong> · Credits <strong><Amount value={total('credit')} /></strong>{!balanced && total('debit') + total('credit') > 0 && <span className="muted"> · {money(Math.abs(total('debit') - total('credit')))} to balance</span>}</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || !balanced}>Post entry</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
