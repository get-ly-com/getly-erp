import Head from 'next/head';
import { useRouter } from 'next/router';
import { ReactNode, useCallback, useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import styles from '@/styles/core.module.css';

// Shared shell for the no-sign-in pages (member banking, policyholder, quotes, permit applications, tenders).
// The link's token is the key; every call goes to a public accounting function.

// Anonymous visitors can't use the accounting schema, so every function these pages call has a wrapper
// with the same name in public (8632, 8633).
export const publicRpc = async <T = any>(name: string, args: Record<string, unknown>): Promise<T> => {
  const { data, error } = await getSupabase().rpc(name, args);
  if (error) throw new Error(error.message || 'That didn’t work. Please try again.');
  return data as T;
};

export function usePublicData<T = any>(name: string) {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState('');
  const reload = useCallback(async () => {
    if (!token) return;
    try { setData(await publicRpc<T>(name, { p_token: token })); setError(''); } catch (err: any) { setError(err.message); }
  }, [name, token]);
  useEffect(() => { reload(); }, [reload]);
  return { token, data, error, reload };
}

export function PublicShell({ title, error, loading, children }: { title: string; error?: string; loading?: boolean; children?: ReactNode }) {
  return (
    <main className={styles.portal}>
      <Head><title>{title}</title><meta name="robots" content="noindex" /></Head>
      {loading && !error && <p className="muted">Loading…</p>}
      {error && loading && <div className="card"><h1>This page isn’t available</h1><p className="muted">{error}</p></div>}
      {!loading && children}
    </main>
  );
}

export const fmtMoney = (value: number | string | null | undefined, currency: string) => {
  try { return new Intl.NumberFormat(undefined, { style: 'currency', currency }).format(Number(value || 0)); }
  catch { return `${currency} ${Number(value || 0).toFixed(2)}`; }
};

export const fmtDate = (value: string | null | undefined) => (value ? new Date(value.length === 10 ? `${value}T00:00:00` : value).toLocaleDateString(undefined, { dateStyle: 'medium' }) : '—');
