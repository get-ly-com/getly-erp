import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Concentration alarm (migration 5760): how much of 12-month sales rests on a few customers and how much of buying
// on a few suppliers, with the trend against the year before. Owners, admins and accountants only; for anyone else,
// or before 5760 is applied, nothing is drawn.

type Top = { name: string; amount: number; share_pct: number; prev_share_pct: number | null };
type Side = {
  status: 'no_data' | 'little_data' | 'ok' | 'warn'; limit_pct: number; total: number; parties: number;
  top1_pct: number | null; top5_pct: number | null; hhi: number | null; hhi_band: string | null;
  prev_top1_pct: number | null; prev_top5_pct: number | null; prev_hhi: number | null; top1_change: number | null; top: Top[];
};
type Alarm = {
  currency: string; warnings: string[]; customers: Side; suppliers: Side;
  single_source: { items_bought: number; single_items: number; single_spend: number; single_spend_pct: number | null;
    top: { item: string; supplier: string | null; spend: number; bills: number }[] };
};

function SideBlock({ title, noun, s, cur }: { title: string; noun: string; s: Side; cur: string }) {
  if (s.status === 'no_data') return <div><strong>{title}</strong><p className="muted" style={{ margin: 0 }}>No {noun} booked in the last 12 months.</p></div>;
  const warn = s.status === 'warn';
  const lead = s.top[0];
  const trend = s.prev_top1_pct != null ? ` (year before ${s.prev_top1_pct}%)` : '';
  return (
    <div className="stack" style={{ gap: 4 }}>
      <span className="muted">{title}</span>
      <strong style={{ fontSize: 24, color: warn ? 'var(--danger, #b42318)' : undefined }}>{s.top1_pct}%</strong>
      <span className="muted" style={{ margin: 0 }}>
        {lead ? `${lead.name} is the biggest` : 'Biggest'}{trend}. Warning above {s.limit_pct}%.
        {s.status === 'little_data' ? ' Too few documents yet to warn.' : ''}
      </span>
      <span className="muted" style={{ margin: 0 }}>
        Top 5: {s.top5_pct}%{s.prev_top5_pct != null ? ` (year before ${s.prev_top5_pct}%)` : ''} · Spread index (HHI) {s.hhi}
        {s.hhi_band ? `, ${s.hhi_band}` : ''}{s.prev_hhi != null ? ` (year before ${s.prev_hhi})` : ''} · {s.parties} in total, {compactMoney(Number(s.total) || 0, cur)}
      </span>
      {!!s.top.length && (
        <ol style={{ margin: 0, paddingLeft: 18 }}>
          {s.top.map((t) => (
            <li key={t.name}>{t.name}: {t.share_pct}% ({compactMoney(Number(t.amount) || 0, cur)})</li>
          ))}
        </ol>
      )}
    </div>
  );
}

export default function ConcentrationAlarm() {
  const [a, setA] = useState<Alarm | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Alarm>('analytics', 'concentration_alarm').then((d) => live && setA(d)).catch(() => live && setA(null));
    return () => { live = false; };
  }, []);

  if (!a || (a.customers.status === 'no_data' && a.suppliers.status === 'no_data')) return null;
  const ss = a.single_source;

  return (
    <section className="card stack" id="concentration" aria-label="Concentration alarm">
      <span><NewTag /><span className="muted">Concentration alarm, last 12 months</span></span>
      {a.warnings.map((w) => <p key={w} role="alert" style={{ margin: 0, color: 'var(--danger, #b42318)' }}>{w}</p>)}
      {!a.warnings.length && <p style={{ margin: 0 }}>No single customer or supplier is above its limit.</p>}
      <SideBlock title="Biggest customer, share of sales" noun="sales" s={a.customers} cur={a.currency} />
      <SideBlock title="Biggest supplier, share of buying" noun="purchases" s={a.suppliers} cur={a.currency} />
      {ss.single_items > 0 && (
        <p className="muted" style={{ margin: 0 }}>
          {ss.single_items} of {ss.items_bought} items you buy have only one supplier ({compactMoney(Number(ss.single_spend) || 0, a.currency)}
          {ss.single_spend_pct != null ? `, ${ss.single_spend_pct}% of item buying` : ''}):{' '}
          {ss.top.slice(0, 3).map((i) => `${i.item}${i.supplier ? ` from ${i.supplier}` : ''}`).join(', ')}
        </p>
      )}
    </section>
  );
}
