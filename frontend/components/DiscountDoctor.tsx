import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Discount Doctor (5710): how much margin discounts gave away (by staff member, customer and product), whether customers who
// got a discount spent more afterwards than customers who paid full price, and the discounts that bought nothing.
// Owners, admins and accountants only; hides until 5710 is applied, when the person may not see it, or when no discount was given.

type Staff = { user_id: string; name: string; sales: number; discounted: number; discount: number; rate_pct: number | null; team_pct: number | null; leak_flag: boolean | null };
type Cust = { customer_id: string; name: string; sales: number; discounted: number; discount: number; rate_pct: number | null };
type Prod = { item_id: string; name: string; lines: number; discount: number; rate_pct: number | null; margin_before: number | null; margin_after: number | null; below_cost: number };
type Group = { customers: number; repeat_pct: number; before: number; after: number; ratio: number | null; discount_given?: number };
type Nothing = { ref: string; source: string; on: string; customer: string; staff: string | null; discount: number; net: number; kind: 'same_basket' | 'no_return'; usual_basket: number | null };
type Doctor = {
  days: number; sentence: string; sales: number; discounted_sales: number; discount: number; staff_note: string | null;
  margin_known: { discount: number; given_away_pct: number | null; below_cost_lines: number; below_cost_loss: number };
  staff: Staff[]; customers: Cust[]; products: Prod[];
  effect: { treated: Group | null; control: Group | null; extra_sales: number | null; verdict: 'paid_back' | 'not_paid_back' | 'no_lift' | 'too_few' };
  bought_nothing: { sales: number; discount: number; same_basket: number; no_return: number; rows: Nothing[] };
  after_days: number;
};

const VERDICT: Record<Doctor['effect']['verdict'], string> = {
  paid_back: 'Discounted customers spent more afterwards, enough to cover the discount.',
  not_paid_back: 'Discounted customers spent a little more afterwards, but not enough to cover the discount.',
  no_lift: 'Discounted customers did not spend noticeably more afterwards than customers who paid full price.',
  too_few: 'Not enough returning customers yet to tell whether discounts made people buy more.'
};
const KIND: Record<Nothing['kind'], string> = {
  same_basket: 'Already buying, same basket',
  no_return: 'Never came back'
};
const SHOWN = 5;

export default function DiscountDoctor() {
  const [d, setD] = useState<Doctor | null>(null);
  useEffect(() => {
    let live = true;
    rpc<Doctor>('analytics', 'discount_doctor', { p_days: 180 }).then((x) => live && setD(x)).catch(() => live && setD(null));
    return () => { live = false; };
  }, []);
  if (!d || d.discounted_sales === 0) return null;

  const e = d.effect;
  const bn = d.bought_nothing;
  return (
    <section className="card stack" id="discount-doctor" aria-label="Discount Doctor">
      <h2 style={{ margin: 0 }}><NewTag />Discount Doctor</h2>
      <p style={{ margin: 0 }}>{d.sentence} <span className="muted">Last {d.days} days.</span></p>
      {d.margin_known.below_cost_lines > 0 && (
        <p style={{ margin: 0, color: 'var(--danger, #b42318)' }}>
          {d.margin_known.below_cost_lines} line{d.margin_known.below_cost_lines === 1 ? ' was' : 's were'} sold below cost because of a discount ({money(d.margin_known.below_cost_loss)} lost).
        </p>
      )}

      <div>
        <strong>Did the discounts work?</strong>
        <p style={{ margin: 0 }}>{VERDICT[e.verdict]}</p>
        {e.treated && e.control && e.verdict !== 'too_few' && (
          <p className="muted" style={{ margin: 0 }}>
            In the {d.after_days} days after their sale, {e.treated.customers} discounted customers spent {e.treated.ratio ?? '—'}x what they spent in the {d.after_days} days before it;
            {' '}{e.control.customers} full-price customers spent {e.control.ratio ?? '—'}x.
            {e.extra_sales != null ? ` Extra sales from discounting: ${money(e.extra_sales)} for ${money(e.treated.discount_given ?? 0)} of discount.` : ''}
          </p>
        )}
      </div>

      {bn.sales > 0 && (
        <div>
          <strong style={{ color: 'var(--danger, #b42318)' }}>{bn.sales} discounts that bought nothing ({money(bn.discount)})</strong>
          <p className="muted" style={{ margin: 0 }}>
            {bn.same_basket} went to customers who were already buying at full price and took the same size basket; {bn.no_return} went to customers who did not buy again.
          </p>
          <div className="table-wrap"><table>
            <thead><tr><th>Sale</th><th>Date</th><th>Customer</th><th>Staff</th><th>Why</th><th>Discount</th></tr></thead>
            <tbody>{bn.rows.slice(0, SHOWN).map((r) => (
              <tr key={`${r.ref}-${r.on}`}>
                <td>{r.ref}</td><td>{formatDate(r.on)}</td><td>{r.customer}</td><td>{r.staff || '—'}</td>
                <td>{KIND[r.kind]}{r.kind === 'same_basket' && r.usual_basket != null ? ` (usually ${money(r.usual_basket)})` : ''}</td>
                <td>{money(r.discount)}</td>
              </tr>))}</tbody>
          </table></div>
        </div>
      )}

      <div className="row" style={{ gap: 16, flexWrap: 'wrap', alignItems: 'flex-start' }}>
        <div style={{ flex: 1, minWidth: 220 }}>
          <strong>By staff member</strong>
          {d.staff.length === 0 ? <p className="muted" style={{ margin: 0 }}>No discounts on till sales.</p> : (
            <ul>{d.staff.slice(0, SHOWN).map((s) => (
              <li key={s.user_id}>
                {s.name}: {money(s.discount)} ({s.rate_pct ?? 0}%{s.team_pct != null ? `, team ${s.team_pct}%` : ''})
                {s.leak_flag ? <strong style={{ color: 'var(--danger, #b42318)' }}> above the team</strong> : null}
              </li>))}</ul>
          )}
          {d.staff_note && <p className="muted" style={{ margin: 0 }}>{d.staff_note}</p>}
        </div>
        <div style={{ flex: 1, minWidth: 220 }}>
          <strong>By customer</strong>
          <ul>{d.customers.slice(0, SHOWN).map((c) => <li key={c.customer_id}>{c.name}: {money(c.discount)} ({c.rate_pct ?? 0}%)</li>)}</ul>
        </div>
        <div style={{ flex: 1, minWidth: 220 }}>
          <strong>By product</strong>
          <ul>{d.products.slice(0, SHOWN).map((p) => (
            <li key={p.item_id}>
              {p.name}: {money(p.discount)} ({p.rate_pct ?? 0}%)
              {p.below_cost > 0 ? <span style={{ color: 'var(--danger, #b42318)' }}> below cost {p.below_cost}x</span> : null}
            </li>))}</ul>
        </div>
      </div>
      <p className="muted" style={{ margin: 0 }}>Staff flags come from the Leak Detector. Invoices carry no discounts, so this covers till and shop orders.</p>
    </section>
  );
}
