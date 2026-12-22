// Supplier 360 (migration 1641): everything the company records about one supplier, read-only, each line linking to its
// own page. Rules only, no AI. Money only shows for the owner, admins and accountants (the server leaves it out for others).
// If procure.supplier_360 is missing or fails it shows `fallback` (the drawer's old details), so the page is unchanged
// until the migration is applied.
import Link from 'next/link';
import { ReactNode, useEffect, useState } from 'react';
import { ScoreBadge, ops, pct, qty } from '@/components/OpsKit';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

type Data = {
  vendor: { id: string; name: string; email: string | null; phone: string | null; is_active: boolean };
  can_see_money: boolean;
  base_currency: string;
  scorecard: any | null;
  money: any | null;
  orders: { open: number; late: number; waiting_approval: number; next_expected: string | null; list: any[] };
  items: any[];
  returns: any[];
  blankets: any[];
  risk: any | null;
  quotes: any[];
  files: { orders: number; quotes: number; bills: number | null };
  timeline: { at: string; kind: string; label: string; href: string }[];
};

const NoData = () => <span className="muted">Not enough data</span>;
const KIND: Record<string, string> = { order: 'Order', delivery: 'Delivery', bill: 'Bill', payment: 'Payment', return: 'Return', quote: 'Quote', blanket: 'Blanket order', risk: 'Risk' };

function Section({ title, href, linkLabel, children }: { title: string; href?: string; linkLabel?: string; children: ReactNode }) {
  return (
    <section className="stack" style={{ gap: 6 }}>
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'baseline', gap: 8 }}>
        <h3 style={{ margin: 0, fontSize: '0.95rem' }}>{title}</h3>
        {href && <Link className="small" href={href}>{linkLabel || 'Open'}</Link>}
      </div>
      {children}
    </section>
  );
}

function Row({ label, children }: { label: ReactNode; children: ReactNode }) {
  return (
    <div style={{ display: 'flex', justifyContent: 'space-between', gap: 12 }}>
      <span className="muted small">{label}</span>
      <span style={{ textAlign: 'right' }}>{children}</span>
    </div>
  );
}

export default function Supplier360({ vendorId, fallback = null }: { vendorId: string; fallback?: ReactNode }) {
  const [data, setData] = useState<Data | null>(null);
  const [failed, setFailed] = useState(false);

  useEffect(() => {
    let live = true;
    setData(null);
    setFailed(false);
    rpc<Data>('procure', 'supplier_360', { p_vendor: vendorId })
      .then((result) => { if (live) setData(result); })
      .catch(() => { if (live) setFailed(true); });
    return () => { live = false; };
  }, [vendorId]);

  if (failed) return <>{fallback}</>;
  if (!data) return <p className="muted small" role="status">Loading supplier details…</p>;

  const sc = data.scorecard;
  const m = data.money;
  const cur = data.base_currency;
  const o = data.orders;

  return (
    <div className="stack" style={{ gap: 18 }}>
      <Section title="Scorecard, last 12 months" href="/dashboard/inventory/supplier-performance" linkLabel="Supplier performance">
        {!sc ? <p className="muted small">This supplier is inactive, so it has no scorecard.</p> : (
          <>
            <Row label="Score">{sc.score == null ? <NoData /> : <ScoreBadge score={Number(sc.score)} />}</Row>
            <Row label="On time">{sc.on_time_pct == null ? <NoData /> : `${pct(sc.on_time_pct)} (${sc.on_time_deliveries} of ${sc.timed_deliveries})`}</Row>
            <Row label="Returns">{sc.return_pct == null ? <NoData /> : `${pct(sc.return_pct)} of ${qty(sc.received)} units`}</Row>
            <Row label="Price vs earlier orders">{sc.price_variance_pct == null ? <NoData />
              : <span className={Number(sc.price_variance_pct) > 0 ? ops.bad : ops.ok}>{Number(sc.price_variance_pct) > 0 ? '+' : ''}{pct(sc.price_variance_pct, 2)}</span>}</Row>
            <Row label="Lead time">{sc.lead_days ? `${sc.lead_days} days agreed` : 'Not set'}{sc.observed_lead_days != null && `, ${qty(sc.observed_lead_days)} in practice`}</Row>
            <Row label="Quotes won">{sc.quotes ? `${sc.quotes_won} of ${sc.quotes}` : <NoData />}</Row>
            {sc.not_enough_data && <p className="muted small" style={{ margin: 0 }}>Not enough data yet for: {sc.not_enough_data}.</p>}
          </>
        )}
      </Section>

      {data.can_see_money && m && (
        <Section title="Money" href="/dashboard/accounting/bills" linkLabel="Bills">
          <Row label="Open bills">{m.open_bills ? `${money(m.open_amount, cur)} on ${m.open_bills}` : 'None'}</Row>
          <Row label="Overdue">{m.overdue_bills ? <span className={ops.bad}>{money(m.overdue_amount, cur)} on {m.overdue_bills}</span> : 'None'}</Row>
          <Row label="Paid, last 12 months">{m.payments_12m ? `${money(m.paid_12m, cur)} in ${m.payments_12m} payments` : 'Nothing paid'}</Row>
          <Row label="Average days we take to pay">{m.avg_days_to_pay == null ? <NoData />
            : `${qty(m.avg_days_to_pay)} days (${m.bills_settled_12m} bills${m.paid_after_due ? `, ${m.paid_after_due} after the due date` : ''})`}</Row>
          {m.early_pay ? (
            <Row label={<Link href="/dashboard/accounting/early-pay-discounts">Early-pay discount</Link>}>
              {pct(m.early_pay.discount_percent, 2)} within {m.early_pay.discount_days} days: paid in time on {m.early_pay.paid_in_window}, missed {m.early_pay.missed_window}
              {m.early_pay.open_in_window > 0 && <span className={ops.sub}>{money(m.early_pay.open_in_window_discount, cur)} still to save on {m.early_pay.open_in_window} open bills</span>}
            </Row>
          ) : <Row label="Early-pay discount">No discount in this supplier's payment terms</Row>}
          {m.bills.length > 0 && (
            <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
              {m.bills.map((b: any) => (
                <li key={b.id}>
                  <Link href={`/dashboard/accounting/bills?open=${b.id}`}>{b.bill_number || 'Bill'}</Link> {money(b.open_amount, b.currency)} open
                  {b.due_date && <>, due {formatDate(b.due_date)}</>}{b.overdue && <span className={ops.bad}> overdue</span>}
                </li>
              ))}
            </ul>
          )}
          <p className="muted small" style={{ margin: 0 }}>
            Amounts in {cur} at each bill's rate. "Paid in time" means the bill was paid in full inside the discount window of the supplier's current terms.
          </p>
        </Section>
      )}

      <Section title="Open orders and deliveries" href="/dashboard/inventory/receiving" linkLabel="Receiving">
        <Row label="Waiting to arrive">{o.open ? `${o.open}${o.late ? `, ${o.late} late` : ''}` : 'None'}</Row>
        {o.waiting_approval > 0 && <Row label="Waiting for approval"><Link href="/dashboard/accounting/purchase-orders">{o.waiting_approval}</Link></Row>}
        {o.next_expected && <Row label="Next expected">{formatDate(o.next_expected)}</Row>}
        {o.list.length > 0 && (
          <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
            {o.list.map((p: any) => (
              <li key={p.id}>
                <Link href={`/dashboard/accounting/purchase-orders?open=${p.id}`}>{p.po_number}</Link> {qty(p.units_to_come)} units to come
                {p.expected_on ? <>, {p.promised ? 'promised' : 'expected'} {formatDate(p.expected_on)}</> : ', no date set'}
                {p.late && <span className={ops.bad}> {p.days_late} {p.days_late === 1 ? 'day' : 'days'} late</span>}
              </li>
            ))}
          </ul>
        )}
      </Section>

      <Section title="Items bought, last 12 months">
        {data.items.length === 0 ? <NoData /> : (
          <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
            {data.items.map((it: any) => (
              <li key={it.item_id}>
                <Link href={`/dashboard/inventory?open=${it.item_id}`}>{it.name}</Link> {qty(it.quantity)} {it.unit || 'units'}
                {it.spend != null && <>, {money(it.spend, cur)}</>}
                {it.last_price != null && <span className={ops.sub}>
                  Last price {money(it.last_price, cur)}{it.last_date ? ` on ${formatDate(it.last_date)}` : ''}
                  {it.best_12m && it.best_12m.vendor_id !== data.vendor.id && Number(it.best_12m.price) < Number(it.last_price) && <> (best this year {money(it.best_12m.price, cur)} from {it.best_12m.vendor})</>}
                </span>}
              </li>
            ))}
          </ul>
        )}
      </Section>

      <Section title="Returns to this supplier" href="/dashboard/inventory/supplier-returns" linkLabel="Supplier returns">
        {data.returns.length === 0 ? <span className="muted small">None</span> : (
          <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
            {data.returns.map((r: any) => (
              <li key={r.id}>
                {r.number}: {qty(r.units)} units, {r.status}{r.shipped_on ? ` ${formatDate(r.shipped_on)}` : ''}
                {r.credit_amount != null && <>, credit {money(r.credit_amount, cur)}</>}
                {r.reason && <span className={ops.sub}>{r.reason}</span>}
              </li>
            ))}
          </ul>
        )}
      </Section>

      <Section title="Blanket orders" href="/dashboard/inventory/blanket-orders" linkLabel="Blanket orders">
        {data.blankets.length === 0 ? <span className="muted small">None</span> : (
          <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
            {data.blankets.map((b: any) => (
              <li key={b.id}>
                <Link href={`/dashboard/inventory/blanket-orders?open=${b.id}`}>{b.number}</Link> {b.title}: {b.status}
                {b.end_date && <>, ends {formatDate(b.end_date)}</>}
              </li>
            ))}
          </ul>
        )}
      </Section>

      <Section title="Vendor risk" href={data.risk ? `/dashboard/governance/vendor-risk?id=${data.risk.id}` : '/dashboard/governance/vendor-risk'} linkLabel={data.risk ? 'Open profile' : 'Vendor risk'}>
        {!data.risk ? <span className="muted small">No risk profile for this supplier</span> : (
          <>
            <Row label="Status">{data.risk.status}, {data.risk.tier} tier{data.risk.rating ? `, rated ${data.risk.rating}` : ', not rated'}</Row>
            <Row label="Next review">{data.risk.next_review_on ? <span className={data.risk.review_overdue ? ops.bad : undefined}>{formatDate(data.risk.next_review_on)}{data.risk.review_overdue ? ' overdue' : ''}</span> : 'Not set'}</Row>
            {data.risk.open_findings > 0 && <Row label="Open findings">{data.risk.open_findings}{data.risk.late_findings ? `, ${data.risk.late_findings} late` : ''}</Row>}
            {data.risk.latest_assessment && <Row label="Latest assessment">{data.risk.latest_assessment.status}</Row>}
          </>
        )}
      </Section>

      {data.quotes.length > 0 && (
        <Section title="Latest quotes" href="/dashboard/inventory/quotes" linkLabel="Quotes">
          <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
            {data.quotes.map((q: any) => (
              <li key={q.id}>
                <Link href={`/dashboard/inventory/quotes?open=${q.rfq_id}`}>{q.rfq}</Link> {q.title}{q.received_on ? `, ${formatDate(q.received_on)}` : ''}{q.won && <span className={ops.ok}> won</span>}
              </li>
            ))}
          </ul>
        </Section>
      )}

      <Section title="Contact" href="/dashboard/accounting/vendors" linkLabel="Vendors in Accounting">
        <span className="small">{[data.vendor.email, data.vendor.phone].filter(Boolean).join(' · ') || 'No email or phone saved'}{!data.vendor.is_active && ' (inactive)'}</span>
      </Section>

      <Section title="Files">
        <span className="small">
          {data.files.orders} on orders, {data.files.quotes} on quotes{data.files.bills != null && `, ${data.files.bills} on bills`}
        </span>
      </Section>

      <Section title="Latest activity">
        {data.timeline.length === 0 ? <span className="muted small">Nothing yet</span> : (
          <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
            {data.timeline.map((e, i) => (
              <li key={`${e.kind}-${e.at}-${i}`}>
                <span className="muted">{formatDate(e.at.slice(0, 10))} {KIND[e.kind] || e.kind}:</span> <Link href={e.href}>{e.label}</Link>
              </li>
            ))}
          </ul>
        )}
      </Section>
    </div>
  );
}
