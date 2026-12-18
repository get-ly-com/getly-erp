import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import Icon from '@/components/Icon';
import { SkeletonText } from '@/components/Skeleton';
import { RunBillingForm } from '@/components/SubscriptionForms';
import SubscriptionBankDebit from '@/components/SubscriptionBankDebit';
import SubscriptionPortalOptions from '@/components/SubscriptionPortalOptions';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/subscriptions.module.css';

export default function SubscriptionSettings() {
  return <AppShell><SettingsApp /></AppShell>;
}

function SettingsApp() {
  const account = useAccount();
  const isManager = !!account?.isManager;
  const [settings, setSettings] = useState<any>(null);
  const [form, setForm] = useState({ dunning_days: '7', due_days: '14' });
  const [error, setError] = useState('');
  const [billing, setBilling] = useState(false);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const conf = await rpc<any>('billing', 'get_settings');
      setSettings(conf);
      setForm({ dunning_days: String(conf.dunning_days), due_days: String(conf.due_days) });
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('billing', 'save_settings', { p_dunning_days: Number(form.dunning_days), p_due_days: Number(form.due_days) });
        toast.success('Settings saved', { detail: `New invoices are due in ${form.due_days} days. Unpaid ones turn past due ${form.dunning_days} days after that.` });
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>Settings</h1>
          <p className="muted">How subscription and rental invoices are paid, and when a late payer is flagged.</p>
        </div>
      </div>

      {!settings ? (error ? <ErrorNotice title="Could not load settings" message={error} onRetry={load} /> : <div className="card"><SkeletonText lines={4} /></div>) : (
        <>
          <form className="card" onSubmit={submit} style={{ display: 'grid', gap: 14, maxWidth: 720 }}>
            <h2 style={{ margin: 0, fontSize: 'var(--text-md)' }}>Payment terms</h2>
            <div className="form-grid">
              <label>Invoices are due after (days)
                <input type="number" required min={0} max={365} step={1} disabled={!isManager} value={form.due_days} onChange={(e) => setForm({ ...form, due_days: e.target.value })} />
              </label>
              <label>Mark past due after another (days)
                <input type="number" required min={0} max={120} step={1} disabled={!isManager} value={form.dunning_days} onChange={(e) => setForm({ ...form, dunning_days: e.target.value })} />
              </label>
            </div>
            <p className="muted small" style={{ margin: 0 }}>
              New subscriptions use these payment terms unless you set others on the subscription. A subscription whose invoice is still unpaid {form.dunning_days || 0} days after its due date shows as past due and appears on the Overview, with a suggested next step.
            </p>
            <dl className={s.summary}>
              <div><dt>Home currency</dt><dd>{settings.base_currency}</dd></div>
              {Number(settings.mrr_milestone) > 0 && <div><dt>Last MRR milestone celebrated</dt><dd>{money(settings.mrr_milestone, settings.base_currency)}</dd></div>}
            </dl>
            <ErrorNotice message={error} />
            {isManager ? (
              <div className="form-actions" style={{ marginTop: 0 }}>
                <button disabled={busy} className="primary">Save settings</button>
              </div>
            ) : <p className="muted small" style={{ margin: 0 }}>Only an owner or admin can change these.</p>}
          </form>

          <SubscriptionBankDebit canEdit={!!account?.canEdit} />
          <SubscriptionPortalOptions canEdit={!!account?.canEdit} />

          {account?.canEdit && (
            <section className="card" style={{ display: 'grid', gap: 10, maxWidth: 720 }} aria-labelledby="run-title">
              <h2 id="run-title" style={{ margin: 0, fontSize: 'var(--text-md)' }}>Billing run</h2>
              <p className="muted" style={{ margin: 0 }}>Create the invoices for every subscription that is due, end finished trials and close subscriptions set to end. Run it whenever you like, it never bills a period twice.</p>
              <div><button type="button" onClick={() => setBilling(true)}><Icon name="invoice" size={15} /> Bill due subscriptions</button></div>
            </section>
          )}
        </>
      )}

      {billing && <RunBillingForm onClose={() => setBilling(false)} onSaved={load} />}
    </div>
  );
}
