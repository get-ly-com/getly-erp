import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Gift card and points liability (migration 6420): gift cards, store credit and loyalty points as money owed to customers,
// how old it is, what runs out soon, what is past expiry and still booked, expected breakage from past cards, and whether the
// gift card account in the books agrees. Customer deposits are a separate card. Owners, admins and accountants only; for
// anyone else, or before 6420 is applied, nothing is drawn.

type Source = { source: string; label: string; count: number; amount: number; points: number; expiring: number; expired: number; in_ledger: boolean };
type Row = { source: string; party: string; ref: string | null; amount: number; expires_on?: string; days_left?: number; expired_on?: string; days_ago?: number };
type Liability = {
  currency: string; sentence: string; total_owed: number; balances: number; expiry_days: number; points_not_in_books: number;
  other_currency_cards: number; expiring_amount: number; expiring_count: number; expired_amount: number; expired_count: number;
  dormant_amount: number; dormant_count: number; dormant_months: number;
  sources: Source[]; age_buckets: { label: string; amount: number; count: number }[];
  holders: { name: string; amount: number; items: number; oldest_days: number }[];
  expiring: Row[]; expired: Row[];
  breakage: { status: string; sentence: string; expected: number | null; rate?: number };
  reconciliation: { status: string; sentence: string; ledger_balance: number; tracked_in_ledger: number; difference: number;
    accounts: { code: string; name: string; balance: number }[] };
};

export default function StoredValueLiability({ tenant }: { tenant: string }) {
  const [d, setD] = useState<Liability | null>(null);

  useEffect(() => {
    let live = true;
    setD(null);
    rpc<Liability>('analytics', 'stored_value_liability').then((x) => live && setD(x)).catch(() => live && setD(null));
    return () => { live = false; };
  }, [tenant]);

  if (!d || (d.balances === 0 && d.reconciliation.status === 'none')) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, d.currency);
  const off = ['ledger_higher', 'cards_higher', 'no_account'].includes(d.reconciliation.status);

  return (
    <section className="card stack" id="stored-value" aria-label="Gift cards, store credit and points owed">
      <span><NewTag /><span className="muted">Owed to customers as gift cards, store credit and points</span></span>
      <strong style={{ fontSize: 28 }}>{m(d.total_owed)}</strong>
      <p style={{ margin: 0 }}>{d.sentence}</p>
      {!!d.sources.length && (
        <ul className="muted" style={{ margin: 0, paddingLeft: 18 }}>
          {d.sources.map((s) => (
            <li key={s.source}>
              {s.label}: {m(s.amount)} ({s.count}{s.points > 0 ? `, ${Math.round(s.points).toLocaleString()} points` : ''})
              {s.expiring > 0 ? `, ${m(s.expiring)} expiring soon` : ''}{s.in_ledger ? '' : ' (not in the books)'}
            </li>
          ))}
        </ul>
      )}
      {d.points_not_in_books > 0 && (
        <p className="muted" style={{ margin: 0 }}>
          Loyalty points are worth {m(d.points_not_in_books)} at what customers can spend them for. They are not booked anywhere, so your accountant may want to set something aside.
        </p>
      )}
      <p className="muted" style={{ margin: 0 }}>
        Age: {d.age_buckets.filter((b) => b.count > 0).map((b) => `${b.label} ${m(b.amount)}`).join(' · ') || 'none'}
        {d.dormant_count > 0 ? `. ${m(d.dormant_amount)} on ${d.dormant_count} ${d.dormant_count === 1 ? 'balance has' : 'balances have'} not moved in ${d.dormant_months} months` : ''}
      </p>
      {!!d.expiring.length && (
        <div className="stack">
          <strong>Expiring in {d.expiry_days} days ({d.expiring_count})</strong>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {d.expiring.slice(0, 6).map((r, i) => (
              <li key={`${r.source}-${r.party}-${r.ref ?? ''}-${i}`}>
                <strong>{r.party}</strong> {m(r.amount)}{r.ref ? ` (${r.ref})` : ''}, {r.days_left} {r.days_left === 1 ? 'day' : 'days'} left
              </li>
            ))}
          </ul>
        </div>
      )}
      {!!d.expired.length && (
        <div className="stack">
          <strong>Past expiry but still booked as owed ({d.expired_count}, {m(d.expired_amount)})</strong>
          <span className="muted">These cards can no longer be spent. Whether the money may be taken as income depends on the law where you trade, so check before you release it.</span>
          <ul style={{ margin: 0, paddingLeft: 18 }}>
            {d.expired.slice(0, 4).map((r, i) => (
              <li key={`${r.source}-${r.party}-${r.ref ?? ''}-${i}`}>
                <strong>{r.party}</strong> {m(r.amount)}{r.ref ? ` (${r.ref})` : ''}, expired {r.days_ago} days ago
              </li>
            ))}
          </ul>
        </div>
      )}
      <p className="muted" style={{ margin: 0 }}>Breakage: {d.breakage.sentence}</p>
      {!!d.holders.length && (
        <p className="muted" style={{ margin: 0 }}>
          Most owed: {d.holders.slice(0, 4).map((h) => `${h.name} ${m(h.amount)}`).join(', ')}
        </p>
      )}
      {d.other_currency_cards > 0 && (
        <p className="muted" style={{ margin: 0 }}>{d.other_currency_cards} {d.other_currency_cards === 1 ? 'card is' : 'cards are'} in another currency and left out of these totals.</p>
      )}
      <p className="muted" style={{ margin: 0, color: off ? 'var(--warn, #b54708)' : undefined }}>
        Books: {m(d.reconciliation.ledger_balance)} in {d.reconciliation.accounts.map((a) => a.name).join(' and ') || 'no gift card account'}
        {' '}vs {m(d.reconciliation.tracked_in_ledger)} on cards and wallets. {d.reconciliation.sentence}
      </p>
    </section>
  );
}
