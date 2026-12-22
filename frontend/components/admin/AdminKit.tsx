import { ReactNode } from 'react';
import type { Env } from '@/lib/platformAdmin';
import a from '@/styles/access.module.css';

// Small pieces shared by the platform admin pages, in the same look as the rest of the app.

export function Tabs<T extends string>({ label, tabs, value, onChange }: { label: string; tabs: readonly (readonly [T, string])[]; value: T; onChange: (key: T) => void }) {
  return (
    <div className="tabs" role="tablist" aria-label={label}>
      {tabs.map(([key, text]) => (
        <button key={key} type="button" role="tab" aria-selected={value === key} className={value === key ? 'active' : ''} onClick={() => onChange(key)}>{text}</button>
      ))}
    </div>
  );
}

export function EnvTabs({ env, onChange }: { env: Env; onChange: (env: Env) => void }) {
  return (
    <div className="tabs" role="radiogroup" aria-label="Which companies">
      {(['live', 'test'] as const).map((k) => (
        <button key={k} type="button" role="radio" aria-checked={env === k} className={env === k ? 'active' : ''} onClick={() => onChange(k)}>
          {k === 'live' ? 'Live companies' : 'Test companies'}
        </button>
      ))}
    </div>
  );
}

export function Section({ title, line, children }: { title: string; line?: string; children: ReactNode }) {
  return (
    <section className={a.section}>
      <div>
        <h2>{title}</h2>
        {line && <p className="muted small" style={{ margin: 0 }}>{line}</p>}
      </div>
      {children}
    </section>
  );
}

export function Kpi({ value, label, hint, bad, kind }: { value: string; label: string; hint?: string; bad?: boolean; kind?: string }) {
  return (
    <div className={a.kpi}>
      <strong className={bad ? a.no : ''}>{value}</strong>
      <span>{label}{kind && kind !== 'actual' ? ` · ${kind}` : ''}</span>
      {hint && <span className="small" style={{ display: 'block' }}>{hint}</span>}
    </div>
  );
}

// A number that is held back until there is enough data for it: says so, and lists what is missing
export function GatedKpi({ value, label, needs, kind, hint }: { value: string | null; label: string; needs: string[]; kind?: string; hint?: string }) {
  if (value != null) return <Kpi value={value} label={label} kind={kind} hint={hint} />;
  return (
    <div className={a.kpi}>
      <strong style={{ fontSize: 16 }}>Not enough data</strong>
      <span>{label}</span>
      <ul className="small muted" style={{ margin: '4px 0 0', paddingLeft: 18 }}>
        {needs.map((n) => <li key={n}>{n}</li>)}
      </ul>
    </div>
  );
}

export function Banner({ tone = 'note', children }: { tone?: 'danger' | 'warn' | 'note'; children: ReactNode }) {
  const look = {
    danger: { background: 'var(--danger-soft)', color: 'var(--danger)', fontWeight: 600 },
    warn: { background: 'var(--warn-soft)', color: 'var(--text-2)' },
    note: { background: 'var(--surface-2)', color: 'var(--text-2)' }
  }[tone];
  return (
    <p role={tone === 'danger' ? 'alert' : 'note'} className="small" style={{ margin: 0, padding: '10px 12px', borderRadius: 'var(--r-md)', ...look }}>
      {children}
    </p>
  );
}

export function AsOf({ asOf, rebuilding }: { asOf: string | null; rebuilding?: string | null }) {
  if (!asOf) return <span className="muted small">Not worked out yet. The numbers refresh every 15 minutes.</span>;
  return (
    <span className="muted small">
      As of {new Date(asOf).toLocaleString()} · refreshed every 15 minutes{rebuilding ? ` · history from ${rebuilding} is being worked out again` : ''}
    </span>
  );
}

export const errorText = (err: unknown) => (err instanceof Error ? err.message : 'Something went wrong');
