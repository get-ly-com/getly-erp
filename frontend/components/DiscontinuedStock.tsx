import { useEffect, useState } from 'react';
import { useAccount } from '@/components/AppShell';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Discontinued stock (migration 7330): discontinued items still on the shelf or still on open purchase orders.
// Anyone who can read stock sees the list. Owners, admins and managers can mark or unmark an item by SKU.
// Hidden when the RPC is missing (before 7330 is applied) or the user cannot read stock.

type Location = { location: string; quantity: number };
type OpenPo = { po_id: string; po_number: string; status: string };
type Row = {
  item_id: string; sku: string | null; name: string; source: 'list' | 'name'; reason: string | null;
  on_hand: number; stock_value: number; locations: Location[]; po_qty: number; po_value: number; po_count: number; pos: OpenPo[];
};
type Summary = { items: number; stock_items: number; stock_value: number; po_items: number; po_value: number; po_orders: number; listed: number };
type Result = { currency: string; summary: Summary; items: Row[] };

const MANAGER_ROLES = ['owner', 'admin', 'manager'];
const errorText = (err: unknown) => (err instanceof Error ? err.message : 'Something went wrong');

export default function DiscontinuedStock() {
  const account = useAccount();
  const tenant = account?.tenantId ?? '';
  const canMark = MANAGER_ROLES.includes(account?.role ?? '');
  const [data, setData] = useState<Result | null>(null);
  const [sku, setSku] = useState('');
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState('');

  const load = () => {
    rpc<Result>('analytics', 'discontinued_stock')
      .then(setData)
      .catch(() => setData(null));
  };
  useEffect(() => { setData(null); load(); }, [tenant]); // eslint-disable-line react-hooks/exhaustive-deps

  const mark = async (discontinued: boolean, targetSku: string) => {
    setBusy(true);
    setNote('');
    try {
      await rpc('analytics', 'dc7330_set', { p_sku: targetSku.trim(), p_discontinued: discontinued, p_reason: discontinued ? reason.trim() || null : null });
      if (discontinued) { setSku(''); setReason(''); }
      load();
    } catch (err) {
      setNote(errorText(err));
    } finally {
      setBusy(false);
    }
  };

  if (!data) return null;
  if (data.summary.items === 0 && !canMark) return null;
  const s = data.summary;
  const money = (n: number) => compactMoney(Number(n) || 0, data.currency);

  return (
    <section className="card stack" id="discontinued-stock" aria-label="Discontinued stock">
      <span className="muted">Discontinued stock</span>
      {s.items === 0 ? (
        <p style={{ margin: 0 }}>No discontinued items are holding stock or sitting on an open purchase order.</p>
      ) : (
        <>
          <strong style={{ fontSize: 22 }}>{money(s.stock_value + s.po_value)} tied up in {s.items} discontinued {s.items === 1 ? 'item' : 'items'}</strong>
          <p className="muted" style={{ margin: 0 }}>
            {s.stock_items > 0 ? `${money(s.stock_value)} on hand across ${s.stock_items} ${s.stock_items === 1 ? 'item' : 'items'}` : 'Nothing on hand'}
            {s.po_items > 0 ? ` · ${money(s.po_value)} still on ${s.po_orders} open purchase ${s.po_orders === 1 ? 'order' : 'orders'}` : ''}
          </p>
          <ul className="stack" style={{ margin: 0, paddingLeft: 18 }}>
            {data.items.slice(0, 8).map((r) => (
              <li key={r.item_id}>
                <b>{r.name}</b>{r.sku ? <span className="muted small"> ({r.sku})</span> : null}
                <span className="muted small">
                  {' '}{r.on_hand > 0 ? `· ${r.on_hand} on hand, ${money(r.stock_value)}` : ''}
                  {r.po_count > 0 ? ` · ${r.po_qty} still on ${r.po_count} open ${r.po_count === 1 ? 'order' : 'orders'}` : ''}
                  {r.source === 'name' ? ' · named as discontinued' : ''}
                </span>
                {canMark && r.source === 'list' && r.sku && (
                  <button type="button" className="ghost small" disabled={busy} onClick={() => mark(false, r.sku as string)}>Take off list</button>
                )}
              </li>
            ))}
          </ul>
        </>
      )}
      {canMark && (
        <form className="stack" onSubmit={(e) => { e.preventDefault(); if (sku.trim()) mark(true, sku); }}>
          <span className="muted small">Mark an item discontinued by SKU. The item itself is not changed.</span>
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <input aria-label="SKU" placeholder="SKU" value={sku} maxLength={100} onChange={(e) => setSku(e.target.value)} />
            <input aria-label="Reason" placeholder="Reason (optional)" value={reason} maxLength={300} onChange={(e) => setReason(e.target.value)} />
            <button type="submit" disabled={busy || !sku.trim()}>Mark discontinued</button>
          </div>
          {note && <span role="alert" className="small" style={{ color: 'var(--danger, #b42318)' }}>{note}</span>}
        </form>
      )}
    </section>
  );
}
