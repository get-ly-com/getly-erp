import { KeyboardEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import UiStat from '@/components/ui/Stat';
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
    <label className={`button${disabled ? ' disabled' : ''}`} style={{ cursor: disabled ? 'default' : 'pointer', minHeight: 44 }}>
      {label}
      {/* Visually hidden, not display:none, so keyboard users can Tab to it and press Space to choose a file. */}
      <input type="file" accept=".csv,text/csv" className="sr-only" disabled={disabled} aria-label={label}
        onChange={async (e) => { const f = e.target.files?.[0]; e.target.value = ''; if (f) onRows(await readCsvFile(f)); }} />
    </label>
  );
}

export function Stat({ label, value, line }: { label: string; value: ReactNode; line?: ReactNode }) {
  return <UiStat label={label} value={value} note={line} />;
}

// Arrow keys, Home and End move between tabs; only the chosen tab is in the Tab order.
const tabKeys = (keys: string[], value: string, onChange: (v: any) => void) => (event: KeyboardEvent<HTMLDivElement>) => {
  const at = Math.max(0, keys.indexOf(value));
  const next = event.key === 'ArrowRight' || event.key === 'ArrowDown' ? (at + 1) % keys.length
    : event.key === 'ArrowLeft' || event.key === 'ArrowUp' ? (at - 1 + keys.length) % keys.length
    : event.key === 'Home' ? 0 : event.key === 'End' ? keys.length - 1 : -1;
  if (next < 0) return;
  event.preventDefault();
  onChange(keys[next]);
  event.currentTarget.querySelectorAll<HTMLButtonElement>('[role="tab"]')[next]?.focus();
};

export function Tabs<T extends string>({ value, options, onChange }: { value: T; options: [T, string][]; onChange: (v: any) => void }) {
  return (
    <div className="row" role="tablist" aria-label="Sections" style={{ flexWrap: 'wrap', gap: 8 }} onKeyDown={tabKeys(options.map(([k]) => k), value, onChange)}>
      {options.map(([k, label]) => (
        <button key={k} type="button" role="tab" aria-selected={value === k} tabIndex={value === k ? 0 : -1} className={value === k ? 'primary' : ''} onClick={() => onChange(k)}>{label}</button>
      ))}
    </div>
  );
}

export const pct = (v: number | string | null | undefined) => (v === null || v === undefined || v === '' ? '—' : `${Number(v).toLocaleString(undefined, { maximumFractionDigits: 2 })}%`);

export const publicLink = (path: string) => (typeof window === 'undefined' ? path : `${window.location.origin}${path}`);

export const copyText = async (text: string) => {
  try { await navigator.clipboard.writeText(text); toast.success('Link copied'); } catch { window.prompt('Copy this link', text); }
};
