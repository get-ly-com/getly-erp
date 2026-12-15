import { useCallback, useEffect, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

// Shared bits for the quality records screens (8330): problems, fixes, audits, costs, supplier scores.
export type QmOverview = {
  ncrs: any[]; capas: any[]; audits: any[]; costs: any[]; suppliers: any[];
  cost_totals: { prevention: number; appraisal: number; internal_failure: number; external_failure: number };
};

export const SOURCE: Record<string, string> = {
  production: 'Our production', supplier: 'A supplier', customer: 'A customer complaint', audit: 'An audit', internal: 'Other in-house'
};
export const SEVERITY: Record<string, string> = { minor: 'Minor', major: 'Major', critical: 'Critical' };
export const DISPOSITION: Record<string, string> = {
  pending: 'Not decided yet', use_as_is: 'Use as it is', rework: 'Rework', scrap: 'Scrap', return_to_supplier: 'Send back to supplier'
};
export const NCR_STATUS: Record<string, string> = { open: 'Open', investigating: 'Looking into it', closed: 'Closed' };
export const CAPA_STATUS: Record<string, string> = { open: 'Open', done: 'Done, not yet checked', verified: 'Checked' };
export const AUDIT_KIND: Record<string, string> = { internal: 'Internal', supplier: 'Supplier', customer: 'Customer', certification: 'Certification' };

export const money = (n: any) => Number(n || 0).toLocaleString(undefined, { maximumFractionDigits: 2 });
export const txt = (v: any) => (v == null ? '' : String(v));

export function useQualityOverview(days = 365) {
  const [data, setData] = useState<QmOverview | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    try {
      setData(await rpc<QmOverview>('mfg', 'qm_overview', { p_days: days }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [days]);
  useEffect(() => { load(); }, [load]);
  return { data, error, setError, load };
}

// Delete one record after asking. kind: ncr, capa, audit, cost.
export async function removeRecord(kind: string, id: string, label: string, onDone: () => Promise<void> | void) {
  if (!(await confirmDialog(`Delete ${label}? This cannot be undone.`))) return;
  await rpc('mfg', 'qm_delete', { p_kind: kind, p_id: id });
  toast.success('Deleted');
  await onDone();
}

export function Options({ map }: { map: Record<string, string> }) {
  return <>{Object.entries(map).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</>;
}
