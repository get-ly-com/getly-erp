import { useCallback, useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// Stock rules for the company (inventory.control_settings, migration 8960)
export type StockControls = {
  adjust_approval: 'off' | 'all' | 'over'; adjust_limit: number; managers_too: boolean; approve_counts: boolean; sign_approvals: boolean;
  prefix_delivery: string; prefix_receipt: string; prefix_transfer: string; prefix_adjustment: string;
  auto_lots: boolean; lot_prefix: string; auto_serials: boolean; serial_prefix: string;
  delivery_email: boolean; delivery_note: string | null;
  price_basis: PriceBasis; price_rate: number; price_round: PriceRound; can_edit: boolean;
};
export type PriceBasis = 'markup' | 'margin';
export type PriceRound = 'none' | '0.05' | '1' | '0.99';

export const PRICE_ROUND_LABEL: Record<PriceRound, string> = {
  none: 'No rounding', '0.05': 'Up to the next 0.05', '1': 'Up to the next whole number', '0.99': 'Up to the next .99'
};

// Listed by hand: an object puts the key '1' first
export const PRICE_ROUNDS: PriceRound[] = ['none', '0.05', '1', '0.99'];

export function useStockControls() {
  const [controls, setControls] = useState<StockControls | null>(null);
  const [error, setError] = useState('');
  const reload = useCallback(async () => {
    try {
      setControls(await rpc<StockControls>('inventory', 'control_settings_get'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { reload(); }, [reload]);
  return { controls, error, reload };
}

// PREFIX-0042, the same way the database writes it
export const docRef = (prefix: string | undefined, number: number | string) => `${prefix ? `${prefix}-` : ''}${String(number).padStart(4, '0')}`;

// The same sum as inventory.price_from_cost, for showing a price while someone types. Rounding always goes up.
export const priceFromCost = (cost: number, basis: PriceBasis, rate: number, round: PriceRound): number | null => {
  if (!(cost > 0) || !(rate >= 0) || (basis === 'margin' && rate >= 100)) return null;
  const exact = basis === 'margin' ? cost / (1 - rate / 100) : cost * (1 + rate / 100);
  // The tiny factor undoes binary error (3.25 + 30% is 4.225, stored as 4.22499…), so halves go up as they do in the database
  const half = (n: number, places: number) => Math.round(n * places * (1 + 1e-12)) / places;
  if (round === 'none') return half(exact, 100);
  const x = half(exact, 10000);
  const up = (step: number) => Math.ceil(Math.round((x / step) * 10000) / 10000) * step;
  const price = round === '0.05' ? up(0.05) : round === '1' ? up(1) : Math.ceil(Math.round((x + 0.01) * 10000) / 10000) - 0.01;
  return half(price, 100);
};
