import { useCallback, useEffect, useState } from 'react';
import { rpc } from './db';

export type Person = { employee_id: string; name: string; job_title: string | null; department: string | null;
  pay_type: string | null; amount: number | null; annual: number | null; grade_id: string | null; grade_code: string | null;
  band_min: number | null; band_mid: number | null; band_max: number | null; compa: number | null; penetration: number | null };
export type Grade = { id: string; code: string; name: string | null; rank: number; min: number | null; mid: number | null; max: number | null; people: number };
export type Grant = { id: string; employee_id: string; person: string; kind: string; units: number; strike_price: number | null;
  grant_date: string; vesting_start: string; cliff_months: number; vesting_months: number; status: string; note: string | null;
  vested: number; value: number | null };
export type Plan = { id: string; name: string; kind: string; provider: string | null; cost_basis: string;
  employee_cost: number; employer_cost: number; is_active: boolean; enrolled: number };
export type CompData = { currency: string; can_edit: boolean; share_price: number | null; share_price_date: string | null;
  people: Person[]; grades: Grade[]; grants: Grant[]; plans: Plan[] };

export function useComp() {
  const [data, setData] = useState<CompData | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    try {
      setData(await rpc<CompData>('comp', 'overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);
  return { data, error, setError, load };
}

// Below 0.9 is under-paid for the grade, above 1.1 is over
export const compaLabel = (compa: number | null) =>
  compa === null ? '—' : `${compa.toFixed(2)}${compa < 0.9 ? ' · below band mid' : compa > 1.1 ? ' · above band mid' : ''}`;
