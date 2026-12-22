import { useCallback, useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import type { RestoreMode, StoreConfig, StoreKind } from '@/lib/backups/types';

export type Settings = { prefix: string; include_data: boolean; include_files: boolean; frequency: string; run_time: string; weekday: number; month_day: number;
  timezone: string; keep_count: number; next_run_at: string | null; has_password: boolean };
export type Place = { id: string; kind: StoreKind; name: string; config: StoreConfig; secret_hint: string | null; enabled: boolean; last_ok: boolean | null; last_error: string | null; last_used_at: string | null };
export type Copy = { kind: StoreKind; name: string; status: 'stored' | 'sent' | 'failed' | 'removed'; error: string | null };
export type Run = { id: string; reason: string; status: 'queued' | 'working' | 'done' | 'partial' | 'failed'; file_name: string; bytes: number | null; encrypted: boolean;
  table_count: number | null; row_count: number | null; file_count: number | null; files_left_out: number | null; warnings: string[] | null; error: string | null;
  requested_email: string | null; taken_at: string | null; created_at: string; finished_at: string | null; copies: Copy[]; readable: boolean };
export type RestoreResult = { added?: number; changed?: number; removed?: number; left_out?: number; links_cleared?: number; clashed?: number };
export type Restore = { id: string; file_name: string; mode: RestoreMode; status: 'checking' | 'ready' | 'applying' | 'undoing' | 'done' | 'failed' | 'cancelled' | 'undone';
  taken_at: string | null; result: RestoreResult | null; error: string | null; files_restored: number | null; requested_email: string | null; created_at: string; finished_at: string | null; can_undo: boolean };
export type Overview = { role: string; company: string; settings: Settings | null; destinations: Place[]; runs: Run[]; restores: Restore[] };

export const call = <T = any>(name: string, args: Record<string, unknown> = {}) => rpc<T>('core', `backup_${name}`, args).catch((e: any): never => {
  throw /failed to fetch|networkerror|load failed/i.test(e?.message || '') ? new Error('ErpJoy couldn’t be reached. Check your connection and try again.') : e;
});

export const OPEN_RESTORE = ['checking', 'ready', 'applying', 'undoing'];
const moving = (d: Overview) => d.runs.some((r) => r.status === 'queued' || r.status === 'working') || d.restores.some((r) => ['checking', 'applying', 'undoing'].includes(r.status));

// Everything the Backups screens show. Looks again every 5 seconds while something is running.
export function useOverview(allowed: boolean) {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(() => call<Overview>('overview').then((d) => { setData(d); setError(''); }).catch((e) => setError(e.message || 'Try again in a moment.')), []);
  useEffect(() => { if (allowed) load(); }, [allowed, load]);
  const running = !!data && moving(data);
  useEffect(() => {
    if (!running) return;
    const timer = setInterval(load, 5000);
    return () => clearInterval(timer);
  }, [running, load]);
  return { data, error, load };
}

export const when = (value: string | null | undefined) => (value ? new Date(value).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : 'never');
export const many = (n: number | null | undefined, one: string, more = `${one}s`) => `${Number(n || 0).toLocaleString()} ${Number(n) === 1 ? one : more}`;

const answer = async (r: Response) => { const body = await r.json().catch(() => null); throw new Error(body?.error || 'That didn’t work. Try again.'); };

// One-use passes: the database checks the person, the server route does the work
export async function askServer<T>(route: 'test' | 'look', kind: 'test' | 'look', id: string, more: Record<string, unknown> = {}): Promise<T> {
  const pass = await call<string>('pass', { p_kind: kind, p_id: id });
  const r = await fetch(`/api/backups/${route}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ pass, ...more }) });
  return r.ok ? r.json() : answer(r);
}

export async function downloadBackup(run: Pick<Run, 'id' | 'file_name'>) {
  const pass = await call<string>('pass', { p_kind: 'download', p_id: run.id });
  const r = await fetch('/api/backups/download', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ pass }) });
  if (!r.ok) return answer(r);
  const url = URL.createObjectURL(await r.blob());
  const a = document.createElement('a');
  a.href = url;
  a.download = run.file_name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 60000);
}
