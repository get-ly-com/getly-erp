import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { APPROVAL_STATUS, cur, day, errorText, pct, pill } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/revenue.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// The pricing side of a quote: its price book, how each line stands against the rules and floor,
// discount approval, saved versions, and turning an accepted quote into an order.

type Line = { description: string; quantity: number; unit_price: number; discount: number; net: number; list_price: number | null;
  floor_price: number | null; rule: string | null; rule_discount: number; effective_discount: number; extra_discount: number; below_floor: boolean; floor_held: boolean };
type Overview = {
  check: { book_id: string | null; book_name: string | null; currency: string; lines: Line[]; max_extra: number; needs: 'manager' | 'owner' | null;
    floor_breaches: number; approval: string; approved_current: boolean | null;
    settings: { approvals_on: boolean; manager_percent: number; owner_percent: number } };
  role: string; me: string;
  pricing: { approval: string; needs: string | null; max_extra_discount: number; request_note: string | null; requested_by: string | null; requested_at: string | null;
    decided_at: string | null; decision_note: string | null; requested_name: string | null; decided_name: string | null } | null;
  versions: { version: number; subtotal: number; total: number; lines: number; line_items: any[]; valid_until: string | null; created_at: string; by: string | null }[];
  books: { id: string; name: string; currency: string }[];
  order: { id: string; number: number; status: string; invoice_id: string | null; revenue_contract_id: string | null } | null;
};

export default function QuotePricing({ quote, onChanged }: { quote: any; onChanged: () => void }) {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [note, setNote] = useState('');
  const [showVersions, setShowVersions] = useState(false);

  const load = useCallback(async () => {
    try {
      setData(await rpc<Overview>('revenue', 'quote_overview', { p_quote: quote.id }));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, [quote.id]);
  // Reload whenever the quote itself changes (saved lines, status)
  useEffect(() => { load(); }, [load, quote.updated_at, quote.status]);

  const { busy, run } = useSubmit();
  const act = (task: () => Promise<unknown>, done: string, detail?: string) => run(async () => {
    try {
      await task();
      toast.success(done, detail ? { detail } : undefined);
      setNote('');
      await load();
      await onChanged();
    } catch (err) { toast.error('That didn’t work', { detail: errorText(err) }); }
  });

  if (error) return <div className="card no-print"><p className="error">{error}</p></div>;
  if (!data) return null;

  const { check, pricing } = data;
  const isManager = ['owner', 'admin'].includes(data.role);
  const canDecide = pricing?.approval === 'pending' && (pricing.needs === 'owner' ? data.role === 'owner' : isManager)
    && (pricing.requested_by !== data.me || data.role === 'owner');
  const status = check.needs ? (check.approved_current ? 'approved' : pricing?.approval === 'pending' ? 'pending' : pricing?.approval === 'rejected' ? 'rejected' : 'needed') : 'within';
  const c = check.currency;

  return (
    <div className="card no-print">
      <div className={r.between}>
        <h3 className={r.title}>Pricing and approval
          <span className="muted small">{check.book_name ? `Price book: ${check.book_name}` : 'No price book, so only the discount you enter counts'}</span>
        </h3>
        {quote.status === 'draft' && data.books.length > 0 && (
          <label className="small">Price book{' '}
            <select value={check.book_id || ''} disabled={busy} onChange={(e) => act(() => rpc('revenue', 'set_quote_book', { p_quote: quote.id, p_book: e.target.value || null }), 'Price book changed')}>
              <option value="">Default for the customer</option>
              {data.books.map((b) => <option key={b.id} value={b.id}>{b.name} ({b.currency})</option>)}
            </select>
          </label>
        )}
      </div>

      <div className="table-wrap">
        <table>
          <thead><tr><th>Line</th><th className="num">List</th><th>Rule</th><th className="num">Rule gives</th><th className="num">Discount given</th><th className="num">Beyond the rules</th><th className="num">Floor</th></tr></thead>
          <tbody>
            {check.lines.map((l, i) => (
              <tr key={i}>
                <td className="wrap">{l.description}</td>
                <td className="num">{l.list_price === null ? <span className="muted">Not in book</span> : cur(l.list_price, c)}</td>
                <td className="wrap">{l.rule || <span className="muted">None</span>}{l.floor_held && <div className="muted small">Held at the floor</div>}</td>
                <td className="num">{pct(l.rule_discount)}</td>
                <td className="num">{pct(l.effective_discount)}</td>
                <td className={`num ${Number(l.extra_discount) > 0 ? r.warn : ''}`}>{pct(l.extra_discount)}</td>
                <td className={`num ${l.below_floor ? r.bad : ''}`}>{l.floor_price === null ? '-' : cur(l.floor_price, c)}{l.below_floor && <div className="small">Below floor</div>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      {check.floor_breaches > 0 && <p className="error">A line is below its floor price, so this quote can’t be sent. Raise the price or lower the discount.</p>}
      {check.floor_breaches === 0 && status === 'within' && <p className={r.sub}>Within the pricing rules{check.settings.approvals_on ? '' : ' (approvals are off)'}. No approval needed.</p>}
      {check.floor_breaches === 0 && status === 'approved' && <p className="notice">Approved by {pricing?.decided_name || 'a manager'} on {day(pricing?.decided_at)}.{pricing?.decision_note ? ` “${pricing.decision_note}”` : ''}</p>}

      {check.floor_breaches === 0 && ['needed', 'rejected'].includes(status) && (
        <div className={r.stack}>
          {status === 'rejected' && <p className="error">Not approved{pricing?.decision_note ? `: ${pricing.decision_note}` : ''}. Change the discount, or ask again with a reason.</p>}
          <p className={r.sub}>This quote gives {pct(check.max_extra)} more than the rules allow, so {check.needs === 'owner' ? 'an owner' : 'a manager'} needs to approve it before it is sent
            (limits: manager above {pct(check.settings.manager_percent)}, owner above {pct(check.settings.owner_percent)}).</p>
          {quote.status === 'draft' && (
            <div className={r.row}>
              <input style={{ flex: 1, minWidth: 220 }} maxLength={1000} placeholder="Why this discount? (optional)" value={note} onChange={(e) => setNote(e.target.value)} />
              <button className="primary" disabled={busy} onClick={() => act(() => rpc('revenue', 'request_quote_approval', { p_quote: quote.id, p_note: note }), 'Approval asked for', 'Managers see it in their alerts')}>Ask for approval</button>
            </div>
          )}
        </div>
      )}

      {status === 'pending' && (
        <div className={r.stack}>
          <p className="notice">Waiting for {pricing?.needs === 'owner' ? 'an owner' : 'a manager'} to approve {pct(pricing?.max_extra_discount)} beyond the rules.
            Asked by {pricing?.requested_name || 'someone'} on {day(pricing?.requested_at)}.{pricing?.request_note ? ` “${pricing.request_note}”` : ''}</p>
          {canDecide && (
            <div className={r.row}>
              <input style={{ flex: 1, minWidth: 220 }} maxLength={1000} placeholder="A note for the seller (needed to say no)" value={note} onChange={(e) => setNote(e.target.value)} />
              <button className="primary" disabled={busy} onClick={() => act(() => rpc('revenue', 'decide_quote_approval', { p_quote: quote.id, p_approve: true, p_note: note }), 'Discount approved')}>Approve</button>
              <button className="danger" disabled={busy} onClick={() => act(() => rpc('revenue', 'decide_quote_approval', { p_quote: quote.id, p_approve: false, p_note: note }), 'Sent back to the seller')}>Say no</button>
            </div>
          )}
        </div>
      )}

      <div className={r.between} style={{ marginTop: 'var(--s-3)' }}>
        <button className="link" onClick={() => setShowVersions(!showVersions)}>{showVersions ? 'Hide' : 'Show'} versions ({data.versions.length})</button>
        {data.order ? (
          <span className="small">
            Order <Link href="/dashboard/revenue/orders">SO-{String(data.order.number).padStart(4, '0')}</Link> <span className={`badge ${data.order.status === 'invoiced' ? 'posted' : 'open'}`}>{data.order.status === 'invoiced' ? 'Invoiced' : 'Open'}</span>
            {data.order.revenue_contract_id && <> · <Link href={`/dashboard/revenue/contracts/${data.order.revenue_contract_id}`}>Revenue contract</Link></>}
            {data.order.status === 'open' && <> · <button className="small" disabled={busy} onClick={() => act(() => rpc('revenue', 'invoice_order', { p_order: data.order!.id }), 'Invoice drafted', 'Find it in Accounting')}>Create invoice</button></>}
          </span>
        ) : quote.status === 'sent' && (
          <button disabled={busy} onClick={async () => {
            if ((await confirmDialog(`Accept ${quote.quote_number} as a sales order? The deal is marked won and a revenue contract is drafted. You create the invoice from the order.`))) {
              act(() => rpc('revenue', 'order_from_quote', { p_quote: quote.id }), 'Order created', 'Invoice it when you are ready');
            }
          }}>Accept as an order</button>
        )}
      </div>

      {showVersions && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Version</th><th>Saved</th><th>By</th><th className="num">Lines</th><th className="num">Subtotal</th><th className="num">Total</th><th className="num">Change</th></tr></thead>
            <tbody>
              {data.versions.map((v, i) => {
                const before = data.versions[i + 1];
                const change = before ? Number(v.total) - Number(before.total) : 0;
                return (
                  <tr key={v.version}>
                    <td>v{v.version}{i === 0 && <> <span className="badge new">Current</span></>}</td>
                    <td>{day(v.created_at)}</td>
                    <td>{v.by || '-'}</td>
                    <td className="num">{v.lines}</td>
                    <td className="num">{cur(v.subtotal, c)}</td>
                    <td className="num">{cur(v.total, c)}</td>
                    <td className="num">{before ? `${change >= 0 ? '+' : ''}${cur(change, c)}` : 'First'}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
