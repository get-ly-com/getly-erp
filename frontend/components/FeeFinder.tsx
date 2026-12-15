import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Fee finder (migration 5810): what bank charges, card and gateway fees and exchange differences cost, by provider and
// month, as a share of the money moved, and the cheaper route in the company's own numbers. Rules only, no AI.
// Owners, admins and accountants only; for anyone else, before 5810 is applied, or with no fees yet, nothing is drawn.

type Kind = 'gateway' | 'bank' | 'fx';
type KindTotal = { fee: number; moved: number | null; pct: number | null; lines: number };
type Provider = { kind: Kind; provider: string; ptype: string; fee: number; moved: number | null; n: number; pct: number | null };
type Month = { month: string; bank: number; gateway: number; fx: number; total: number };
type Suggestion = {
  kind: Kind; payment_type: string; from_provider: string; to_provider: string | null;
  saving_window: number | null; saving_year: number | null; text: string;
};
type Finder = {
  currency: string; has_data: boolean; total_fees: number; sentence: string; saving_year: number;
  kinds: Partial<Record<Kind, KindTotal>>; months: Month[]; providers: Provider[]; suggestions: Suggestion[];
};

const KIND_LABEL: Record<Kind, string> = { gateway: 'Card and gateway fees', bank: 'Bank charges', fx: 'Exchange differences' };
const PTYPE_LABEL: Record<string, string> = {
  card_online: 'Online card', pay_on_delivery: 'Pay on delivery', bank_transfer: 'Bank transfer', register: 'Shop till',
  bank_transfers: 'Bank account', foreign_payments: 'Foreign payments', ledger: 'Booked in ledger'
};
const SHOWN_PROVIDERS = 8;

const monthName = (iso: string) => new Date(`${iso}T00:00:00`).toLocaleDateString(undefined, { month: 'short', year: '2-digit' });
const typeLabel = (t: string) => PTYPE_LABEL[t] ?? t.replace(/_/g, ' ');

export default function FeeFinder({ tenant }: { tenant: string }) {
  const [f, setF] = useState<Finder | null>(null);

  useEffect(() => {
    let live = true;
    setF(null);
    rpc<Finder>('analytics', 'fee_finder').then((d) => live && setF(d)).catch(() => live && setF(null));
    return () => { live = false; };
  }, [tenant]);

  if (!f || !f.has_data) return null;
  const cur = (v: number) => money(v, f.currency);
  const kinds = (Object.keys(KIND_LABEL) as Kind[]).filter((k) => f.kinds[k]);
  const providers = f.providers.slice(0, SHOWN_PROVIDERS);

  return (
    <section className="card stack" id="fee-finder" aria-labelledby="fee-finder-title">
      <h2 id="fee-finder-title" style={{ margin: 0 }}><NewTag />What moving your money costs</h2>
      <p style={{ margin: 0 }}>{f.sentence}</p>

      <div className="table-wrap"><table>
        <thead><tr><th>Cost</th><th className="num">Last 6 months</th><th className="num">Money moved</th><th className="num">Share</th></tr></thead>
        <tbody>{kinds.map((k) => {
          const t = f.kinds[k] as KindTotal;
          return (
            <tr key={k}>
              <td>{KIND_LABEL[k]}</td><td className="num">{cur(t.fee)}</td>
              <td className="num">{t.moved ? cur(t.moved) : '-'}</td><td className="num">{t.pct === null ? '-' : `${t.pct}%`}</td>
            </tr>
          );
        })}</tbody>
      </table></div>

      <div className="table-wrap"><table>
        <thead><tr><th>Month</th><th className="num">Gateways</th><th className="num">Banks</th><th className="num">Exchange</th><th className="num">Total</th></tr></thead>
        <tbody>{f.months.map((m) => (
          <tr key={m.month}>
            <td>{monthName(m.month)}</td><td className="num">{cur(m.gateway)}</td><td className="num">{cur(m.bank)}</td>
            <td className="num">{cur(m.fx)}</td><td className="num"><b>{cur(m.total)}</b></td>
          </tr>
        ))}</tbody>
      </table></div>

      <div className="table-wrap"><table>
        <thead><tr><th>Provider</th><th>Type</th><th className="num">Fees</th><th className="num">Money moved</th><th className="num">Share</th></tr></thead>
        <tbody>{providers.map((p) => (
          <tr key={`${p.kind}:${p.provider}:${p.ptype}`}>
            <td>{p.provider}</td><td className="muted">{typeLabel(p.ptype)}</td><td className="num">{cur(p.fee)}</td>
            <td className="num">{p.moved ? cur(p.moved) : '-'}</td><td className="num">{p.pct === null ? '-' : `${p.pct}%`}</td>
          </tr>
        ))}</tbody>
      </table></div>

      {f.suggestions.length > 0 && (
        <div className="stack" aria-label="Cheaper routes">
          <strong>Cheaper routes in your own numbers</strong>
          {f.suggestions.map((s) => (
            <p key={`${s.kind}:${s.payment_type}:${s.from_provider}`} style={{ margin: 0 }}>{s.text}</p>
          ))}
          <p className="muted" style={{ margin: 0 }}>
            Check that the cheaper provider supports the same payment type and currency before you switch. Based on the last 6 months.
          </p>
        </div>
      )}
    </section>
  );
}
