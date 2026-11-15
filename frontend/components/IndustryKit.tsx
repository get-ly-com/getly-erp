import { ReactNode, useCallback, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { parseCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Small helpers shared by the banking, insurance and public sector pages.

// Loads one accounting function and keeps the result; reload() after a change.
export function useAccountingData<T = any>(name: string, params: Record<string, unknown> = {}) {
  const key = JSON.stringify(params);
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState('');
  const reload = useCallback(async () => {
    try { setData(await rpc<T>('accounting', name, JSON.parse(key))); setError(''); } catch (err: any) { setError(err.message); }
  }, [name, key]);
  useEffect(() => { reload(); }, [reload]);
  return { data, error, reload };
}

// Runs a change, shows the outcome, then reloads. Returns the result (or undefined when it failed).
export function useAction(reload: () => Promise<void>) {
  const { busy, run } = useSubmit();
  const act = (fn: () => Promise<any>, done: string, failed = 'That didn’t work') => run(async () => {
    try { const result = await fn(); toast.success(done); await reload(); return result; }
    catch (err: any) { toast.error(failed, { detail: err.message }); return undefined; }
  });
  return { busy, act };
}

// A CSV file read into objects keyed by the lower-case header (spaces become underscores)
export const readCsvFile = (file: File): Promise<Record<string, string>[]> => file.text().then((text) => {
  const [head, ...rows] = parseCsv(text);
  if (!head) return [];
  const keys = head.map((h) => h.trim().toLowerCase().replace(/\s+/g, '_'));
  return rows.map((r) => Object.fromEntries(keys.map((k, i) => [k, (r[i] ?? '').trim()])));
});

export function CsvButton({ label, onRows, disabled }: { label: string; onRows: (rows: Record<string, string>[]) => void; disabled?: boolean }) {
  return (
    <label className={`button${disabled ? ' disabled' : ''}`} style={{ cursor: disabled ? 'default' : 'pointer' }}>
      {label}
      <input type="file" accept=".csv,text/csv" hidden disabled={disabled}
        onChange={async (e) => { const f = e.target.files?.[0]; e.target.value = ''; if (f) onRows(await readCsvFile(f)); }} />
    </label>
  );
}

export function Stat({ label, value, line }: { label: string; value: ReactNode; line?: ReactNode }) {
  return <div className="card"><span className="muted small">{label}</span><strong>{value}</strong>{line && <span className="muted small">{line}</span>}</div>;
}

export function Tabs<T extends string>({ value, options, onChange }: { value: T; options: [T, string][]; onChange: (v: any) => void }) {
  return (
    <div className="row" role="tablist" style={{ flexWrap: 'wrap', gap: 8 }}>
      {options.map(([k, label]) => (
        <button key={k} role="tab" aria-selected={value === k} className={value === k ? 'primary' : ''} onClick={() => onChange(k)}>{label}</button>
      ))}
    </div>
  );
}

export const pct = (v: number | string | null | undefined) => (v === null || v === undefined || v === '' ? '—' : `${Number(v).toLocaleString(undefined, { maximumFractionDigits: 2 })}%`);

export const publicLink = (path: string) => (typeof window === 'undefined' ? path : `${window.location.origin}${path}`);

export const copyText = async (text: string) => {
  try { await navigator.clipboard.writeText(text); toast.success('Link copied'); } catch { window.prompt('Copy this link', text); }
};
