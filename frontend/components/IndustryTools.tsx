import { ReactNode, useCallback, useEffect, useState } from 'react';
import { tabKeyDown, tabProps } from '@/components/tabKeys';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import EmptyState from '@/components/EmptyState';
import { NoMatch, RowSearch, kitTable, useRowSearch } from '@/components/KitTableSearch';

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

export function Tabs({ tabs, value, onChange, label, panelId }: { tabs: [string, string][]; value: string; onChange: (k: any) => void; label: string; panelId?: string }) {
  return (
    <div className="tabs" role="tablist" aria-label={label} onKeyDown={tabKeyDown(tabs.map(([k]) => k), value, onChange)}>
      {tabs.map(([key, text]) => (
        <button key={key} {...tabProps(key, value === key, panelId)} className={value === key ? 'active' : ''} onClick={() => onChange(key)}>{text}</button>
      ))}
    </div>
  );
}

export type Column = { label: string; render: (row: any) => ReactNode; right?: boolean; hidePhone?: boolean };

export function Table({ columns, rows, empty, emptyAction, search }: {
  columns: Column[]; rows: any[]; empty: string; search?: string;
  emptyAction?: { label: string; onClick?: () => void; href?: string };
}) {
  const { q, setQ, shown } = useRowSearch(rows, !!search);
  if (!rows || rows.length === 0) {
    return emptyAction
      ? <div className="card"><EmptyState compact title={empty} action={emptyAction} /></div>
      : <div className="card"><p className="muted">{empty}</p></div>;
  }
  const hide = (c: Column) => (c.hidePhone ? kitTable.hidePhone : undefined);
  return (
    <div className="card table-wrap">
      {search && <RowSearch label={search} q={q} setQ={setQ} shown={shown.length} total={rows.length} />}
      {shown.length === 0 ? <NoMatch onClear={() => setQ('')} /> : (
      <table className={kitTable.table}>
        <thead><tr>{columns.map((c) => <th key={c.label} scope="col" className={hide(c)} style={c.right ? { textAlign: 'right' } : undefined}>{c.label}</th>)}</tr></thead>
        <tbody>
          {shown.map((row, i) => (
            <tr key={row.id || i}>{columns.map((c) => <td key={c.label} className={hide(c)} style={c.right ? { textAlign: 'right' } : undefined}>{c.render(row)}</td>)}</tr>
          ))}
        </tbody>
      </table>
      )}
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
