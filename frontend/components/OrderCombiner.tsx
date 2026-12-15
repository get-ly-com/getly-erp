import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Order combiner (6130): per supplier, do the draft orders and reorder suggestions reach the supplier's minimum order or
// free-delivery level, which items due within 30 days could be pulled forward to get there, and is the delivery saved worth
// the extra stock carried. Owners, admins and accountants (same as smart reorder). Hides itself until 6130 is applied, or
// when no supplier has anything to order.

type Status = 'combine' | 'pull_forward' | 'needed_for_minimum' | 'short' | 'not_worth' | 'ok' | 'no_rules';
type Pull = { item_id: string; sku: string | null; name: string; qty: number; value: number; days_until: number; carry: number };
type Vendor = {
  vendor_id: string; vendor: string; status: Status; sentence: string;
  rules: { min_order_value: number | null; free_delivery_over: number | null; delivery_fee: number | null };
  drafts: { count: number; total: number; numbers: string[] }; planned: { items: number; value: number };
  combined: number; orders: number; target: number | null; gap: number;
  combine_saving: number; pull_saving: number; carry_cost: number; net_saving: number; pull_value: number; pull_items: Pull[];
};
type View = { currency: string; vendors: Vendor[]; actions: number; net_saving_total: number; no_rules_count: number };

const LABEL: Record<Status, { text: string; color: string }> = {
  combine: { text: 'Combine orders', color: 'var(--ok)' },
  pull_forward: { text: 'Add items to save', color: 'var(--ok)' },
  needed_for_minimum: { text: 'Below minimum', color: 'var(--warn)' },
  short: { text: 'Cannot reach minimum', color: 'var(--bad)' },
  not_worth: { text: 'Not worth it', color: 'var(--muted)' },
  ok: { text: 'Fine', color: 'var(--muted)' },
  no_rules: { text: 'No rules set', color: 'var(--muted)' }
};

const toNum = (s: string) => (s.trim() === '' ? null : Number(s));

export default function OrderCombiner() {
  const [v, setV] = useState<View | null>(null);
  const [edit, setEdit] = useState<string | null>(null);
  const [form, setForm] = useState({ min: '', free: '', fee: '' });
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => {
    rpc<View>('procure', 'order_combiner').then(setV).catch(() => setV(null));
  }, []);
  useEffect(load, [load]);
  if (!v || v.vendors.length === 0) return null;

  const open = (x: Vendor) => {
    setEdit(x.vendor_id);
    setForm({ min: x.rules.min_order_value?.toString() ?? '', free: x.rules.free_delivery_over?.toString() ?? '', fee: x.rules.delivery_fee?.toString() ?? '' });
  };
  const save = async (x: Vendor) => {
    const [mn, fr, fe] = [toNum(form.min), toNum(form.free), toNum(form.fee)];
    if ([mn, fr, fe].some((n) => n !== null && (!Number.isFinite(n) || n < 0))) { toast.error('Enter amounts of zero or more'); return; }
    setBusy(true);
    try {
      setV(await rpc<View>('procure', 'save_order_rules', { p_vendor: x.vendor_id, p_min: mn, p_free: fr, p_fee: fe }));
      setEdit(null);
      toast.success('Delivery rules saved');
    } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
    finally { setBusy(false); }
  };

  const m = (n: number) => money(n, v.currency, 2);
  const shown = v.vendors.filter((x) => x.status !== 'ok');
  const fine = v.vendors.length - shown.length;
  return (
    <div id="order-combiner">
      <Card title={<><NewTag />Order combiner</>} aside={<span className="muted small">
        {v.actions > 0 ? `${v.actions} supplier${v.actions === 1 ? '' : 's'} to look at` : 'Nothing to combine'}
        {v.net_saving_total > 0 ? ` · saves about ${m(v.net_saving_total)}` : ''}
      </span>}>
        <p className="muted" style={{ marginTop: 0 }}>
          Your draft orders and reorder suggestions put together per supplier, against their minimum order and free-delivery level.
          Items due within 30 days that could join an order are shown with the delivery you would save against the cost of holding them earlier
          ({v.currency}, stock held at the company rate). Set each supplier’s rules with “Delivery rules”.
        </p>
        <div className="table-wrap"><table>
          <thead><tr><th>Supplier</th><th>Open orders</th><th>Rules</th><th>What to do</th><th /></tr></thead>
          <tbody>{shown.map((x) => (
            <tr key={x.vendor_id}>
              <td><b>{x.vendor}</b>
                <div className="small"><b style={{ color: LABEL[x.status].color }}>{LABEL[x.status].text}</b></div></td>
              <td className="small">{m(x.combined)}
                <div className="muted">
                  {x.drafts.count > 0 ? `${x.drafts.count} draft${x.drafts.count === 1 ? '' : 's'} (${x.drafts.numbers.slice(0, 3).join(', ')})` : ''}
                  {x.drafts.count > 0 && x.planned.items > 0 ? ' + ' : ''}
                  {x.planned.items > 0 ? `${x.planned.items} item${x.planned.items === 1 ? '' : 's'} to reorder` : ''}
                </div></td>
              <td className="small">
                {x.rules.min_order_value != null && <div>Minimum {m(x.rules.min_order_value)}</div>}
                {x.rules.free_delivery_over != null && <div>Free over {m(x.rules.free_delivery_over)}</div>}
                {x.rules.delivery_fee != null && <div className="muted">Delivery {m(x.rules.delivery_fee)}</div>}
                {x.rules.min_order_value == null && x.rules.free_delivery_over == null && x.rules.delivery_fee == null && <span className="muted">Not set</span>}
              </td>
              <td className="small">
                {x.status !== 'no_rules' && <div>{x.sentence}</div>}
                {x.pull_items.length > 0 && (
                  <ul style={{ margin: '4px 0 0', paddingLeft: 16 }}>
                    {x.pull_items.map((p) => (
                      <li key={p.item_id}>{p.name}{p.sku ? ` (${p.sku})` : ''}: {p.qty} for {m(p.value)}, needed in {Math.round(p.days_until)} days, carry {m(p.carry)}</li>
                    ))}
                  </ul>
                )}
                {x.net_saving > 0 && <div style={{ color: 'var(--ok)' }}><b>Net saving {m(x.net_saving)}</b></div>}
              </td>
              <td><button type="button" className="button small ghost" onClick={() => (edit === x.vendor_id ? setEdit(null) : open(x))}>Delivery rules</button></td>
            </tr>
          ))}
          {shown.map((x) => edit === x.vendor_id && (
            <tr key={`${x.vendor_id}-edit`}><td colSpan={5}>
              <form onSubmit={(e) => { e.preventDefault(); save(x); }} style={{ display: 'flex', gap: 12, flexWrap: 'wrap', alignItems: 'flex-end' }}>
                <strong>{x.vendor}</strong>
                <label className="small">Minimum order<input type="number" min="0" step="0.01" value={form.min} onChange={(e) => setForm({ ...form, min: e.target.value })} /></label>
                <label className="small">Free delivery over<input type="number" min="0" step="0.01" value={form.free} onChange={(e) => setForm({ ...form, free: e.target.value })} /></label>
                <label className="small">Delivery fee below that<input type="number" min="0" step="0.01" value={form.fee} onChange={(e) => setForm({ ...form, fee: e.target.value })} /></label>
                <button type="submit" className="primary small" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
                <button type="button" className="ghost small" onClick={() => setEdit(null)}>Cancel</button>
              </form>
            </td></tr>
          ))}</tbody>
        </table></div>
        {fine > 0 && <p className="muted small" style={{ marginBottom: 0 }}>{fine} other supplier{fine === 1 ? '' : 's'} already meet{fine === 1 ? 's' : ''} their rules.</p>}
      </Card>
    </div>
  );
}
