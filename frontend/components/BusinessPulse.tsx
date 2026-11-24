import Link from 'next/link';
import { useEffect, useMemo, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';
import { store } from '@/lib/ui';
import { useIndustry, wordsOf } from '@/lib/industry';
import styles from '@/styles/pulse.module.css';

// Mission 1, "the 10-second experience": the whole business on one screen, from ONE database call
// (core.business_pulse, migration 157). Before this, the same answers took ~5 pages, ~8 seconds of
// loading and ~75 API calls. The last answer is kept on this device so the strip paints instantly on
// the next visit and refreshes in the background.

type Pulse = {
  as_of: string; money_visible: boolean; currency: string;
  cash?: number; sales_mtd?: number; sales_last_mtd?: number; profit_mtd?: number; profit_last_mtd?: number;
  sales_weeks?: { week: string; sales: number }[];
  receivable?: number; receivable_count?: number; overdue?: number; overdue_count?: number; overdue_oldest_days?: number | null;
  payables_14d?: number; payables_14d_count?: number; payables_late_count?: number;
  payroll_next_date?: string; payroll_next_net?: number;
  pipeline: number; pipeline_count: number; pipeline_weighted: number; pipeline_closing_month: number;
  won_mtd: number; won_mtd_count: number;
  low_stock_count: number; low_stock: { id: string; name: string; quantity: number; reorder_level: number }[];
  tickets_open: number; tickets_unanswered: number; tickets_breached: number;
};

type Tone = 'good' | 'warn' | 'bad' | undefined;
type Tile = { key: string; label: string; value: string; note: string; href: string; tone?: Tone; spark?: number[] };

const pct = (now = 0, then = 0) => (then ? Math.round(((now - then) / Math.abs(then)) * 100) : null);
const plural = (n: number, one: string, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;

// The one sentence that matters most right now, worst problem first
function headline(p: Pulse, m: (n?: number) => string, who = 'customer'): string {
  const parts: string[] = [];
  if (p.money_visible && (p.overdue_count || 0) > 0) parts.push(`${plural(p.overdue_count!, 'invoice')} overdue (${m(p.overdue)})`);
  if (p.tickets_breached > 0) parts.push(`${plural(p.tickets_breached, who)} waiting past your reply time`);
  else if (p.tickets_unanswered > 0) parts.push(`${plural(p.tickets_unanswered, who)} waiting for a reply`);
  if (p.low_stock_count > 0) parts.push(`${plural(p.low_stock_count, 'item')} running low`);
  if (p.money_visible && (p.payables_late_count || 0) > 0) parts.push(`${plural(p.payables_late_count!, 'bill')} past due`);
  const change = p.money_visible ? pct(p.sales_mtd, p.sales_last_mtd) : null;
  const trend = change === null ? '' : change >= 0 ? `Sales are up ${change}% on last month. ` : `Sales are down ${Math.abs(change)}% on last month. `;
  if (!parts.length) return `${trend}Money is in order: nothing late to collect or pay.`;
  return `${trend}${parts.slice(0, 3).join(', ')}.`.replace(/^./, (c) => c.toUpperCase());
}

function Spark({ values }: { values: number[] }) {
  if (values.length < 2) return null;
  const max = Math.max(...values, 0), min = Math.min(...values, 0);
  const span = max - min || 1;
  const pts = values.map((v, i) => `${(i / (values.length - 1)) * 100},${28 - ((v - min) / span) * 26}`).join(' ');
  const last = pts.split(' ').pop()!.split(',');
  return (
    <svg className={styles.spark} viewBox="0 0 100 30" preserveAspectRatio="none" aria-hidden="true">
      <polyline points={pts} fill="none" stroke="currentColor" strokeWidth="2" vectorEffect="non-scaling-stroke" />
      <circle cx={last[0]} cy={last[1]} r="2.5" fill="currentColor" />
    </svg>
  );
}

export default function BusinessPulse({ tenant }: { tenant: string }) {
  const key = `getly.pulse.v1:${tenant}`;
  const [pulse, setPulse] = useState<Pulse | null>(null);
  const [error, setError] = useState('');
  const [ms, setMs] = useState<number | null>(null);
  const words = wordsOf(useIndustry(tenant));
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    if (!tenant) return;
    const cached = store.get<Pulse | null>(key, null);
    if (cached) setPulse(cached);
    let live = true;
    const t0 = performance.now();
    rpc<Pulse>('core', 'business_pulse')
      .then((p) => { if (!live) return; setPulse(p); setMs(Math.round(performance.now() - t0)); setError(''); store.set(key, p); })
      .catch((err) => { if (live) setError(err.message); });
    return () => { live = false; };
  }, [tenant, attempt]); // eslint-disable-line react-hooks/exhaustive-deps

  const tiles = useMemo<Tile[]>(() => {
    if (!pulse) return [];
    const m = (n?: number) => compactMoney(n || 0, pulse.currency);
    const list: Tile[] = [];
    if (pulse.money_visible) {
      const sc = pct(pulse.sales_mtd, pulse.sales_last_mtd);
      list.push(
        { key: 'cash', label: 'Cash', value: m(pulse.cash), note: pulse.payroll_next_date ? `Payroll ${m(pulse.payroll_next_net)} on ${new Date(pulse.payroll_next_date).toLocaleDateString(undefined, { day: 'numeric', month: 'short' })}` : 'Across your bank and cash accounts', href: '/dashboard/finance', tone: (pulse.cash || 0) < 0 ? 'bad' : undefined },
        { key: 'sales', label: 'Sales this month', value: m(pulse.sales_mtd), note: sc === null ? 'No sales last month to compare' : `${sc >= 0 ? '▲' : '▼'} ${Math.abs(sc)}% on the same days last month`, href: '/dashboard/accounting/reports', tone: sc === null ? undefined : sc >= 0 ? 'good' : 'warn', spark: (pulse.sales_weeks || []).map((w) => w.sales) },
        { key: 'profit', label: 'Profit this month', value: m(pulse.profit_mtd), note: `Last month by now: ${m(pulse.profit_last_mtd)}`, href: '/dashboard/accounting/reports', tone: (pulse.profit_mtd || 0) < 0 ? 'bad' : 'good' },
        { key: 'owed', label: 'Owed to you', value: m(pulse.receivable), note: (pulse.overdue_count || 0) > 0 ? `${m(pulse.overdue)} overdue · oldest ${pulse.overdue_oldest_days} days` : `${plural(pulse.receivable_count || 0, 'open invoice')}, none late`, href: '/dashboard/accounting/follow-ups', tone: (pulse.overdue_count || 0) > 0 ? 'bad' : 'good' },
        { key: 'owe', label: 'You owe in 14 days', value: m(pulse.payables_14d), note: (pulse.payables_late_count || 0) > 0 ? `${plural(pulse.payables_late_count!, 'bill')} already late` : plural(pulse.payables_14d_count || 0, 'bill'), href: '/dashboard/accounting/bills', tone: (pulse.payables_late_count || 0) > 0 ? 'warn' : undefined }
      );
    }
    list.push(
      { key: 'pipeline', label: 'Pipeline', value: m(pulse.pipeline_weighted), note: `${m(pulse.pipeline)} in ${plural(pulse.pipeline_count, 'open deal')} · won ${m(pulse.won_mtd)} this month`, href: '/dashboard/crm/pipeline' },
      { key: 'stock', label: 'Running low', value: String(pulse.low_stock_count), note: pulse.low_stock[0] ? `${pulse.low_stock[0].name}: ${pulse.low_stock[0].quantity} left` : 'Stock is above reorder levels', href: '/dashboard/inventory/reorder', tone: pulse.low_stock_count > 0 ? 'warn' : 'good' },
      { key: 'support', label: `${words.customers} waiting`, value: String(pulse.tickets_unanswered), note: pulse.tickets_breached > 0 ? `${pulse.tickets_breached} past your reply time` : `${plural(pulse.tickets_open, 'open ticket')}`, href: '/dashboard/chat/tickets', tone: pulse.tickets_breached > 0 ? 'bad' : pulse.tickets_unanswered > 0 ? 'warn' : 'good' }
    );
    return list;
  }, [pulse, words.customers]);

  if (!pulse && error) return <ErrorNotice title="Your business pulse didn’t load" message={error} onRetry={() => { setError(''); setAttempt((n) => n + 1); }} />;
  return (
    <section className={styles.pulse} aria-labelledby="pulse-title" aria-busy={!pulse}>
      <h2 id="pulse-title" className={styles.headline} aria-live="polite">
        {pulse ? headline(pulse, (n) => compactMoney(n || 0, pulse.currency), words.customer.toLowerCase()) : 'Reading your business…'}
      </h2>
      <div className={styles.tiles}>
        {pulse
          ? tiles.map((t) => (
            <Link key={t.key} href={t.href} className={`${styles.tile} ${t.tone ? styles[t.tone] : ''}`}>
              <span className={styles.label}>{t.label}{t.tone === 'bad' ? <span className="sr-only"> (needs attention)</span> : t.tone === 'warn' ? <span className="sr-only"> (worth a look)</span> : null}</span>
              <span className={styles.value}>{t.value}</span>
              {t.spark && <Spark values={t.spark} />}
              <span className={styles.note}>{t.note}</span>
            </Link>
          ))
          : Array.from({ length: 8 }).map((_, i) => <div key={i} className={`${styles.tile} ${styles.ghost}`} />)}
      </div>
      {pulse && (
        <p className={styles.meta}>
          Updated {new Date(pulse.as_of).toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' })}
          {ms !== null ? ` · read in ${ms} ms` : ''}
          {!pulse.money_visible ? ' · Money figures are shown to owners and admins.' : ''}
        </p>
      )}
    </section>
  );
}
