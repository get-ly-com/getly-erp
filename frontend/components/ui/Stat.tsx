import Link from 'next/link';
import type { ReactNode } from 'react';
import s from '@/styles/ui.module.css';

// A number tile: label, big value, one short note, an optional trend line.
// Same look as the Business Pulse tiles on Today. Give it href to make the whole tile a link.
export type StatTone = 'good' | 'warn' | 'bad';

export function Sparkline({ values, label }: { values: number[]; label?: string }) {
  if (values.length < 2) return null;
  const max = Math.max(...values, 0), min = Math.min(...values, 0);
  const span = max - min || 1;
  const pts = values.map((v, i) => [(i / (values.length - 1)) * 100, 28 - ((v - min) / span) * 26]);
  const [lx, ly] = pts[pts.length - 1];
  return (
    <svg className={s.spark} viewBox="0 0 100 30" preserveAspectRatio="none"
      role={label ? 'img' : undefined} aria-label={label} aria-hidden={label ? undefined : true}>
      <polyline points={pts.map((p) => p.join(',')).join(' ')} fill="none" stroke="currentColor" strokeWidth="2" vectorEffect="non-scaling-stroke" />
      <circle cx={lx} cy={ly} r="2.5" fill="currentColor" />
    </svg>
  );
}

export default function Stat({ label, value, note, tone, spark, sparkLabel, href, className }: {
  label: ReactNode;
  value: ReactNode;
  note?: ReactNode;
  tone?: StatTone;
  spark?: number[];
  sparkLabel?: string;
  href?: string;
  className?: string;
}) {
  const cls = [s.stat, tone ? s[tone] : '', className || ''].filter(Boolean).join(' ');
  const body = (
    <>
      <span className={s.statLabel}>{label}</span>
      <span className={s.statValue}>{value}</span>
      {spark && spark.length > 1 ? <Sparkline values={spark} label={sparkLabel} /> : null}
      {note ? <span className={s.statNote}>{note}</span> : null}
    </>
  );
  return href ? <Link href={href} className={cls}>{body}</Link> : <div className={cls}>{body}</div>;
}
