import { ChangeEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import SpendNav from '@/components/SpendNav';
import SpendCategoryRules, { NEW_RULE, Rule, RuleDraft, ruleTextFor } from '@/components/SpendCategoryRules';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import { TXN_STATUS, parseStatement, useSpend } from '@/lib/spend';
import useSubmit from '@/lib/useSubmit';
import Segmented from '@/components/ui/Segmented';
import k from '@/styles/spend.module.css';

export default function SpendTransactions() {
  return <AppShell><Transactions /></AppShell>;
}

const TXN_BADGE: Record<string, string> = { open: 'pending', posted: 'posted', personal: 'void', ignored: 'void', matched: 'approved', settled: 'paid' };

type Filter = 'open' | 'posted' | 'other' | 'all';

function Transactions() {
  const { data, error, setError, load } = useSpend();
  const [filter, setFilter] = useState<Filter>('open');
  const [q, setQ] = useState('');
  const [cardId, setCardId] = useState('');
  const [flip, setFlip] = useState(false);
  const [picked, setPicked] = useState<Record<string, string>>({});
  const { busy, run } = useSubmit();
  const [openId, setOpenId] = useState<string | null>(null);
  const [rules, setRules] = useState<{ rules: Rule[]; sources: Record<string, string> }>({ rules: [], sources: {} });
  const [ruleDraft, setRuleDraft] = useState<RuleDraft | null>(null);
  const loadRules = useCallback(async () => {
    try { setRules(await rpc('spend', 'category_rules_list')); } catch { /* the rules list is extra; the page still works */ }
  }, []);
  useEffect(() => { loadRules(); }, [loadRules]);
  // VAT rates for marking the VAT shown on a receipt; posting splits it out of the card amount
  const [taxRates, setTaxRates] = useState<{ id: string; name: string; rate: number; is_active: boolean }[]>([]);
  useEffect(() => { rows<any>('accounting', 'tax_rates').then((r) => setTaxRates((r || []).filter((x: any) => x.is_active))).catch(() => setTaxRates([])); }, []);
  const reloadAll = async () => { await Promise.all([load(), loadRules()]); };
  // The category chosen in the list, else the one a rule or the merchant's history suggested
  const pick = (t: { id: string; category_id: string | null }) => picked[t.id] ?? t.category_id ?? '';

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
      await rpc('spend', 'review_card_txn', { p_txn: id, p_status: status, p_category: status === 'posted' ? pick(data!.transactions.find((t) => t.id === id)!) || null : null, p_note: null });
      await reloadAll();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const setTax = (id: string, taxRate: string) => run(async () => {
    try {
      await rpc('spend', 'set_card_txn_tax', { p_txn: id, p_tax_rate: taxRate || null });
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (!data) {
    return <div className="stack"><SpendNav />{error ? <ErrorNotice title="Could not load spend" message={error} onRetry={() => load()} /> : <><SkeletonStats count={4} /><SkeletonTable rows={6} columns={6} /></>}</div>;
  }

  const inFilter = (t: { status: string }, f: Filter) => f === 'all' ? true : f === 'other' ? ['personal', 'ignored'].includes(t.status) : t.status === f;
  const needle = q.trim().toLowerCase();
  const shown = data.transactions.filter((t) => inFilter(t, filter) && (!needle || `${t.merchant} ${cardName[t.card_id] || ''}`.toLowerCase().includes(needle)));
  const n = (f: Filter) => data.transactions.filter((t) => inFilter(t, f)).length;
  const oldestOpen = data.transactions.filter((t) => t.status === 'open').reduce<string | null>((a, t) => (!a || t.txn_date < a ? t.txn_date : a), null);
  const catName = Object.fromEntries(data.categories.map((c) => [c.id, c.name]));
  const taxName = Object.fromEntries(taxRates.map((r) => [r.id, `${r.name}`]));
  const toReview = data.transactions.filter((t) => t.status === 'open');
  const postedTotal = data.transactions.filter((t) => t.status === 'posted').reduce((sum, t) => sum + Number(t.amount || 0), 0);
  const openTxn = data.transactions.find((t) => t.id === openId) || null;

  return (
    <div className="stack">
      <SpendNav />
      <div className="page-head">
        <div>
          <h1>Card transactions</h1>
          <p className="muted">Import a statement, check each charge’s category (rules and past postings fill most in) and post it. Personal charges stay off the books.</p>
        </div>
      </div>

      <ErrorNotice message={error} />

      <div className="stats">
        <button type="button" className="card stat-link" onClick={() => setFilter('open')}>
          <span className="stat-label">To review</span>
          <span className="stat-value">{toReview.length}</span>
        </button>
        <div className="card"><span className="stat-label">Waiting to post</span><span className="stat-value">{money(toReview.reduce((sum, t) => sum + Number(t.amount || 0), 0))}</span></div>
        <div className="card"><span className="stat-label">Posted</span><span className="stat-value">{money(postedTotal)}</span></div>
        <div className="card"><span className="stat-label">Cards</span><span className="stat-value">{cards.filter((c) => c.is_active).length}</span></div>
      </div>

      {toReview.length > 0 && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul><li><b>{toReview.length}</b> {toReview.length === 1 ? 'charge is' : 'charges are'} waiting for a category{oldestOpen ? `, the oldest from ${formatDate(oldestOpen)}` : ''}. Unposted charges are missing from your expenses. <button type="button" className="link" onClick={() => setFilter('open')}>Review them</button></li></ul>
        </div>
      )}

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
        <div className={k.listBar}>
          <label className={k.search}><span className="sr-only">Search transactions</span>
            <input type="search" placeholder="Search merchant or card" value={q} onChange={(e) => setQ(e.target.value)} /></label>
          <Segmented label="Show transactions" size="sm" value={filter} onChange={setFilter} options={[
            { value: 'open', label: `To review ${n('open')}` }, { value: 'posted', label: `Posted ${n('posted')}` },
            { value: 'other', label: `Personal/ignored ${n('other')}` }, { value: 'all', label: `All ${n('all')}` }]} />
        </div>
        {shown.length === 0 ? (
          needle ? <EmptyState compact icon="search" title="No transactions match" line="Try another search." action={{ label: 'Clear search', onClick: () => setQ('') }} /> :
          <EmptyState compact icon="money" title={filter === 'open' ? 'All caught up' : 'No transactions here'} line={filter === 'open' ? 'Every imported charge has been sorted. Import the next statement above when it arrives.' : 'Import a card statement above and its lines appear here.'} />
        ) : (
          <table className={k.collapse}>
            <thead><tr><th>Date</th><th>Merchant</th><th className={k.lo}>Card</th><th className="num">Amount</th><th>Category</th>{taxRates.length > 0 && <th>VAT</th>}<th>Status</th><th /></tr></thead>
            <tbody>
              {shown.map((t) => (
                <tr key={t.id}>
                  <td>{formatDate(t.txn_date)}</td>
                  <td><button type="button" className="link" onClick={() => setOpenId(t.id)} aria-label={`Open details for ${t.merchant}`}>{t.merchant}</button></td>
                  <td className={`muted ${k.lo}`}>{cardName[t.card_id]}</td>
                  <td className="num">{money(t.amount)}</td>
                  <td>
                    {t.status === 'open' ? (
                      <><select aria-label={`Category for ${t.merchant}`} value={pick(t)} onChange={(e) => setPicked({ ...picked, [t.id]: e.target.value })}>
                        <option value="">Choose…</option>
                        {data.categories.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                      </select>
                      {!(t.id in picked) && rules.sources[t.id] === 'rule' && <div className="muted small">From a rule</div>}
                      {!(t.id in picked) && rules.sources[t.id] === 'learned' && <div className="muted small">Same as last time</div>}
                      {pick(t) && <button type="button" className="link small" onClick={() => setRuleDraft({ ...NEW_RULE, match_text: ruleTextFor(t.merchant), category_id: pick(t) })}>Always</button>}
                      </>
                    ) : (t.category_id && t.status === 'posted' ? catName[t.category_id] : '—')}
                  </td>
                  {taxRates.length > 0 && (
                    <td>
                      {t.status === 'open' && !t.claim_id ? (
                        <select aria-label={`VAT for ${t.merchant}`} value={t.tax_rate_id || ''} disabled={busy} onChange={(e) => setTax(t.id, e.target.value)}>
                          <option value="">No VAT</option>
                          {taxRates.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
                        </select>
                      ) : (t.tax_rate_id ? taxName[t.tax_rate_id] || 'VAT' : '—')}
                    </td>
                  )}
                  <td><span className={`badge ${TXN_BADGE[t.status] || ''}`}>{TXN_STATUS[t.status] || t.status}</span></td>
                  <td className="num">
                    {t.claim_id ? <span className="muted">On a claim</span> : t.status === 'open' ? (
                      <>
                        <button type="button" className="small" disabled={busy || !pick(t)} onClick={() => review(t.id, 'posted')}>Post</button>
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
        <p className="muted small" aria-live="polite">{shown.length} {shown.length === 1 ? 'transaction' : 'transactions'}</p>
        {data.categories.length === 0 && <p className="muted">No expense categories yet. Add them in HR → Expenses settings.</p>}
      </div>

      <SpendCategoryRules rules={rules.rules} cards={cards} categories={data.categories} draft={ruleDraft} setDraft={(d) => { setRuleDraft(d); if (d) setTimeout(() => document.getElementById('category-rules')?.scrollIntoView({ behavior: 'smooth' }), 0); }} onSaved={reloadAll} />

      <Drawer open={!!openTxn} title={openTxn?.merchant || ''} subtitle={openTxn ? `${formatDate(openTxn.txn_date)} · ${cardName[openTxn.card_id] || ''}` : undefined} onClose={() => setOpenId(null)}>
        {openTxn && (
          <dl className="stack">
            <div><dt className="stat-label">Amount</dt><dd className="stat-value">{money(openTxn.amount)}</dd></div>
            <div><dt className="stat-label">Status</dt><dd><span className={`badge ${TXN_BADGE[openTxn.status] || ''}`}>{TXN_STATUS[openTxn.status] || openTxn.status}</span></dd></div>
            <div><dt className="stat-label">Category</dt><dd>{openTxn.category_id ? catName[openTxn.category_id] || '—' : 'Not chosen yet'}</dd></div>
            <div><dt className="stat-label">VAT</dt><dd>{openTxn.tax_rate_id ? `${taxName[openTxn.tax_rate_id] || 'VAT'}, included in the amount` : 'No VAT'}</dd></div>
            <div><dt className="stat-label">Expense claim</dt><dd>{openTxn.claim_id ? 'Matched to a claim' : 'None'}</dd></div>
          </dl>
        )}
        {openTxn && openTxn.status === 'open' && !openTxn.claim_id && <p className="muted small">Choose a category in the list, mark the VAT if the receipt shows it, then Post.</p>}
      </Drawer>
    </div>
  );
}
