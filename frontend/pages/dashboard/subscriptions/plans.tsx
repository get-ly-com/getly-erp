import { useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { PlanForm, perPeriod, schedule } from '@/components/SubscriptionForms';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/subscriptions.module.css';
import Segmented from '@/components/ui/Segmented';

export default function Plans() {
  return <AppShell><PlansApp /></AppShell>;
}

function PlansApp() {
  const canEdit = useAccount()?.canEdit;
  const [plans, setPlans] = useState<any[] | null>(null);
  const [currency, setCurrency] = useState('USD');
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [showArchived, setShowArchived] = useState(false);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setPlans(await rpc<any[]>('billing', 'list_plans'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
    rpc('billing', 'get_settings').then((conf: any) => conf?.base_currency && setCurrency(conf.base_currency)).catch(() => undefined);
  }, []);

  const setActive = (plan: any, active: boolean) => run(async () => {
    try {
      await rpc('billing', 'set_plan_active', { p_id: plan.id, p_active: active });
      await load();
      toast.success(active ? 'Plan restored' : 'Plan archived', {
        detail: active ? `${plan.name} can be sold again.` : `${plan.name} can’t be added to new subscriptions. Current subscribers keep it.`,
        action: { label: 'Undo', onClick: () => setActive(plan, !active) }
      });
    } catch (err: any) {
      toast.error('Could not change the plan', { detail: err.message });
    }
  });

  const active = (plans || []).filter((plan) => plan.is_active);
  const archived = (plans || []).filter((plan) => !plan.is_active);
  const [q, setQ] = useState('');
  const shown = (showArchived ? plans || [] : active).filter((plan) => `${plan.name} ${plan.description || ''}`.toLowerCase().includes(q.trim().toLowerCase()));
  const idle = active.filter((plan) => !plan.subscribers);

  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>Plans</h1>
          <p className="muted">What you sell on repeat: the price, how often it bills, any free trial and usage extras.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setEditing({})}><Icon name="plus" size={16} /> New plan</button>}
      </div>

      <ErrorNotice title="Could not load plans" message={error} onRetry={load} />
      <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'plan' : 'plans'} shown</p>

      {plans && plans.length > 0 && (
        <div className={s.toolbar}>
          <input type="search" aria-label="Search plans" placeholder="Search plans" value={q} onChange={(e) => setQ(e.target.value)} style={{ minHeight: 44 }} />
          {archived.length > 0 && <Segmented label="Show" size="sm" value={showArchived ? 'all' : 'sale'} onChange={(v) => setShowArchived(v === 'all')}
            options={[{ value: 'sale', label: `For sale ${active.length}` }, { value: 'all', label: `Include archived ${archived.length}` }]} />}
        </div>
      )}
      {plans && idle.length > 0 && active.length > 1 && (
        <div className={`card ${s.attention}`} role="note" aria-label="Worth a look">
          <strong>Worth a look</strong>
          <ul><li>{idle.map((plan) => plan.name).join(', ')} {idle.length === 1 ? 'has' : 'have'} no subscribers. Promote {idle.length === 1 ? 'it' : 'them'} with a coupon, or archive to keep the price list short.</li></ul>
        </div>
      )}

      {!plans ? (error ? null : (
        <div className={s.plans} aria-hidden="true">
          {[0, 1, 2].map((n) => <div key={n} className={s.plan}><Skeleton width="60%" height={18} /><Skeleton width="40%" height={28} /><Skeleton height={12} /><Skeleton width="80%" height={12} /></div>)}
        </div>
      )) : plans.length === 0 ? (
        <div className="card">
          <EmptyState icon="money" title="No plans yet" line="A plan is something you sell on repeat, like a monthly office-supply box or a yearly service contract."
            action={canEdit ? { label: 'New plan', onClick: () => setEditing({}) } : undefined} />
        </div>
      ) : shown.length === 0 ? (
        q ? <div className="card"><EmptyState compact icon="search" title="No plans match" line="Try another word." action={{ label: 'Clear search', onClick: () => setQ('') }} /></div>
          : <div className="card"><EmptyState compact icon="money" title="Every plan is archived" line="Restore one or make a new plan to start selling again." action={{ label: 'Show archived', onClick: () => setShowArchived(true) }} /></div>
      ) : (
        <div className={s.plans}>
          {shown.map((plan) => {
            const main = (plan.prices || []).find((row: any) => row.currency === currency) || plan.prices?.[0];
            return (
              <article key={plan.id} className={`${s.plan} ${plan.is_active ? '' : s.isArchived}`} aria-label={plan.name}>
                <div className={s.planTop}>
                  <h3>{plan.name}</h3>
                  {plan.is_active ? <span className="badge active">For sale</span> : <span className="badge archived">Archived</span>}
                </div>
                <div className={s.planPrice}>
                  {main ? money(main.price, main.currency) : '—'}<small>{perPeriod(plan.interval_unit, plan.interval_count)}</small>
                </div>
                {plan.description && <p className="muted small" style={{ margin: 0 }}>{plan.description}</p>}
                <div className={s.planFacts}>
                  <span className="chip">{schedule(plan.interval_unit, plan.interval_count)}</span>
                  {Number(plan.trial_days) > 0 && <span className="chip">{plan.trial_days}-day free trial</span>}
                  {main && Number(main.setup_fee) > 0 && <span className="chip">{money(main.setup_fee, main.currency)} setup</span>}
                  {(plan.prices || []).length > 1 && <span className="chip">{plan.prices.map((row: any) => row.currency).join(' · ')}</span>}
                  {(plan.addons || []).map((addon: any) => (
                    <span key={addon.id} className="chip">+ {addon.name} {money(addon.prices?.[main?.currency] ?? Object.values(addon.prices || {})[0] as any, main?.currency)}/{addon.unit_label}</span>
                  ))}
                </div>
                <div className={s.sub}>{plan.subscribers ? `${plan.subscribers} subscriber${plan.subscribers === 1 ? '' : 's'}` : 'No subscribers yet'}</div>
                {canEdit && (
                  <div className={s.planActions}>
                    <button type="button" className="small" onClick={() => setEditing(plan)}><Icon name="settings" size={14} /> Edit</button>
                    <button type="button" className="small ghost" disabled={busy} onClick={() => setActive(plan, !plan.is_active)}>{plan.is_active ? 'Archive' : 'Restore'}</button>
                  </div>
                )}
              </article>
            );
          })}
        </div>
      )}

      {editing && <PlanForm plan={editing.id ? editing : undefined} currency={currency} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}
