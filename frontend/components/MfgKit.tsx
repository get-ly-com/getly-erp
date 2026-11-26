import { useCallback, useEffect, useState } from 'react';
import Link from 'next/link';
import { api } from '@/lib/api';
import { rows } from '@/lib/db';
import s from '@/styles/manufacturing.module.css';

// Shared by the Manufacturing pages: the words for each status, references like MO-0007,
// the stock items, places and work centres every form picks from, and the small meters.

export const ref = (prefix: string, number: number | null | undefined) => `${prefix}-${String(number || 0).padStart(4, '0')}`;

type Label = Record<string, [string, string]>; // status → [words, badge class from globals.css]

export const ORDER_STATUS: Label = {
  draft: ['Draft', ''],
  confirmed: ['Confirmed', 'scheduled'],
  in_progress: ['In progress', 'in_progress'],
  done: ['Done', 'done'],
  cancelled: ['Cancelled', 'cancelled']
};
export const STEP_STATUS: Label = {
  pending: ['Not started', ''],
  running: ['Running', 'active'],
  paused: ['Paused', 'waiting'],
  done: ['Done', 'done']
};
export const REQUEST_STATUS: Label = {
  new: ['New', 'new'],
  in_progress: ['In progress', 'in_progress'],
  repaired: ['Repaired', 'done'],
  scrapped: ['Scrapped', 'failed'],
  cancelled: ['Cancelled', 'cancelled']
};
export const ALERT_STATUS: Label = {
  new: ['New', 'new'],
  investigating: ['Investigating', 'waiting'],
  resolved: ['Resolved', 'done'],
  closed: ['Closed', 'closed']
};
export const CHECK_STATUS: Label = {
  todo: ['To check', 'pending'],
  pass: ['Passed', 'done'],
  fail: ['Failed', 'failed']
};
export const REPAIR_STATUS: Label = {
  quote: ['Quote', 'new'],
  approved: ['Approved', 'approved'],
  in_repair: ['In repair', 'in_progress'],
  repaired: ['Repaired', 'done'],
  invoiced: ['Invoiced', 'sent'],
  done: ['Closed', 'closed'],
  cancelled: ['Cancelled', 'cancelled']
};
export const ECO_STATUS: Label = {
  proposed: ['Waiting for approval', 'waiting'],
  approved: ['Approved', 'approved'],
  rejected: ['Rejected', 'rejected'],
  applied: ['Applied', 'applied']
};
export const PRIORITY: Record<string, string> = { low: 'Low', normal: 'Normal', high: 'High' };
export const CHECK_TYPES: Record<string, string> = { pass_fail: 'Pass or fail', measure: 'Measurement', photo: 'Photo' };
export const TRIGGERS: Record<string, string> = { production: 'When something is made', receipt: 'When stock arrives', manual: 'Only when added by hand' };
export const WEEKDAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

export function Status({ map, value }: { map: Label; value: string }) {
  const [words, tone] = map[value] || [value, ''];
  return <span className={`badge ${tone}`}>{words}</span>;
}

export const qty = (value: number | string | null | undefined) =>
  Number(value || 0).toLocaleString(undefined, { maximumFractionDigits: 4 });

export const minutes = (value: number | string | null | undefined) => {
  const total = Math.round(Number(value || 0));
  if (total < 60) return `${total} min`;
  const h = Math.floor(total / 60);
  const m = total % 60;
  return m ? `${h} h ${m} min` : `${h} h`;
};

export const addDays = (date: string, days: number) => {
  const d = new Date(`${date}T00:00:00`);
  d.setDate(d.getDate() + days);
  return new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
};

// The lists every form picks from. Loaded once per page.
export type Lookups = {
  items: any[];
  itemName: (id: string | null | undefined) => string;
  item: (id: string | null | undefined) => any;
  locations: any[];
  centres: any[];
  centreName: (id: string | null | undefined) => string;
  ready: boolean;
  reload: () => Promise<void>;
};

export function useLookups(): Lookups {
  const [items, setItems] = useState<any[]>([]);
  const [locations, setLocations] = useState<any[]>([]);
  const [centres, setCentres] = useState<any[]>([]);
  const [ready, setReady] = useState(false);

  const reload = useCallback(async () => {
    const [i, l, c] = await Promise.all([
      // If the gateway can't be reached, read the same lists straight from the database
      api.get('/api/inventory/items').catch(() => rows('inventory', 'items', (q) => q.order('name')).catch(() => [])),
      api.get('/api/inventory/locations').catch(() => rows('inventory', 'locations', (q) => q.order('name')).catch(() => [])),
      rows('mfg', 'work_centres', (q) => q.order('name')).catch(() => [])
    ]);
    setItems(Array.isArray(i) ? i : []);
    setLocations(Array.isArray(l) ? l : []);
    setCentres(c);
    setReady(true);
  }, []);

  useEffect(() => {
    reload();
  }, [reload]);

  const byId = new Map(items.map((row) => [row.id, row]));
  const centreById = new Map(centres.map((row) => [row.id, row]));
  return {
    items,
    item: (id) => (id ? byId.get(id) : undefined),
    itemName: (id) => (id ? byId.get(id)?.name || 'Unknown item' : '—'),
    locations,
    centres,
    centreName: (id) => (id ? centreById.get(id)?.name || 'Unknown work centre' : '—'),
    ready,
    reload
  };
}

export function ItemSelect({ items, value, onChange, label = 'Item', required, blank = 'Choose an item', exclude, hideLabel }: {
  items: any[];
  value: string;
  onChange: (id: string) => void;
  label?: string;
  required?: boolean;
  blank?: string;
  exclude?: string[];
  hideLabel?: boolean;
}) {
  const select = (
    <select required={required} value={value} aria-label={hideLabel ? label : undefined} onChange={(e) => onChange(e.target.value)}>
      <option value="">{blank}</option>
      {items.filter((row) => !exclude?.includes(row.id) || row.id === value).map((row) => (
        <option key={row.id} value={row.id}>{row.name}{row.sku ? ` · ${row.sku}` : ''}</option>
      ))}
    </select>
  );
  return hideLabel ? select : <label>{label}{select}</label>;
}

// Needed against what is free to use: green when covered, red when short
export function StockMeter({ needed, available, unit }: { needed: number; available: number; unit?: string }) {
  const need = Number(needed || 0);
  const have = Math.max(0, Number(available || 0));
  const pct = need > 0 ? Math.min(100, Math.round((have / need) * 100)) : 100;
  const short = have < need;
  return (
    <div className={s.meter}>
      <div className={`${s.meterBar} ${short ? s.short : s.ok}`} role="meter" aria-label={short ? 'Not enough in stock' : 'Enough in stock'}
        aria-valuemin={0} aria-valuemax={100} aria-valuenow={pct}>
        <span style={{ width: `${pct}%` }} />
      </div>
      <span className={s.meterText}><span>{qty(have)} free</span><span>{qty(need)} {unit || ''} needed</span></span>
    </div>
  );
}

export function Progress({ done, total, label }: { done: number; total: number; label: string }) {
  const pct = total > 0 ? Math.min(100, Math.round((Number(done || 0) / total) * 100)) : 0;
  return (
    <div className={s.meter}>
      <div className={`${s.meterBar} ${pct >= 100 ? s.ok : ''}`} role="progressbar" aria-label={label} aria-valuemin={0} aria-valuemax={100} aria-valuenow={pct}>
        <span style={{ width: `${pct}%` }} />
      </div>
      <span className={s.meterText}><span>{qty(done)} of {qty(total)}</span><span>{pct}%</span></span>
    </div>
  );
}

// "Parts ready" or "2 parts short" from order_availability
export function PartsPill({ availability }: { availability?: any }) {
  if (!availability) return <span className={`${s.pill} ${s.pillWait}`}>Checking parts…</span>;
  if (availability.ready) return <span className={`${s.pill} ${s.pillOk}`}>Parts ready</span>;
  const n = Number(availability.missing || 0);
  return <span className={`${s.pill} ${s.pillShort}`}>{n} {n === 1 ? 'part' : 'parts'} short</span>;
}

// Numbers go to the database as text so its own checks read them the way they were typed
export const text = (value: unknown) => (value === null || value === undefined ? '' : String(value));

// "Needs attention": the one box that tells people what to act on next. Hidden when nothing is wrong
// unless `calm` is given, which shows a quiet all-clear line instead.
export type AttentionItem = { key: string; tag?: string; text: React.ReactNode; href?: string; onClick?: () => void; action?: string };

export function Attention({ title = 'Needs attention', items, tone = 'warn', calm }: {
  title?: string;
  items: AttentionItem[];
  tone?: 'warn' | 'danger';
  calm?: string;
}) {
  if (!items.length) {
    if (!calm) return null;
    return (
      <div className={`${s.attention} ${s.attnGood}`} role="status">
        <span className={s.attnHead}><span aria-hidden="true">✓</span> {calm}</span>
      </div>
    );
  }
  return (
    <section className={`${s.attention} ${tone === 'danger' ? s.attnDanger : ''}`} aria-label={title}>
      <span className={s.attnHead}><span aria-hidden="true">!</span> {title} · {items.length}</span>
      <ul className={s.attnList}>
        {items.slice(0, 6).map((item) => (
          <li key={item.key}>
            {item.tag && <span className={s.attnTag}>{item.tag}</span>}
            <span>{item.text}</span>
            {item.href ? <Link href={item.href}>{item.action || 'Open'}</Link>
              : item.onClick ? <button type="button" onClick={item.onClick}>{item.action || 'Open'}</button> : null}
          </li>
        ))}
        {items.length > 6 && <li className="muted">and {items.length - 6} more</li>}
      </ul>
    </section>
  );
}

// "Open 4" style option labels for Segmented filters
export const withCount = (label: string, n: number | undefined) => (n === undefined ? label : `${label} ${n}`);

// For the pages built on ResKit's useOverview: that hook swaps a failed load for an empty object,
// so an empty object means the figures could not be loaded. Say so, with a way to try again.
export function OverviewState({ data, reload }: { data: any; reload: () => Promise<any> }) {
  const [busy, setBusy] = useState(false);
  if (!data || Object.keys(data).length > 0) return null;
  return (
    <div className="error" role="alert" style={{ display: 'flex', alignItems: 'center', gap: 'var(--s-3)', flexWrap: 'wrap' }}>
      <span style={{ flex: '1 1 auto' }}>These figures could not be loaded.</span>
      <button type="button" className="small always" disabled={busy} aria-busy={busy || undefined}
        onClick={async () => { setBusy(true); try { await reload(); } finally { setBusy(false); } }}>{busy ? 'Trying…' : 'Try again'}</button>
    </div>
  );
}
