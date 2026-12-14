import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { confirmDialog } from '@/components/ConfirmDialog';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Prices by customer group on the Pricing page (migration 5400, analytics.segment_price_advice): the same advice
// as Suggested prices, split by customer group from how each group answered earlier price changes. With your own
// customer groups, a price is applied into that group's price book; an automatic split (by size or how often
// they buy) can first be turned into a customer group. Hides until 5400 is applied or for people who cannot open it.

type Basis = 'groups' | 'size' | 'frequency';
type Seg = { key: string; name: string; group_id: string | null; customers: number; sales_year: number };
type Row = { seg_key: string; seg_name: string; group_id: string | null; qty_year: number; elasticity: number | null;
  response: 'held' | 'sensitive' | 'unknown'; price: number; change_pct: number; gain_year: number; why: string };
type Item = { id: string; name: string; sku: string | null; list: number; one_price: number | null; rows: Row[]; gain_year: number; gain_one_price: number };
type Result = { currency: string; basis: Basis; has_groups: boolean; can_apply: boolean; segments: Seg[]; items: Item[];
  gain_year: number; gain_one_price: number; assumptions: string[]; note: string };

const BASIS: Record<Basis, string> = { groups: 'Your customer groups', size: 'Top customers against the rest', frequency: 'Regulars against occasional buyers' };
const RESPONSE: Record<Row['response'], string> = { held: 'Kept buying', sensitive: 'Cut back', unknown: 'No history' };

export default function SegmentPrices({ canApply }: { canApply: boolean }) {
  const [data, setData] = useState<Result | null>(null);
  const [hidden, setHidden] = useState(false);
  const [basis, setBasis] = useState<Basis | null>(null);
  const [busy, setBusy] = useState('');
  const [error, setError] = useState('');

  const load = useCallback(async (b: Basis | null) => {
    try {
      setData(await rpc<Result>('analytics', 'segment_price_advice', { p_basis: b }));
      setError('');
    } catch (err: any) {
      if (b === null) setHidden(true); else setError(err.message);
    }
  }, []);
  useEffect(() => { load(basis); }, [basis, load]);

  if (hidden || !data) return null;
  const cur = (v: number | null | undefined) => money(v ?? 0, data.currency, 2);
  const choices: Basis[] = data.has_groups ? ['groups', 'size', 'frequency'] : ['size', 'frequency'];

  const apply = async (it: Item, r: Row) => {
    if (!r.group_id) return;
    const ok = await confirmDialog(`Put ${it.name} at ${cur(r.price)} in the ${r.seg_name} price book? Their quotes and orders will use it, and the change is logged for Check back.`);
    if (!ok) return;
    setBusy(`${it.id}:${r.seg_key}`);
    try {
      await rpc('analytics', 'segment_price_apply', { p_group: r.group_id, p_item: it.id, p_price: r.price, p_reason: 'Prices by customer group' });
      toast.success('Group price saved');
      await load(basis);
    } catch (err: any) { toast.error('The price wasn’t saved', { detail: err.message }); }
    setBusy('');
  };

  const makeGroup = async (s: Seg) => {
    const ok = await confirmDialog(`Create a customer group "${s.name}" from these ${s.customers} customers? Customers already in another group stay where they are.`);
    if (!ok) return;
    setBusy(`group:${s.key}`);
    try {
      const r = await rpc<{ added: number; skipped: number }>('analytics', 'segment_group_create', { p_basis: data.basis, p_seg_key: s.key, p_name: s.name });
      toast.success(`Group created with ${r.added} customer(s)${r.skipped ? `; ${r.skipped} were already in a group` : ''}`);
      setBasis('groups');
    } catch (err: any) { toast.error('The group wasn’t created', { detail: err.message }); }
    setBusy('');
  };

  const extra = data.gain_year - data.gain_one_price;
  return (
    <Card title="Prices by customer group" aside={data.items.length > 0 ? <strong>{cur(data.gain_year)} a year</strong> : undefined}>
      <p className="muted small" style={{ marginTop: 0 }}>
        Customers react to prices differently. Groups that kept buying after earlier rises can take the rise; groups that cut back are held.
        {data.items.length > 0 && extra > 0 && <> That is about <b>{cur(extra)}</b> a year more than one price for everyone ({cur(data.gain_one_price)}).</>}
      </p>
      <div className="form-grid no-print" style={{ alignItems: 'end' }}>
        <label>Split customers by
          <select value={data.basis} onChange={(e) => setBasis(e.target.value as Basis)}>
            {choices.map((c) => <option key={c} value={c}>{BASIS[c]}</option>)}
          </select>
        </label>
      </div>
      {error && <p className="small" role="alert">{error}</p>}

      <ul className="small" style={{ paddingLeft: 16 }}>
        {data.segments.map((s) => (
          <li key={s.key}>
            {s.name}: {s.customers} customer(s), {cur(s.sales_year)} in the last 12 months
            {canApply && !data.can_apply && (
              <> · <button type="button" className="link small" disabled={busy === `group:${s.key}`} onClick={() => makeGroup(s)}>Make this a customer group</button></>
            )}
          </li>
        ))}
      </ul>
      {!data.can_apply && data.items.length > 0 && (
        <p className="muted small">To apply group prices, make the split a customer group first; each group then gets its own price book.</p>
      )}

      {data.items.length === 0 ? (
        <p className="small">No item needs a different price for different groups right now.</p>
      ) : (
        <div style={{ overflowX: 'auto' }}>
          <table className="table">
            <thead><tr><th>Item</th><th>Group</th><th>Last time</th><th style={{ textAlign: 'right' }}>Price</th><th style={{ textAlign: 'right' }}>Extra a year</th><th>Why</th><th className="no-print" /></tr></thead>
            <tbody>
              {data.items.map((it) => it.rows.map((r, i) => (
                <tr key={`${it.id}:${r.seg_key}`}>
                  {i === 0 && (
                    <td rowSpan={it.rows.length}>
                      {it.name}{it.sku && <span className="muted small"> {it.sku}</span>}
                      <div className="muted small">List {cur(it.list)}{it.one_price !== null && <> · one price {cur(it.one_price)}</>}</div>
                    </td>
                  )}
                  <td>{r.seg_name}</td>
                  <td className="small">{RESPONSE[r.response]}</td>
                  <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}>
                    <b>{cur(r.price)}</b> {r.change_pct !== 0 ? <span className="muted small">+{r.change_pct}%</span> : <span className="muted small">hold</span>}
                  </td>
                  <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}>{cur(r.gain_year)}</td>
                  <td className="small">{r.why}</td>
                  <td className="no-print">
                    {canApply && data.can_apply && r.group_id && r.price !== it.list && (
                      <button type="button" className="small" disabled={busy === `${it.id}:${r.seg_key}`} onClick={() => apply(it, r)}>Apply</button>
                    )}
                  </td>
                </tr>
              )))}
            </tbody>
          </table>
        </div>
      )}
      <details>
        <summary className="small">How these are worked out</summary>
        <ol className="small">{data.assumptions.map((x) => <li key={x}>{x}</li>)}</ol>
        <p className="muted small">{data.note}</p>
      </details>
    </Card>
  );
}
