import { useCallback, useEffect, useState } from 'react';
import { useAccount } from '@/components/AppShell';
import { toast } from '@/components/Toast';
import s from '@/styles/shop.module.css';

// Saved views: a named set of filters for a list, kept on this device per company and list.
export type View<T> = { name: string; state: T };

export function useSavedViews<T>(list: string) {
  const account = useAccount();
  const key = `getly:views:${account?.tenantId || 'x'}:${list}`;
  const [views, setViews] = useState<View<T>[]>([]);
  useEffect(() => {
    try { setViews(JSON.parse(localStorage.getItem(key) || '[]')); } catch { setViews([]); }
  }, [key]);
  const persist = useCallback((next: View<T>[]) => {
    setViews(next);
    try { localStorage.setItem(key, JSON.stringify(next)); } catch { /* storage full or blocked: views last this visit */ }
  }, [key]);
  return {
    views,
    save: (name: string, state: T) => persist([...views.filter((v) => v.name !== name), { name, state }].slice(-12)),
    remove: (name: string) => persist(views.filter((v) => v.name !== name))
  };
}

export default function SavedViews<T>({ list, current, onApply, canSave }: { list: string; current: T; onApply: (state: T) => void; canSave: boolean }) {
  const { views, save, remove } = useSavedViews<T>(list);
  const same = (v: View<T>) => JSON.stringify(v.state) === JSON.stringify(current);
  const add = () => {
    const name = window.prompt('Name this view', '')?.trim();
    if (!name) return;
    save(name.slice(0, 40), current);
    toast.success('View saved', { detail: name });
  };
  if (!views.length && !canSave) return null;
  return (
    <div className={s.views} role="group" aria-label="Saved views">
      {views.map((v) => (
        <span key={v.name} className={s.viewChip} aria-pressed={same(v)}>
          <button type="button" onClick={() => onApply(v.state)}>{v.name}</button>
          <button type="button" onClick={() => remove(v.name)} aria-label={`Delete view ${v.name}`}>×</button>
        </span>
      ))}
      {canSave && <button type="button" className="small ghost always" onClick={add}>+ Save this view</button>}
    </div>
  );
}

// Download rows as a CSV file (opens in Excel, Numbers and Google Sheets)
export function downloadCsv(filename: string, header: string[], rows: (string | number | null | undefined)[][]) {
  const cell = (v: unknown) => {
    const t = v === null || v === undefined ? '' : String(v);
    // Cells that start like a formula are written as text, so a spreadsheet never runs them
    const safe = /^[=+\-@\t\r]/.test(t) ? `'${t}` : t;
    return /[",\n\r]/.test(safe) ? `"${safe.replace(/"/g, '""')}"` : safe;
  };
  const csv = [header, ...rows].map((r) => r.map(cell).join(',')).join('\r\n');
  const blob = new Blob(['﻿' + csv], { type: 'text/csv;charset=utf-8' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}
