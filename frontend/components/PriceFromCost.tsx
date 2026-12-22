import { useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { plural } from '@/lib/format';
import { PRICE_ROUNDS, PRICE_ROUND_LABEL, PriceBasis, PriceRound, StockControls, priceFromCost } from '@/lib/stockControls';
import useSubmit from '@/lib/useSubmit';

export type PriceRule = { basis: PriceBasis; rate: string; round: PriceRound };
export const ruleFrom = (c: StockControls | null): PriceRule => ({ basis: c?.price_basis || 'markup', rate: String(c?.price_rate ?? 30), round: c?.price_round || 'none' });

export function PriceRuleInputs({ rule, onChange }: { rule: PriceRule; onChange: (rule: PriceRule) => void }) {
  return (
    <>
      <label>Work out from
        <select value={rule.basis} onChange={(e) => onChange({ ...rule, basis: e.target.value as PriceBasis })}>
          <option value="markup">Markup on cost</option>
          <option value="margin">Margin on price</option>
        </select>
      </label>
      <label>Rate (%)<input type="number" required min="0" max={rule.basis === 'margin' ? 99.99 : 10000} step="0.01" value={rule.rate} onChange={(e) => onChange({ ...rule, rate: e.target.value })} /></label>
      <label>Rounding
        <select value={rule.round} onChange={(e) => onChange({ ...rule, round: e.target.value as PriceRound })}>
          {PRICE_ROUNDS.map((key) => <option key={key} value={key}>{PRICE_ROUND_LABEL[key]}</option>)}
        </select>
      </label>
    </>
  );
}

// Beside the selling price on an item: one press fills in the company's usual markup or margin
export function PriceSuggestion({ cost, controls, onUse }: { cost: number; controls: StockControls | null; onUse: (price: string) => void }) {
  if (!controls) return null;
  const price = priceFromCost(cost, controls.price_basis, Number(controls.price_rate), controls.price_round);
  if (price === null) return null;
  return (
    <button type="button" className="link small" onClick={() => onUse(price.toFixed(2))}>
      Use {money(price)} ({Number(controls.price_rate)}% {controls.price_basis})
    </button>
  );
}

type Row = { id: string; name: string; sku: string; cost: number; price: number | null; new_price: number | null };

// Prices for the chosen items: see every new price first, then apply
export default function PriceItems({ ids, controls, onClose, onDone }: { ids: string[]; controls: StockControls | null; onClose: () => void; onDone: () => Promise<void> | void }) {
  const [rule, setRule] = useState<PriceRule>(ruleFrom(controls));
  const [preview, setPreview] = useState<{ key: string; rows: Row[] } | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const params = { p_items: ids, p_basis: rule.basis, p_rate: Number(rule.rate), p_round: rule.round };
  const key = JSON.stringify(params);
  // Only prices worked out for exactly these settings can be shown or applied
  const rows = rule.rate !== '' && preview?.key === key ? preview.rows : null;

  useEffect(() => {
    let live = true;
    if (rule.rate === '') return;
    const wait = setTimeout(() => {
      rpc<Row[]>('inventory', 'price_preview', JSON.parse(key))
        .then((got) => { if (live) { setPreview({ key, rows: got }); setError(''); } })
        .catch((err) => { if (live) { setPreview(null); setError(err.message); } });
    }, 300);
    return () => { live = false; clearTimeout(wait); };
  }, [key]);

  const changing = (rows || []).filter((row) => row.new_price !== null && Number(row.new_price) !== Number(row.price));
  const noCost = (rows || []).filter((row) => row.new_price === null).length;
  const apply = () => run(async () => {
    try {
      const result = await rpc<{ changed: number }>('inventory', 'set_prices_from_cost', params);
      toast.success('Prices changed', { detail: plural(result.changed, 'item') });
      await onDone();
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <Modal wide title="Set prices from cost" onClose={onClose}>
      <p className="muted">New prices use each item's average cost today. They don't change again when the cost does.</p>
      <div className="form-grid"><PriceRuleInputs rule={rule} onChange={setRule} /></div>
      <ErrorNotice message={error} />
      {rows && (
        <div className="table-wrap" style={{ maxHeight: 340, overflow: 'auto', marginTop: 12 }}>
          <table>
            <thead><tr><th>Item</th><th className="num">Cost</th><th className="num">Price now</th><th className="num">New price</th></tr></thead>
            <tbody>
              {rows.map((row) => (
                <tr key={row.id}>
                  <td className="wrap">{row.name}<span className="muted small"> · {row.sku}</span></td>
                  <td className="num">{Number(row.cost) ? money(row.cost) : '—'}</td>
                  <td className="num">{row.price === null ? '—' : money(row.price)}</td>
                  <td className="num">{row.new_price === null ? <span className="muted">No cost yet</span> : <strong>{money(row.new_price)}</strong>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {noCost > 0 && <p className="muted">{plural(noCost, 'item')} with no cost {noCost === 1 ? 'keeps its' : 'keep their'} price.</p>}
      <div className="form-actions">
        <button type="button" className="primary" disabled={busy || changing.length === 0 || Boolean(error)} aria-busy={busy || undefined} onClick={apply}>
          {busy ? 'Saving…' : changing.length ? `Change ${plural(changing.length, 'price')}` : rule.rate === '' ? 'Enter a rate' : rows || error ? 'Nothing to change' : 'Working out prices…'}</button>
        <button type="button" onClick={onClose}>Cancel</button>
      </div>
    </Modal>
  );
}
