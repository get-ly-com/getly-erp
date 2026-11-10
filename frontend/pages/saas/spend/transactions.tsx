import { ChangeEvent, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import SpendNav from '@/components/SpendNav';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { TXN_STATUS, parseStatement, useSpend } from '@/lib/spend';
import useSubmit from '@/lib/useSubmit';

export default function SpendTransactions() {
  return <AppShell><Transactions /></AppShell>;
}

const FILTERS = [['open', 'To review'], ['posted', 'Posted'], ['other', 'Personal and ignored'], ['all', 'All']];

function Transactions() {
  const { data, error, setError, load } = useSpend();
  const [filter, setFilter] = useState('open');
  const [cardId, setCardId] = useState('');
  const [flip, setFlip] = useState(false);
  const [picked, setPicked] = useState<Record<string, string>>({});
  const { busy, run } = useSubmit();

  const cards = data?.cards || [];
  const card = cardId || cards[0]?.id || '';
  const cardName = useMemo(() => Object.fromEntries(cards.map((c) => [c.id, `${c.name} ••${c.last4}`])), [cards]);

  const importFile = (event: ChangeEvent<HTMLInputElement>) => {
    const file = event.target.files?.[0];
    event.target.value = '';
    if (!file || !card) return;
    return run(async () => {
      try {
        const lines = parseStatement(await file.text()).map((l) => (flip ? { ...l, amount: -l.amount } : l));
        const result = await rpc<any>('spend', 'import_card_lines', { p_card: card, p_file: file.name, p_format: 'csv', p_lines: lines });
        toast.success(`${result.added} transactions added`, { detail: result.skipped ? `${result.skipped} already imported or blank` : undefined });
        setFilter('open');
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const review = (id: string, status: string) => run(async () => {
    try {
      await rpc('spend', 'review_card_txn', { p_txn: id, p_status: status, p_category: status === 'posted' ? picked[id] || null : null, p_note: null });
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (!data) {
    return <div className="stack"><SpendNav />{error ? <p className="error">{error}</p> : <SkeletonTable rows={6} columns={5} />}</div>;
  }

  const shown = data.transactions.filter((t) =>
    filter === 'all' ? true : filter === 'other' ? ['personal', 'ignored'].includes(t.status) : t.status === filter);
  const catName = Object.fromEntries(data.categories.map((c) => [c.id, c.name]));

  return (
    <div className="stack">
      <SpendNav />
      <div className="page-head">
        <div>
          <h1>Card transactions</h1>
          <p className="muted">Import a statement, pick a category for each charge and post it. Personal charges stay off the books.</p>
        </div>
      </div>

      {error && <p className="error">{error}</p>}

      <div className="card">
        <h2>Import a statement</h2>
        {cards.length === 0 ? (
          <p className="muted">Add a card on the Cards page first.</p>
        ) : (
          <div className="report-filters">
            <label>Card
              <select value={card} onChange={(e) => setCardId(e.target.value)}>
                {cards.filter((c) => c.is_active).map((c) => <option key={c.id} value={c.id}>{c.name} ••{c.last4}</option>)}
              </select>
            </label>
            <label className="check"><input type="checkbox" checked={flip} onChange={(e) => setFlip(e.target.checked)} /> Charges are negative in this file</label>
            <label>CSV file<input type="file" accept=".csv,text/csv" disabled={busy} onChange={importFile} /></label>
          </div>
        )}
        <p className="muted">Needs date, description and amount columns (or debit and credit). Lines already imported are skipped.</p>
      </div>

      <div className="card table-wrap">
        <div className="report-filters">
          {FILTERS.map(([key, label]) => (
            <button key={key} type="button" className={filter === key ? 'primary small' : 'ghost small'} onClick={() => setFilter(key)}>
              {label}{key === 'open' ? ` (${data.transactions.filter((t) => t.status === 'open').length})` : ''}
            </button>
          ))}
        </div>
        {shown.length === 0 ? (
          <EmptyState compact icon="money" title={filter === 'open' ? 'Nothing to review' : 'No transactions here'} line="Imported card lines appear here." />
        ) : (
          <table>
            <thead><tr><th>Date</th><th>Merchant</th><th>Card</th><th className="num">Amount</th><th>Category</th><th>Status</th><th /></tr></thead>
            <tbody>
              {shown.map((t) => (
                <tr key={t.id}>
                  <td>{formatDate(t.txn_date)}</td>
                  <td>{t.merchant}</td>
                  <td className="muted">{cardName[t.card_id]}</td>
                  <td className="num">{money(t.amount)}</td>
                  <td>
                    {t.status === 'open' ? (
                      <select aria-label={`Category for ${t.merchant}`} value={picked[t.id] || ''} onChange={(e) => setPicked({ ...picked, [t.id]: e.target.value })}>
                        <option value="">Choose…</option>
                        {data.categories.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                      </select>
                    ) : (t.category_id && t.status === 'posted' ? catName[t.category_id] : '—')}
                  </td>
                  <td>{TXN_STATUS[t.status] || t.status}</td>
                  <td className="num">
                    {t.claim_id ? <span className="muted">On a claim</span> : t.status === 'open' ? (
                      <>
                        <button type="button" className="primary small" disabled={busy || !picked[t.id]} onClick={() => review(t.id, 'posted')}>Post</button>
                        <button type="button" className="ghost small" disabled={busy} onClick={() => review(t.id, 'personal')}>Personal</button>
                        <button type="button" className="ghost small" disabled={busy} onClick={() => review(t.id, 'ignored')}>Ignore</button>
                      </>
                    ) : (
                      <button type="button" className="ghost small" disabled={busy} onClick={() => review(t.id, 'open')}>{t.status === 'posted' ? 'Unpost' : 'Review again'}</button>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
        {data.categories.length === 0 && <p className="muted">No expense categories yet. Add them in HR → Expenses settings.</p>}
      </div>
    </div>
  );
}
