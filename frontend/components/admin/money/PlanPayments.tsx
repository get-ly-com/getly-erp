import { useCallback, useEffect, useRef, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { formatDate } from '@/lib/api';
import type { Env } from '@/lib/platformAdmin';
import { CHARGE_STATE, CREDIT_KIND, type PlanCharge, type PlanCompany, type PlanCredit, type PlanPayments as Payments, type PlanRefund, codeLeft, planCash, planMoneyApi, refundView, whatCameOff } from '@/lib/planMoney';
import { Section, errorText } from '../AdminKit';
import { CreditDialog, RefundDialog } from './PlanMoneyDialogs';

type Ask = { kind: 'refund'; charge: PlanCharge } | { kind: 'credit' | 'end-discount'; company: PlanCompany };
const PLAN: Record<PlanCompany['status'], string> = { requested: 'Needs a price', quoted: 'Price sent', active: 'Paying', past_due: 'Payment failed', cancelled: 'Stopped' };
const running = (status?: PlanCompany['status']) => status === 'active' || status === 'past_due';

// Money > Plan payments. What companies pay for ErpJoy by card, with refunds and credit.
export default function PlanPayments({ env }: { env: Env }) {
  const [data, setData] = useState<Payments | null>(null);
  const [error, setError] = useState('');
  const [ask, setAsk] = useState<Ask | null>(null);
  const latest = useRef(0);

  const load = useCallback(async () => {
    const mine = ++latest.current;
    setError('');
    try {
      const next = await planMoneyApi.payments(env);
      if (mine === latest.current) setData(next);
    } catch (err) { if (mine === latest.current) setError(errorText(err)); }
  }, [env]);
  useEffect(() => { setData(null); load(); }, [load]);

  if (error) return <ErrorNotice title="We couldn’t load the plan payments" message={error} onRetry={load} />;
  if (!data) return <SkeletonTable rows={5} />;
  if (!data.companies.length && !data.charges.length) return <EmptyState compact icon="paid" title="No company pays by card yet" line="When a company has its price, it shows here. You set prices under Upgrade requests." />;
  const done = (text: string) => { setAsk(null); toast.success(text); load(); };
  return (
    <div className="stack">
      <Section title="Companies" line="Discounts and credit come off by themselves at the next payment."><Companies rows={data.companies} onAsk={setAsk} /></Section>
      <Section title="Payments" line="The newest 200."><Charges rows={data.charges} onAsk={setAsk} /></Section>
      {data.credits.length > 0 && <Section title="Credit history" line="The newest 100."><Credits rows={data.credits} /></Section>}
      {ask?.kind === 'refund' && <RefundDialog charge={ask.charge} planRunning={running(data.companies.find((c) => c.tenant_id === ask.charge.tenant_id)?.status)} onClose={() => setAsk(null)} onDone={done} />}
      {ask?.kind === 'credit' && <CreditDialog company={ask.company} onClose={() => setAsk(null)} onDone={done} />}
      {ask?.kind === 'end-discount' && (
        <PlatformAskModal title={`End the discount of ${ask.company.company}`} line="It pays the full price from its next payment. It can’t use the same code again." confirm="End discount" danger fields={[]} onClose={() => setAsk(null)}
          onSubmit={async () => { await planMoneyApi.endDiscount(ask.company.tenant_id); done('Discount ended'); }} />
      )}
    </div>
  );
}

function Companies({ rows, onAsk }: { rows: PlanCompany[]; onAsk: (ask: Ask) => void }) {
  if (!rows.length) return <p className="muted">None here.</p>;
  return (
    <div className="table-wrap">
      <table className="table">
        <thead><tr><th scope="col">Company</th><th scope="col">Plan</th><th scope="col" className="num">Price a month</th><th scope="col">Discount</th><th scope="col" className="num">Credit</th><th scope="col" className="num">Next payment</th><th scope="col" aria-label="Change" /></tr></thead>
        <tbody>
          {rows.map((c) => (
            <tr key={c.tenant_id}>
              <td style={{ fontWeight: 600 }}>{c.company}</td>
              <td>{PLAN[c.status]}{running(c.status) && <span className="muted small" style={{ display: 'block' }}>Paid until {formatDate(c.paid_through)}</span>}</td>
              <td className="num">{planCash(c.amount_cents, c.currency)}</td>
              <td>{c.code || <span className="muted">None</span>}{c.code && <span className="muted small" style={{ display: 'block' }}>For {codeLeft(c.payments_left)}</span>}</td>
              <td className="num">{planCash(c.credit_cents, c.currency)}</td>
              <td className="num">{c.next && c.status !== 'cancelled' ? planCash(c.next.total_cents, c.currency) : <span className="muted">None</span>}</td>
              <td>
                <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
                  <button type="button" className="small" aria-label={`Credit: ${c.company}`} onClick={() => onAsk({ kind: 'credit', company: c })}>Credit</button>
                  {c.code && <button type="button" className="small" aria-label={`End discount: ${c.company}`} onClick={() => onAsk({ kind: 'end-discount', company: c })}>End discount</button>}
                </div>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function Charges({ rows, onAsk }: { rows: PlanCharge[]; onAsk: (ask: Ask) => void }) {
  if (!rows.length) return <p className="muted">No payments yet.</p>;
  return (
    <div className="table-wrap">
      <table className="table">
        <thead><tr><th scope="col">Date</th><th scope="col">Company</th><th scope="col" className="num">Amount</th><th scope="col">Result</th><th scope="col" aria-label="Refund" /></tr></thead>
        <tbody>
          {rows.map((c) => (
            <tr key={c.invoice}>
              <td>{formatDate(c.at)}</td>
              <td style={{ fontWeight: 600 }}>{c.company}</td>
              <td className="num">{c.total_cents === null || !c.currency ? <span className="muted">Not known</span> : planCash(c.total_cents, c.currency)}
                {whatCameOff(c) && <span className="muted small" style={{ display: 'block' }}>{whatCameOff(c)}</span>}</td>
              <td style={{ whiteSpace: 'normal', minWidth: 220 }}>
                <span className={`badge ${CHARGE_STATE[c.status].badge}`}>{CHARGE_STATE[c.status].text}</span>
                {c.error && <span className="muted small" style={{ display: 'block' }}>{c.error}</span>}
                {c.refunds.map((r) => <Refund key={r.id} refund={r} currency={c.currency || 'usd'} />)}
              </td>
              <td>{c.refundable_cents > 0 && <button type="button" className="small" aria-label={`Refund: ${c.company}, ${formatDate(c.at)}`} onClick={() => onAsk({ kind: 'refund', charge: c })}>Refund</button>}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function Refund({ refund: r, currency }: { refund: PlanRefund; currency: string }) {
  const view = refundView(r);
  return (
    <div style={{ marginTop: 6 }}>
      <span className={`badge ${view.badge}`}>{view.text}</span> {planCash(r.amount_cents, currency)}
      <span className="muted small" style={{ display: 'block' }}>{r.reason}{r.by ? ` · ${r.by}` : ''} · {formatDate(r.at)}{r.stopped_plan ? ' · plan stopped' : ''}</span>
      {view.note && <span className="small" style={{ display: 'block', color: r.error ? 'var(--danger)' : undefined }}>{view.note}</span>}
      {view.link && <a className="small" href={view.link} target="_blank" rel="noopener noreferrer">{r.error ? 'Open it in Stripe' : 'Approve this refund in Stripe'}</a>}
    </div>
  );
}

function Credits({ rows }: { rows: PlanCredit[] }) {
  return (
    <div className="table-wrap">
      <table className="table">
        <thead><tr><th scope="col">Date</th><th scope="col">Company</th><th scope="col">What</th><th scope="col" className="num">Amount</th></tr></thead>
        <tbody>
          {rows.map((c) => (
            <tr key={c.id}>
              <td>{formatDate(c.at)}</td><td style={{ fontWeight: 600 }}>{c.company}</td>
              <td style={{ whiteSpace: 'normal', minWidth: 200 }}>{CREDIT_KIND[c.kind]}{c.reason && <span className="muted small" style={{ display: 'block' }}>{c.reason}{c.by ? ` · ${c.by}` : ''}</span>}</td>
              <td className="num">{planCash(c.amount_cents, c.currency)}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
