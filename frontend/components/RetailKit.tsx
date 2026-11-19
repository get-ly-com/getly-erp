// Shared bits for the retail and trade pages: serials, landed costs, vans and commissions.
// Their rules live in the database, so pages call it straight through rpc().
import { useCallback, useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

export function useRpc<T = any>(schema: string, name: string, params: Record<string, unknown> = {}, skip = false) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState('');
  const key = JSON.stringify(params);
  const load = useCallback(async () => {
    if (skip) return;
    try {
      setData(await rpc<T>(schema, name, params));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [schema, name, key, skip]);
  useEffect(() => {
    load();
  }, [load]);
  return { data, error, reload: load };
}

export const inv = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('inventory', name, params);
export const hr = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('hr', name, params);

export const isoDate = (d: Date) => {
  const local = new Date(d.getTime() - d.getTimezoneOffset() * 60000);
  return local.toISOString().slice(0, 10);
};
