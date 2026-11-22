import { useState } from 'react';
import s from './KitTable.module.css';

// Search box for the shared kit tables (ResKit, ToolKit, IndustryTools). Matches any field on the row.
export const kitTable = s;

export function useRowSearch<T>(rows: T[] | undefined, enabled: boolean) {
  const [q, setQ] = useState('');
  const needle = q.trim().toLowerCase();
  const shown = !rows || !enabled || !needle ? rows : rows.filter((r) => JSON.stringify(r).toLowerCase().includes(needle));
  return { q, setQ, shown };
}

export function RowSearch({ label, q, setQ, shown, total }: { label: string; q: string; setQ: (v: string) => void; shown: number; total: number }) {
  return (
    <div className={s.bar}>
      <input type="search" aria-label={label} placeholder={label} value={q} onChange={(e) => setQ(e.target.value)} />
      <span className={s.count} role="status" aria-live="polite">{q ? `${shown} of ${total}` : `${total}`} shown</span>
    </div>
  );
}

export function NoMatch({ onClear }: { onClear: () => void }) {
  return <p className="muted">No rows match your search. <button type="button" className="ghost" onClick={onClear}>Clear search</button></p>;
}
