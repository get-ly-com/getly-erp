import ErrorNotice from '@/components/ErrorNotice';
import { KeyboardEvent, ReactNode } from 'react';
import { tabKeyDown, tabProps } from '@/components/tabKeys';
import { SkeletonTable } from '@/components/Skeleton';
import { qrSvgPath } from '@/lib/qr';

// Small shared pieces for the sector pages (jewellery, parking, car wash, funeral, guarding)

export function QrCode({ value, size = 160, label }: { value: string; size?: number; label?: string }) {
  let qr: { size: number; path: string } | null = null;
  try { qr = qrSvgPath(value); } catch { qr = null; }
  if (!qr) return null;
  return (
    <svg width={size} height={size} viewBox={`0 0 ${qr.size} ${qr.size}`} shapeRendering="crispEdges" role="img" aria-label={label || `QR code for ${value}`} style={{ background: '#fff' }}>
      <path d={qr.path} fill="#000" />
    </svg>
  );
}

export function MethodSelect({ value, onChange, label = 'Paid by' }: { value: string; onChange: (v: string) => void; label?: string }) {
  return (
    <label>{label}
      <select value={value} onChange={(e) => onChange(e.target.value)}>
        <option value="cash">Cash</option><option value="card">Card</option><option value="bank">Bank transfer</option>
      </select>
    </label>
  );
}

// Arrow keys, Home and End move between tabs (WAI-ARIA tabs pattern); only the chosen tab is in the Tab order.
export const tabKeys = (keys: string[], value: string, onChange: (v: any) => void) => (event: KeyboardEvent<HTMLDivElement>) => {
  const at = Math.max(0, keys.indexOf(value));
  const next = event.key === 'ArrowRight' || event.key === 'ArrowDown' ? (at + 1) % keys.length
    : event.key === 'ArrowLeft' || event.key === 'ArrowUp' ? (at - 1 + keys.length) % keys.length
    : event.key === 'Home' ? 0 : event.key === 'End' ? keys.length - 1 : -1;
  if (next < 0) return;
  event.preventDefault();
  onChange(keys[next]);
  event.currentTarget.querySelectorAll<HTMLButtonElement>('[role="tab"]')[next]?.focus();
};

export function Tabs<T extends string>({ value, onChange, tabs, label, panelId }: { value: T; onChange: (v: any) => void; tabs: [string, string][]; label: string; panelId?: string }) {
  return (
    <div className="tabs" role="tablist" aria-label={label} onKeyDown={tabKeyDown(tabs.map(([k]) => k), value, (k) => onChange(k as T))}>
      {tabs.map(([k, l]) => (
        <button key={k} {...tabProps(k, value === k, panelId)} className={`always ${value === k ? 'active' : ''}`} onClick={() => onChange(k as T)}>{l}</button>
      ))}
    </div>
  );
}

export function LoadState({ error, data, reload, what, children }: { error: string; data: any; reload: () => void; what: string; children: ReactNode }) {
  if (error) return <ErrorNotice title={`${what} didn’t load`} message={error} onRetry={reload} />;
  if (!data) return <div role="status" aria-label={`Loading ${what.toLowerCase()}`}><SkeletonTable rows={5} columns={5} /></div>;
  return <>{children}</>;
}

export const when = (v?: string | null) => (v ? new Date(v).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : '');
export const grams = (v: any) => `${Number(v || 0).toLocaleString(undefined, { maximumFractionDigits: 3 })} g`;
