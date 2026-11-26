import { useEffect, useState } from 'react';
import { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// Pay-on-delivery rule (migration 1512): after this many earlier pay-on-delivery orders were cancelled unpaid,
// the same shopper (email or phone) must pay another way. Enforced in the database at checkout.
export default function CodRule() {
  const account = useAccount();
  const canEdit = !!account?.isManager;
  const [rule, setRule] = useState<any>(null);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => { rpc('commerce', 'get_cod_rule').then(setRule).catch((err: any) => setProblem(err.message)); }, []);
  if (!rule) return problem ? <ErrorNotice message={problem} /> : null;
  const save = (value: string) => run(async () => {
    setProblem('');
    try {
      const r = await rpc('commerce', 'save_cod_rule', { p_max: value ? Number(value) : null });
      setRule(r);
      toast.success(value ? 'Rule saved' : 'Rule turned off', { detail: value ? `Pay first after ${value} unpaid ${value === '1' ? 'order' : 'orders'}` : undefined });
    } catch (err: any) { setProblem(err.message); }
  });
  return (
    <section className="card" aria-labelledby="cod-h">
      <h2 id="cod-h" className={s.title}>Pay-on-delivery protection <span className="muted small">{rule.enabled ? 'Pay on delivery is on' : 'Pay on delivery is off in Shop settings'}</span></h2>
      <label>Ask a shopper to pay first after
        <select value={rule.max_unpaid ?? ''} disabled={!canEdit || busy} onChange={(e) => save(e.target.value)} style={{ maxWidth: 360 }}>
          <option value="">Never (rule off)</option>
          {[1, 2, 3, 5].map((n) => <option key={n} value={n}>{n} cancelled unpaid pay-on-delivery {n === 1 ? 'order' : 'orders'}</option>)}
        </select>
      </label>
      <p className="muted small" style={{ margin: '6px 0 0' }}>
        Matched by email or phone. At checkout those shoppers can still order with card or bank transfer; pay on delivery is refused for them.
        {rule.max_unpaid ? ` ${rule.blocked_shoppers} ${rule.blocked_shoppers === 1 ? 'shopper is' : 'shoppers are'} asked to pay first right now.` : ''}
      </p>
      <ErrorNotice message={problem} />
    </section>
  );
}
