import { useState } from 'react';
import { amount } from '@/components/ShopNav';
import { TipSettings, tipChoices } from '@/lib/tips';

export type TipValue = { amount: number; method: 'cash' | 'card'; percent: number | null };
export const NO_TIP: TipValue = { amount: 0, method: 'card', percent: null };

type Props = {
  settings: TipSettings;
  base: number;
  currency: string;
  value: TipValue;
  onChange: (tip: TipValue) => void;
  // When set, the tip is paid the same way as the bill and the cash/card choice is hidden
  fixedMethod?: 'cash' | 'card';
};

// Big buttons the customer can tap: each preset %, Custom, No tip
export default function TipPicker({ settings, base, currency, value, onChange, fixedMethod }: Props) {
  const [custom, setCustom] = useState(value.percent === null && value.amount > 0);
  const method = fixedMethod || value.method;
  const choices = tipChoices(base, settings.presets);
  const pick = (next: Partial<TipValue>) => onChange({ ...value, method, ...next });

  return (
    <fieldset style={{ border: 0, padding: 0, margin: '12px 0 0' }}>
      <legend style={{ fontWeight: 600, marginBottom: 6 }}>Add a tip?</legend>
      <div role="radiogroup" aria-label="Tip" style={{ display: 'grid', gridTemplateColumns: `repeat(${choices.length + 2}, minmax(0, 1fr))`, gap: 6 }}>
        {choices.map((c) => {
          const on = !custom && value.percent === c.percent;
          return (
            <button key={c.percent} type="button" role="radio" aria-checked={on} className={on ? 'primary always' : 'always'}
              style={{ minHeight: 56, display: 'flex', flexDirection: 'column', alignItems: 'center', justifyContent: 'center' }}
              onClick={() => { setCustom(false); pick({ percent: c.percent, amount: c.amount }); }}>
              <strong>{c.percent}%</strong>
              <small>{amount(c.amount, currency)}</small>
            </button>
          );
        })}
        <button type="button" role="radio" aria-checked={custom} className={custom ? 'primary always' : 'always'} style={{ minHeight: 56 }}
          onClick={() => { setCustom(true); pick({ percent: null }); }}>Custom</button>
        <button type="button" role="radio" aria-checked={!custom && value.amount === 0} className={!custom && value.amount === 0 ? 'primary always' : 'always'} style={{ minHeight: 56 }}
          onClick={() => { setCustom(false); pick({ percent: null, amount: 0 }); }}>No tip</button>
      </div>
      {(custom || !fixedMethod) && (
        <div className="form-grid" style={{ marginTop: 8 }}>
          {custom && (
            <label>Tip amount
              <input type="number" step="0.01" min={0} autoFocus value={value.amount || ''} placeholder="0.00"
                onChange={(e) => pick({ percent: null, amount: Math.max(0, Number(e.target.value) || 0) })} />
            </label>
          )}
          {!fixedMethod && (
            <label>Tip paid by
              <select value={method} onChange={(e) => pick({ method: e.target.value as 'cash' | 'card' })}>
                <option value="card">Card</option><option value="cash">Cash</option>
              </select>
            </label>
          )}
        </div>
      )}
      <p className="muted small" style={{ marginTop: 6 }}>Tips are kept for your team and are not counted as sales.</p>
    </fieldset>
  );
}
