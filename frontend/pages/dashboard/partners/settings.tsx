import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { Failed, Loading, PartnersPage, useData } from '@/components/PartnersKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/partners.module.css';

export default function PartnersSettings() {
  return <AppShell><SettingsApp /></AppShell>;
}

const blank = (value: any) => (value === null || value === undefined ? '' : String(value));

function SettingsApp() {
  const account = useAccount();
  const manager = !!account?.isManager;
  const { data, error, load } = useData<any>('market', 'partner_data');
  const [form, setForm] = useState<any | null>(null);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!data) return;
    const st = data.settings;
    setForm({
      commission_account_id: blank(st.commission_account_id), payout_account_id: blank(st.payout_account_id),
      protection_days: blank(st.protection_days), attribution_months: blank(st.attribution_months), default_fee_pct: blank(st.default_fee_pct)
    });
  }, [data]);

  const line = 'How deals are protected, how long partners earn on a customer, and where commission and payouts are booked.';
  if (error) return <PartnersPage title="Partners settings" line={line}><Failed what="Settings" error={error} retry={load} /></PartnersPage>;
  if (!data || !form) return <PartnersPage title="Partners settings" line={line}><Loading stats={0} columns={2} /></PartnersPage>;
  const set = (key: string, value: string) => setForm((current: any) => ({ ...current, [key]: value }));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('market', 'save_settings', { p_data: form });
        setProblem('');
        toast.success('Settings saved');
        await load();
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };

  const accounts = data.expense_accounts;
  const missing = [!form.commission_account_id && 'commission', !form.payout_account_id && 'seller payouts'].filter(Boolean) as string[];
  return (
    <PartnersPage title="Partners settings" line={line}>
      {missing.length > 0
        ? <p className="notice" role="status" style={{ margin: 0 }}>Choose an expense account for {missing.join(' and ')}, or bills made from {missing.length === 1 ? 'it' : 'them'} won’t know where to book the cost.</p>
        : <p className="muted" style={{ margin: 0 }}>Deals are protected for <strong>{data.settings.protection_days} days</strong>, partners earn for <strong>{data.settings.attribution_months} months</strong>, and new sellers pay a <strong>{data.settings.default_fee_pct}%</strong> fee.</p>}
      <form className="card" onSubmit={submit}>
        <fieldset disabled={!manager} style={{ border: 0, padding: 0, margin: 0 }}>
          <div className="form-grid">
            <label>Protect approved deals for (days)
              <input type="number" min="7" max="730" required value={form.protection_days} onChange={(e) => set('protection_days', e.target.value)} />
              <span className="muted small">Other partners registering the same customer in this time are flagged.</span>
            </label>
            <label>Pay commission on invoices for (months)
              <input type="number" min="1" max="60" required value={form.attribution_months} onChange={(e) => set('attribution_months', e.target.value)} />
              <span className="muted small">Counted from approval. A partner can have their own length.</span>
            </label>
            <label>Commission is booked to
              <select value={form.commission_account_id} onChange={(e) => set('commission_account_id', e.target.value)}>
                <option value="">Choose an expense account</option>
                {accounts.map((a: any) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
              </select>
              <span className="muted small">Used on the bills made from commission statements.</span>
            </label>
            <label>Seller payouts are booked to
              <select value={form.payout_account_id} onChange={(e) => set('payout_account_id', e.target.value)}>
                <option value="">Choose an expense account</option>
                {accounts.map((a: any) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
              </select>
              <span className="muted small">For example, cost of marketplace sales.</span>
            </label>
            <label>Usual marketplace fee %
              <input type="number" min="0" max="100" step="0.01" required value={form.default_fee_pct} onChange={(e) => set('default_fee_pct', e.target.value)} />
              <span className="muted small">New sellers start on this. Change it per seller.</span>
            </label>
          </div>
        </fieldset>
        {accounts.length === 0 && <p className="notice">There are no expense accounts yet. Add one in the <Link href="/dashboard/accounting/accounts">chart of accounts</Link>.</p>}
        <ErrorNotice message={problem} />
        <div className="form-actions">
          {manager ? <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save settings'}</button> : <span className="muted small">Owners and admins change these settings.</span>}
        </div>
      </form>
      <StripeBalanceCard manager={manager} current={data.settings.connect_account_id || ''} onSaved={load} />
      <div className={s.callout}>
        <span>Commission is worked out from paid invoices. An invoice counts for a partner when it was made from a quote on their deal, or when it is for the deal’s company and dated within the months above. Each invoice pays one partner, the one approved first.</span>
      </div>
    </PartnersPage>
  );
}

// Stripe Connect payouts leave the company's Stripe balance; the payout bills are paid from this cash account
function StripeBalanceCard({ manager, current, onSaved }: { manager: boolean; current: string; onSaved: () => void }) {
  const tenantId = useAccount()?.tenantId;
  const [accounts, setAccounts] = useState<any[] | null>(null);
  const [value, setValue] = useState(current);
  const { busy, run } = useSubmit();
  useEffect(() => { setValue(current); }, [current]);
  useEffect(() => {
    if (!tenantId) return;
    getSupabase().schema('accounting').from('accounts').select('id, code, name').eq('tenant_id', tenantId).eq('is_cash', true).eq('is_active', true).order('code')
      .then(({ data }) => setAccounts(data || []));
  }, [tenantId]);
  const save = () => run(async () => {
    try {
      await rpc('market', 'set_connect_account', { p_account: value || null });
      toast.success(value ? 'Stripe balance account saved' : 'Stripe balance account cleared');
      onSaved();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  return (
    <div className="card">
      <h3 style={{ marginTop: 0 }}>Stripe Connect payouts</h3>
      <p className="muted small" style={{ marginTop: 0 }}>
        When a payout goes to a seller by Stripe transfer, its bill is approved and paid from this account, so your books match your Stripe balance.
        Use the cash or bank account that stands for your Stripe balance (for example “Stripe balance”).
      </p>
      <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
        <label style={{ flex: 1, minWidth: 220 }}>Payouts are paid from
          <select value={value} onChange={(e) => setValue(e.target.value)} disabled={!manager || !accounts}>
            <option value="">{accounts ? 'Choose a cash or bank account' : 'Loading accounts…'}</option>
            {(accounts || []).map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
          </select>
        </label>
        {manager && <button type="button" disabled={busy || value === current} aria-busy={busy || undefined} onClick={save}>Save</button>}
      </div>
      {accounts && accounts.length === 0 && <p className="notice">There are no cash or bank accounts yet. Add one in the <Link href="/dashboard/accounting/accounts">chart of accounts</Link>.</p>}
    </div>
  );
}
