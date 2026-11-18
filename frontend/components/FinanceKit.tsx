import { ReactNode } from 'react';
import FinanceNav from '@/components/FinanceNav';
import { tone } from '@/lib/finance';
import s from '@/styles/finance.module.css';

// Shared layout for the Finance pages: section links, title, and the demo-data note
// live: the page shows the company's own figures, so the demo note is replaced by where they come from
export function FinancePage({ title, line, actions, live, children }: { title: string; line: string; actions?: ReactNode; live?: ReactNode; children: ReactNode }) {
  return (
    <div className="stack">
      <FinanceNav />
      <div className="page-head">
        <div>
          <h1>{title}</h1>
          <p className="muted">{line}</p>
        </div>
        {actions}
      </div>
      {live && <div className={`${s.demo} ${s.live}`}><span className={s.liveDot} aria-hidden /> {live}</div>}
      {children}
    </div>
  );
}

export function Stat({ label, value, note, valueTone }: { label: string; value: ReactNode; note?: ReactNode; valueTone?: number }) {
  return (
    <div className="card">
      <span className="stat-label">{label}</span>
      <span className={`stat-value ${valueTone !== undefined ? s[tone(valueTone)] : ''}`}>{value}</span>
      {note && <span className="muted">{note}</span>}
    </div>
  );
}

export function Signed({ value, children }: { value: number; children: ReactNode }) {
  return <span className={s[tone(value)]}>{children}</span>;
}

export function Card({ title, aside, children }: { title: string; aside?: ReactNode; children: ReactNode }) {
  return (
    <section className="card">
      <h3 className={s.cardTitle}>{title}{aside && <span>{aside}</span>}</h3>
      {children}
    </section>
  );
}

// A labelled bar out of 100, with an optional target tick and a colour by how full it is
export function Meter({ label, value, pct, target, level }: { label: ReactNode; value: ReactNode; pct: number; target?: number; level?: 'good' | 'warn' | 'danger' }) {
  return (
    <div className={s.row}>
      <div className={s.rowHead}><span>{label}</span><strong>{value}</strong></div>
      <div className={s.track} role="meter" aria-valuenow={Math.round(pct)} aria-valuemin={0} aria-valuemax={100}>
        <div className={`${s.fill} ${level ? s[level] : ''}`} style={{ width: `${Math.min(100, Math.max(0, pct))}%` }} />
        {target !== undefined && <div className={s.target} style={{ left: `calc(${Math.min(100, target)}% - 1px)` }} title={`Target ${target}%`} />}
      </div>
    </div>
  );
}

export function Tabs<T extends string>({ value, options, onChange }: { value: T; options: { id: T; label: string }[]; onChange: (id: T) => void }) {
  return (
    <div className="tabs" role="tablist" onKeyDown={(e) => {
      if (e.key !== 'ArrowRight' && e.key !== 'ArrowLeft') return;
      const el = e.currentTarget;
      const i = options.findIndex((o) => o.id === value);
      const next = options[(i + (e.key === 'ArrowRight' ? 1 : options.length - 1)) % options.length];
      onChange(next.id);
      requestAnimationFrame(() => (el.querySelector('[aria-selected="true"]') as HTMLElement | null)?.focus());
    }}>
      {options.map(({ id, label }) => (
        <button key={id} role="tab" aria-selected={value === id} tabIndex={value === id ? 0 : -1} className={value === id ? 'active' : ''} onClick={() => onChange(id)}>{label}</button>
      ))}
    </div>
  );
}

export const levelFor = (utilisation: number) => (utilisation > 90 ? 'danger' : utilisation > 75 ? 'warn' : 'good');
