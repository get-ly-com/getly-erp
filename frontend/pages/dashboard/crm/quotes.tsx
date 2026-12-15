import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import EmptyState from '@/components/EmptyState';
import QuoteChase from '@/components/QuoteChase';
import QuoteExpiry from '@/components/QuoteExpiry';
import QuoteForm from '@/components/QuoteForm';
import QuoteLab from '@/components/QuoteLab';
import QuoteWinRate from '@/components/QuoteWinRate';
import { SkeletonTable } from '@/components/Skeleton';
import { api, formatDate, money, today } from '@/lib/api';
import { usePrefill } from '@/lib/prefill';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { plural } from '@/lib/format';
import styles from '@/styles/crm.module.css';

export const quoteLabel = (quote: any) =>
  (quote.status === 'sent' && quote.valid_until && quote.valid_until < today() ? 'expired' : quote.status);

export const quoteBadge = (label: string) =>
  (label === 'accepted' ? 'paid' : label === 'sent' ? 'sent' : label === 'declined' || label === 'expired' ? 'void' : '');

export default function Quotes() {
  return <AppShell><QuotesApp /></AppShell>;
}

function QuotesApp() {
  const router = useRouter();
  const account = useAccount();
  const [quotes, setQuotes] = useState<any[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [prefilled, setPrefilled] = useState<any>(null);
  const [status, setStatus] = useState<'all' | 'draft' | 'sent' | 'expired' | 'accepted'>('all');
  const [search, setSearch] = useState('');
  // From the command palette: a filled-in quote to check
  usePrefill('quote', !loading, (fields) => { setPrefilled({ ...fields, _prepared: true }); setAdding(true); });

  const load = () => {
    setLoading(true);
    setError('');
    api.get('/api/crm/quotes')
      .then(setQuotes)
      .catch((err) => setError(err.message))
      .finally(() => setLoading(false));
  };
  useEffect(() => { load(); }, []);

  const countOf = (which: string) => quotes.filter((quote) => which === 'all' || quoteLabel(quote) === which).length;
  const text = search.trim().toLowerCase();
  const visible = quotes.filter((quote) => (status === 'all' || quoteLabel(quote) === status)
    && (!text || [quote.quote_number, quote.company?.name, quote.contact?.name, quote.deal?.title].some((v) => (v || '').toLowerCase().includes(text))));
  const out = quotes.filter((quote) => quoteLabel(quote) === 'sent');
  const outValue = out.reduce((sum, quote) => sum + Number(quote.total || 0), 0);
  const weekAhead = new Date(Date.now() + 7 * 86400000).toISOString().slice(0, 10);
  const expiringSoon = out.filter((quote) => quote.valid_until && quote.valid_until <= weekAhead);
  const expired = countOf('expired');
  const decided = countOf('accepted') + countOf('declined');
  const filtered = status !== 'all' || Boolean(text);
  const clearFilters = () => { setStatus('all'); setSearch(''); };

  return (
    <div className="stack">
      <CrmNav />
      <div className="page-head">
        <h1>Quotes</h1>
        <button className="primary" onClick={() => setAdding(true)}>New quote</button>
      </div>

      <ErrorNotice message={error} onRetry={load} />

      {!loading && quotes.length > 0 && (
        <>
          <div className="stats">
            <Stat label="Waiting on the customer" value={money(outValue)} note={plural(out.length, 'sent quote')} />
            <Stat label="Expiring within 7 days" value={expiringSoon.length} tone={expiringSoon.length ? 'warn' : undefined} note={expiringSoon.length ? 'Follow up before they lapse' : 'Nothing about to lapse'} />
            <Stat label="Expired, not answered" value={expired} tone={expired ? 'bad' : undefined} note={expired ? 'Re-send or close these' : 'None'} />
            <Stat label="Accept rate" value={decided ? `${Math.round((countOf('accepted') / decided) * 100)}%` : '—'} note={`${countOf('accepted')} accepted, ${countOf('declined')} declined`} />
          </div>
          {(expiringSoon.length > 0 || expired > 0) && (
            <div className={styles.attention} role="note">
              <span className="grow">
                <strong>Follow up next:</strong> {expiringSoon.length > 0 ? `${plural(expiringSoon.length, 'quote')} expire within a week` : ''}{expiringSoon.length > 0 && expired > 0 ? ' and ' : ''}{expired > 0 ? `${plural(expired, 'quote')} already expired without an answer` : ''}.
              </span>
              <button type="button" onClick={() => setStatus(expired > 0 ? 'expired' : 'sent')}>{expired > 0 ? 'Show expired' : 'Show sent'}</button>
            </div>
          )}
          {account?.isManager && account.tenantId && <QuoteLab tenant={account.tenantId} />}
          {account?.isManager && account.tenantId && <QuoteChase tenant={account.tenantId} />}
          {account?.isManager && account.tenantId && <QuoteExpiry tenant={account.tenantId} />}
          <div className="card stack">
            <div className={styles.listTools}>
              <Segmented label="Quote status" value={status} onChange={setStatus} options={[
                { value: 'all', label: `All ${quotes.length}` },
                { value: 'draft', label: `Draft ${countOf('draft')}` },
                { value: 'sent', label: `Sent ${out.length}` },
                { value: 'expired', label: `Expired ${expired}` },
                { value: 'accepted', label: `Accepted ${countOf('accepted')}` }
              ]} />
              <label className={styles.inlineSearch}><span className="sr-only">Search quotes</span>
                <input type="search" placeholder="Number, customer or deal" value={search} onChange={(e) => setSearch(e.target.value)} />
              </label>
            </div>
            <span className={styles.resultCount} aria-live="polite">{visible.length} shown{filtered && <> · <button type="button" className="link" onClick={clearFilters}>Clear filters</button></>}</span>
          </div>
        </>
      )}

      {loading ? <SkeletonTable rows={6} columns={6} /> : (
        <div className="card table-wrap" aria-live="polite" aria-busy={loading}>
          <table>
            <thead><tr><th>Quote</th><th>For</th><th className={styles.hideSm}>Deal</th><th className={styles.hideSm}>Date</th><th>Status</th><th className="num">Total</th></tr></thead>
            <tbody>
              {quotes.length === 0 && (
                <tr><td colSpan={6}><EmptyState compact icon="quote" title="No quotes yet" line="Send a clear, priced quote and turn it into an invoice when it's accepted."
                  action={{ label: 'New quote', onClick: () => setAdding(true) }} /></td></tr>
              )}
              {quotes.length > 0 && visible.length === 0 && (
                <tr><td colSpan={6}><EmptyState compact icon="search" title="No quotes match" line="Try another status or search." action={{ label: 'Clear filters', onClick: clearFilters }} /></td></tr>
              )}
              {visible.map((quote) => (
                <tr key={quote.id}>
                  <td><Link href={`/dashboard/crm/quote/${quote.id}`}>{quote.quote_number}</Link></td>
                  <td className="wrap">{quote.company?.name || quote.contact?.name || '—'}</td>
                  <td className={`wrap ${styles.hideSm}`}>{quote.deal ? <Link href={`/dashboard/crm/deal/${quote.deal.id}`}>{quote.deal.title}</Link> : '—'}</td>
                  <td className={styles.hideSm}>{formatDate(quote.issue_date)}</td>
                  <td><span className={`badge ${quoteBadge(quoteLabel(quote))}`}>{quoteLabel(quote)}</span></td>
                  <td className="num">{money(quote.total)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {!loading && account?.isManager && account.tenantId && <QuoteWinRate tenant={account.tenantId} />}

      {adding && <QuoteForm initial={prefilled || undefined} onClose={() => { setAdding(false); setPrefilled(null); }} onSaved={(id) => { router.push(`/dashboard/crm/quote/${id}`); }} />}
    </div>
  );
}
