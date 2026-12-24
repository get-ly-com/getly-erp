import { FormEvent, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { type NextPayment, codeLasts, codeWorth, planCash } from '@/lib/planMoney';
import useSubmit from '@/lib/useSubmit';

// What comes off a company's next ErpJoy payment, its discount code and its refunds (migration 9500)
export type PlanExtras = {
  next?: NextPayment | null;
  credit_cents?: number;
  discount?: { code: string; percent: number | null; amount_cents: number | null; currency: string | null; payments_left: number | null } | null;
  refunds?: { id: string; amount_cents: number; currency: string; done: boolean; at: string }[];
};

export function NextPaymentLines({ up, label }: { up: PlanExtras; label: string }) {
  const next = up.next;
  if (!next || (!next.discount_cents && !next.credit_cents)) return null;
  const left = (up.credit_cents || 0) - next.credit_cents;
  const lines: [string, number][] = [['Monthly price', next.price_cents], ['Discount', -next.discount_cents], ['Credit', -next.credit_cents]];
  return (
    <div>
      <table className="table" style={{ maxWidth: 420 }}>
        <tbody>
          {lines.filter(([, cents]) => cents !== 0).map(([name, cents]) => <tr key={name}><th scope="row">{name}</th><td className="num">{planCash(cents, next.currency)}</td></tr>)}
          <tr><th scope="row"><strong>{label}</strong></th><td className="num"><strong>{planCash(next.total_cents, next.currency)}</strong></td></tr>
        </tbody>
      </table>
      {left > 0 && <p className="muted small">{planCash(left, next.currency)} credit is left for later payments.</p>}
    </div>
  );
}

export function DiscountCode({ up, tenant, onUsed }: { up: PlanExtras; tenant: string; onUsed: () => Promise<void> | void }) {
  const [open, setOpen] = useState(false);
  const [code, setCode] = useState('');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  if (up.next === undefined || up.next === null) return null;   // no price yet
  if (up.discount) {
    const { code: name, payments_left: left } = up.discount;
    return <p className="muted">Code {name}: {codeWorth(up.discount)} for {left === null ? codeLasts(null) : `${codeLasts(left)} more`}.</p>;
  }
  if (!open) return <div><button type="button" className="button ghost always" onClick={() => setOpen(true)}>Use a discount code</button></div>;

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!code.trim()) return setProblem('Enter your code.');
    run(async () => {
      try {
        const answer = await rpc<{ problem: string | null }>('public', 'plan_code_use', { p_tenant: tenant, p_code: code });
        if (answer.problem) return setProblem(answer.problem);
        toast.success('Your discount is on');
        await onUsed();
      } catch (e: any) { setProblem(e?.message || 'The code could not be checked. Try again.'); }
    });
  };
  return (
    <form onSubmit={submit} noValidate style={{ display: 'flex', flexWrap: 'wrap', gap: 8, alignItems: 'flex-end' }}>
      <label htmlFor="plan-code">Discount code
        <input id="plan-code" value={code} maxLength={40} autoFocus autoComplete="off" onChange={(e) => { setCode(e.target.value); setProblem(''); }}
          aria-invalid={problem ? true : undefined} aria-describedby={problem ? 'plan-code-problem' : undefined} />
      </label>
      <button className="button always" disabled={busy}>{busy ? 'Checking' : 'Use code'}</button>
      {problem && <span id="plan-code-problem" role="alert" className="small" style={{ color: 'var(--danger)', flexBasis: '100%' }}>{problem}</span>}
    </form>
  );
}

export function PlanRefunds({ rows }: { rows?: PlanExtras['refunds'] }) {
  if (!rows?.length) return null;
  return (
    <section className="card">
      <h2>Refunds</h2>
      <ul>{rows.map((r) => <li key={r.id}>{planCash(r.amount_cents, r.currency)} {r.done ? `refunded on ${formatDate(r.at)}. Banks usually show it within 5 to 10 days.` : 'is on its way to your card.'}</li>)}</ul>
    </section>
  );
}
