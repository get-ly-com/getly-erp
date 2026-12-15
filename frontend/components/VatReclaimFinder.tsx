import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';
import { formatDate } from '@/lib/api';

// VAT Reclaim Finder (migration 5950): bills and receipts where input VAT looks missed or may be refused, with the money at
// stake. Owners, admins and accountants only; for anyone else, before 5950 is applied, for a company that is not VAT
// registered, or when nothing is found, nothing is drawn.

type Item = {
  kind: 'untaxed' | 'no_number' | 'mismatch' | 'receipt'; doc_type: 'bill' | 'expense'; id: string; number: string; date: string;
  party: string | null; gross: number; missed: number; at_risk: number; confidence: 'likely' | 'check' | 'estimate'; detail: string; link: string;
};
type Finder = {
  registered: boolean; currency: string; rate?: number; from?: string; to?: string; months?: number; findings?: number;
  missed_likely?: number; missed_check?: number; missed_estimate?: number; at_risk?: number; total_at_stake?: number;
  by_kind?: { kind: Item['kind']; count: number; missed: number; at_risk: number }[];
  by_month?: { month: string; missed: number; at_risk: number; count: number }[];
  items?: Item[]; sentence?: string;
};

const KIND: Record<Item['kind'], string> = {
  untaxed: 'No tax code on a taxable cost', no_number: 'Supplier has no tax number', mismatch: 'VAT does not match the lines', receipt: 'Receipt booked with no VAT',
};
const CONFIDENCE: Record<Item['confidence'], string> = { likely: 'Likely missed', check: 'Check with supplier', estimate: 'Estimate' };

export default function VatReclaimFinder({ tenant }: { tenant?: string }) {
  const [f, setF] = useState<Finder | null>(null);

  useEffect(() => {
    let live = true;
    setF(null);
    rpc<Finder>('analytics', 'vat_reclaim', { p_months: 3 }).then((d) => live && setF(d)).catch(() => live && setF(null));
    return () => { live = false; };
  }, [tenant]);

  if (!f || !f.registered || !f.findings) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, f.currency);
  const missed = (f.missed_likely ?? 0) + (f.missed_check ?? 0) + (f.missed_estimate ?? 0);

  return (
    <section className="card stack" id="vat-reclaim" aria-label="VAT reclaim finder">
      <span><NewTag /><span className="muted">VAT reclaim finder</span></span>
      <strong style={{ fontSize: 28 }}>{m(f.total_at_stake ?? 0)} at stake</strong>
      <span className="muted" style={{ margin: 0 }}>
        {f.from ? `${formatDate(f.from)} to ${formatDate(f.to ?? f.from)}` : 'Last 3 months'}{f.rate ? `, usual rate ${f.rate}%` : ''}
      </span>
      <p style={{ margin: 0 }}>{f.sentence}</p>
      <ul className="muted" style={{ margin: 0 }}>
        {(f.missed_likely ?? 0) > 0 && <li>Likely missed: {m(f.missed_likely ?? 0)}</li>}
        {(f.missed_check ?? 0) > 0 && <li>To check with the supplier: {m(f.missed_check ?? 0)}</li>}
        {(f.missed_estimate ?? 0) > 0 && <li>Estimated from receipts: {m(f.missed_estimate ?? 0)}</li>}
        {(f.at_risk ?? 0) > 0 && <li>Claimed but may be refused: {m(f.at_risk ?? 0)}</li>}
      </ul>
      {!!f.by_month?.length && f.by_month.length > 1 && (
        <p className="muted" style={{ margin: 0 }}>
          By month: {f.by_month.map((r) => `${new Date(`${r.month}T00:00:00`).toLocaleDateString(undefined, { month: 'short' })} ${m(r.missed + r.at_risk)}`).join(', ')}
        </p>
      )}
      <div className="table-wrap">
        <table>
          <thead><tr><th>Bill or receipt</th><th>What looks wrong</th><th className="num">Value</th></tr></thead>
          <tbody>
            {(f.items ?? []).map((i) => (
              <tr key={`${i.kind}-${i.id}`}>
                <td>
                  <Link href={i.link}>{i.number}</Link>
                  <div className="muted small">{[i.party, formatDate(i.date)].filter(Boolean).join(' · ')}</div>
                </td>
                <td>
                  {KIND[i.kind]}
                  <div className="muted small">{i.detail} · {CONFIDENCE[i.confidence]}</div>
                </td>
                <td className="num">{m(i.missed + i.at_risk)}<div className="muted small">{i.at_risk > 0 ? 'at risk' : 'missed'}</div></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {(f.findings ?? 0) > (f.items?.length ?? 0) && <p className="muted small" style={{ margin: 0 }}>Showing the biggest {f.items?.length} of {f.findings}.</p>}
      <p className="muted" style={{ margin: 0 }}>
        {m(missed)} looks missed. Rules from your books, not tax advice. Check each one before changing a bill or amending a return.
      </p>
    </section>
  );
}
