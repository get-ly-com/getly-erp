import { ReactNode, useCallback, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { tabKeys } from '@/components/SectorKit';
import { rpc } from '@/lib/db';

// Small shared pieces for the industry tool pages (hotel chain, media, telecom).

export function useRpc<T = any>(schema: string, name: string, params: Record<string, unknown> = {}, deps: unknown[] = []) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState('');
  const reload = useCallback(async () => {
    try {
      setData(await rpc<T>(schema, name, params));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, deps); // eslint-disable-line react-hooks/exhaustive-deps
  useEffect(() => { reload(); }, [reload]);
  return { data, error, reload };
}

// Runs a database function, shows a toast, and returns the result (undefined on failure)
export async function act<T = any>(schema: string, name: string, params: Record<string, unknown>, done?: string): Promise<T | undefined> {
  try {
    const result = await rpc<T>(schema, name, params);
    if (done) toast.success(done);
    return result;
  } catch (err: any) {
    toast.error(err.message);
    return undefined;
  }
}

export function Tabs({ tabs, value, onChange, label }: { tabs: [string, string][]; value: string; onChange: (k: any) => void; label: string }) {
  return (
    <div className="tabs" role="tablist" aria-label={label} onKeyDown={tabKeys(tabs.map(([k]) => k), value, onChange)}>
      {tabs.map(([key, text]) => (
        <button key={key} type="button" role="tab" aria-selected={value === key} tabIndex={value === key ? 0 : -1} className={value === key ? 'active' : ''} onClick={() => onChange(key)}>{text}</button>
      ))}
    </div>
  );
}

export type Column = { label: string; render: (row: any) => ReactNode; right?: boolean };

export function Table({ columns, rows, empty }: { columns: Column[]; rows: any[]; empty: string }) {
  if (!rows || rows.length === 0) return <div className="card"><p className="muted">{empty}</p></div>;
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr>{columns.map((c) => <th key={c.label} style={c.right ? { textAlign: 'right' } : undefined}>{c.label}</th>)}</tr></thead>
        <tbody>
          {rows.map((row, i) => (
            <tr key={row.id || i}>{columns.map((c) => <td key={c.label} style={c.right ? { textAlign: 'right' } : undefined}>{c.render(row)}</td>)}</tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

export function Field({ label, children }: { label: string; children: ReactNode }) {
  return <label>{label}{children}</label>;
}

// Copies text and says so
export async function copyText(text: string, what = 'Link') {
  try {
    await navigator.clipboard.writeText(text);
    toast.success(`${what} copied`);
  } catch {
    window.prompt(`Copy this ${what.toLowerCase()}`, text);
  }
}

export const origin = () => (typeof window === 'undefined' ? '' : window.location.origin);
