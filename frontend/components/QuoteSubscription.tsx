import { useEffect, useState } from 'react';
import Link from 'next/link';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Quote to subscription (migration 6973): plans attached here start a subscription when the quote is accepted and invoiced
type Line = { plan_id: string; quantity: number };

export default function QuoteSubscription({ quoteId, status }: { quoteId: string; status: string }) {
  const [info, setInfo] = useState<any>(null);
  const [lines, setLines] = useState<Line[]>([]);
  const [coversFirst, setCoversFirst] = useState(true);
  const [editing, setEditing] = useState(false);
  const [busy, setBusy] = useState(false);

  const fill = (d: any) => { setInfo(d); setLines((d.lines || []).map((l: any) => ({ plan_id: l.plan_id, quantity: l.quantity }))); setCoversFirst(d.covers_first !== false); };
  useEffect(() => { rpc<any>('billing', 'quote_plans_get', { p_quote: quoteId }).then(fill, () => setInfo(null)); }, [quoteId]);

  const save = async (next: Line[]) => {
    setBusy(true);
    try { fill(await rpc<any>('billing', 'quote_plans_save', { p_quote: quoteId, p_lines: next, p_covers_first: coversFirst })); setEditing(false); toast.success(next.length ? 'Subscription attached' : 'Subscription removed'); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); } finally { setBusy(false); }
  };

  if (!info || (info.plans.length === 0 && info.lines.length === 0)) return null;
  const open = ['draft', 'sent'].includes(status) && !info.subscription_id;
  return (
    <div className="card no-print" style={{ display: 'grid', gap: 10 }}>
      <h2 style={{ margin: 0, fontSize: 'var(--text-md)' }}>Subscription from this quote</h2>
      {info.subscription_id ? (
        <p className="small" style={{ margin: 0 }}>Started: <Link href={`/dashboard/subscriptions/${info.subscription_id}`}>{info.subscription_number}</Link></p>
      ) : info.lines.length > 0 && !editing ? (
        <>
          <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>{info.lines.map((l: any) => <li key={l.plan_id}>{l.name}{l.quantity > 1 ? ` × ${l.quantity}` : ''}: {money(l.unit_price, info.currency)}</li>)}</ul>
          <p className="muted small" style={{ margin: 0 }}>Starts when the quote is accepted and invoiced. {info.covers_first ? 'The quote’s invoice pays the first period; the subscription bills from the next one.' : 'The subscription bills its first period straight away.'}</p>
          {info.error && <p className="small" role="alert" style={{ margin: 0 }}>It could not start: {info.error}</p>}
          {open && <div className="form-actions"><button type="button" className="small" onClick={() => setEditing(true)}>Change</button><button type="button" className="small" disabled={busy} onClick={() => save([])}>Remove</button></div>}
        </>
      ) : open && !editing ? (
        <>
          <p className="muted small" style={{ margin: 0 }}>Start a subscription by itself when the customer accepts.</p>
          <div><button type="button" className="small" onClick={() => { setLines([{ plan_id: info.plans[0]?.id, quantity: 1 }]); setEditing(true); }}>Attach plans</button></div>
        </>
      ) : null}
      {editing && (
        <div className="stack">
          {lines.map((l, i) => (
            <div key={i} style={{ display: 'flex', gap: 8 }}>
              <select value={l.plan_id} onChange={(e) => setLines(lines.map((x, j) => (j === i ? { ...x, plan_id: e.target.value } : x)))}>
                {info.plans.map((p: any) => <option key={p.id} value={p.id}>{p.name}: {money(p.price, info.currency)}</option>)}
              </select>
              <input type="number" min={1} max={100000} style={{ width: 90 }} aria-label="Quantity" value={l.quantity} onChange={(e) => setLines(lines.map((x, j) => (j === i ? { ...x, quantity: Number(e.target.value) || 1 } : x)))} />
              <button type="button" className="small" onClick={() => setLines(lines.filter((_, j) => j !== i))}>Remove</button>
            </div>
          ))}
          <label className="check small"><input type="checkbox" checked={coversFirst} onChange={(e) => setCoversFirst(e.target.checked)} /> The quote’s invoice pays the first period</label>
          <div className="form-actions">
            <button type="button" className="small" onClick={() => setLines([...lines, { plan_id: info.plans[0]?.id, quantity: 1 }])}>Add a plan</button>
            <button type="button" className="primary small" disabled={busy || lines.length === 0} onClick={() => save(lines)}>Save</button>
            <button type="button" className="small" onClick={() => setEditing(false)}>Cancel</button>
          </div>
        </div>
      )}
    </div>
  );
}
