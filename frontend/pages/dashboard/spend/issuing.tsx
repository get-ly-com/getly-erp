import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import k from '@/styles/spend.module.css';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonText } from '@/components/Skeleton';
import SpendNav from '@/components/SpendNav';
import { toast } from '@/components/Toast';
import { currentTenantId, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function CardIssuing() {
  return <AppShell><IssuingApp /></AppShell>;
}

type Connector = { provider: string; mode: 'test' | 'live'; currency: string; is_active: boolean; has_secret: boolean; has_webhook_secret: boolean; publishable_key?: string | null; updated_at: string };
type Decision = { id: string; provider_auth_id: string; amount: number; currency: string; merchant: string | null; merchant_category: string | null; approved: boolean; reason: string | null; created_at: string };
type Data = { connector: Connector | null; policies: { id: string; name: string }[]; recent: Decision[] };

function IssuingApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [tenant, setTenant] = useState('');
  const [form, setForm] = useState({ mode: 'test' as 'test' | 'live', currency: 'USD', secret: '', webhook: '', active: true, publishable: '' });
  const { busy, run } = useSubmit();
  const [openId, setOpenId] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      const d = await rpc<Data>('spend', 'issuing_connector');
      setData(d);
      if (d.connector) setForm((f) => ({ ...f, mode: d.connector!.mode, currency: d.connector!.currency, active: d.connector!.is_active, publishable: d.connector!.publishable_key || '' }));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); currentTenantId().then(setTenant).catch(() => undefined); }, [load]);

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('spend', 'save_issuing_connector', {
          p_mode: form.mode, p_currency: form.currency.toUpperCase(), p_secret: form.secret.trim() || null, p_webhook_secret: form.webhook.trim() || null, p_active: form.active
        });
        // The publishable key (pk_…) lets Stripe show a card's full number in its own secure frames
        if ((form.publishable.trim() || null) !== (data?.connector?.publishable_key || null)) {
          await rpc('spend', 'set_issuing_publishable', { p_key: form.publishable.trim() || null });
        }
        toast.success('Stripe Issuing saved', { detail: form.mode === 'test' ? 'Test mode: no real cards or money' : 'Live mode: real cards' });
        setForm((f) => ({ ...f, secret: '', webhook: '' }));
        await load();
      } catch (err: any) { toast.error('That didn’t save', { detail: err.message }); }
    });
  };

  const remove = () => run(async () => {
    if (!(await confirmDialog('Disconnect Stripe Issuing? Cards already issued keep working in Stripe, but Get-ly will stop approving their purchases.'))) return;
    try {
      await rpc('spend', 'remove_issuing_connector', {});
      toast.success('Stripe Issuing disconnected');
      setForm({ mode: 'test', currency: 'USD', secret: '', webhook: '', active: true, publishable: '' });
      await load();
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Card issuing</h1>
        <p className="muted">Give people virtual company cards with limits. Stripe Issuing, a licensed card issuer, issues the cards on your own Stripe account and charges you per card and per use. Get-ly checks every purchase against your spend policies as it happens.</p>
      </div>
    </div>
  );

  if (error && !data) return <div className="stack"><SpendNav />{head}<ErrorNotice title="Card issuing didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><SpendNav />{head}<div className="card"><SkeletonText lines={6} /></div></div>;

  const c = data.connector;
  const webhookUrl = typeof window !== 'undefined' && tenant ? `${window.location.origin}/api/spend/stripe-webhook/${tenant}` : '';

  return (
    <div className="stack">
      <SpendNav />
      {head}
      {(() => {
        const declined = data.recent.filter((d) => !d.approved).length;
        const issues: ReactNode[] = [];
        if (!c) issues.push(<li key="c">Issuing isn’t connected. Add your Stripe secret key below to start giving out cards.</li>);
        else if (!c.has_webhook_secret) issues.push(<li key="w">No webhook signing secret is saved, so Get-ly can’t check purchases and Stripe uses its default decision. Add it below.</li>);
        if (declined) issues.push(<li key="d"><b>{declined}</b> of the last {data.recent.length} purchases {declined === 1 ? 'was' : 'were'} declined. Check the reasons in Recent decisions.</li>);
        return <>
          <div className="stats">
            <div className="card"><span className="stat-label">Connection</span><span className="stat-value">{!c ? 'Not connected' : c.mode === 'live' ? 'Live' : 'Test mode'}</span></div>
            <div className="card"><span className="stat-label">Approved recently</span><span className="stat-value">{data.recent.length ? `${Math.round(((data.recent.length - declined) / data.recent.length) * 100)}%` : '—'}</span><span className="muted">of {data.recent.length} purchases</span></div>
          </div>
          {issues.length > 0 && <div className={`card ${k.attention}`} role="note" aria-label="Needs attention"><strong>Needs attention</strong><ul>{issues}</ul></div>}
        </>;
      })()}
      <form className="card" onSubmit={save}>
        <h2>Stripe account {c && <span className={`badge ${c.mode === 'live' ? 'approved' : 'pending'}`}>{c.mode === 'live' ? 'Live' : 'Test mode'}</span>}</h2>
        <p className="muted small">Turn on Issuing in your Stripe dashboard first. Keys are stored encrypted and only our server reads them. Leave a key box empty to keep the saved one.</p>
        <div className="form-grid">
          <label>Mode
            <select value={form.mode} onChange={(e) => setForm({ ...form, mode: e.target.value as 'test' | 'live' })}>
              <option value="test">Test (no real cards)</option><option value="live">Live</option>
            </select>
          </label>
          <label>Card currency<input required maxLength={3} pattern="[A-Za-z]{3}" value={form.currency} onChange={(e) => setForm({ ...form, currency: e.target.value.toUpperCase() })} /></label>
          <label>Secret key {c?.has_secret && <span className="muted small">(saved)</span>}
            <input type="password" autoComplete="off" placeholder={`sk_${form.mode}_…`} value={form.secret} onChange={(e) => setForm({ ...form, secret: e.target.value })} />
          </label>
          <label>Webhook signing secret {c?.has_webhook_secret && <span className="muted small">(saved)</span>}
            <input type="password" autoComplete="off" placeholder="whsec_…" value={form.webhook} onChange={(e) => setForm({ ...form, webhook: e.target.value })} />
          </label>
          <label>Publishable key {c?.publishable_key && <span className="muted small">(saved)</span>}
            <input autoComplete="off" spellCheck={false} placeholder={`pk_${form.mode}_…`} value={form.publishable} onChange={(e) => setForm({ ...form, publishable: e.target.value })} />
            <span className="muted small">Needed for Reveal: Stripe uses it to show a card’s full number in its own secure display. It’s public, so it’s fine to keep here.</span>
          </label>
          <label className="check"><input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} /> Switched on</label>
        </div>
        {webhookUrl && (
          <p className="small">In Stripe, add a webhook endpoint at <code>{webhookUrl}</code> with the events <code>issuing_authorization.request</code> and <code>issuing_transaction.created</code>, then paste its signing secret above. Without it, Get-ly can’t approve purchases and they fall back to your Stripe default.</p>
        )}
        <div className="form-actions">
          {c && <button type="button" className="danger" disabled={busy} onClick={remove}>Disconnect</button>}
          <button className="primary" disabled={busy}>Save</button>
        </div>
      </form>

      <div className="card">
        <h2>How purchases are checked</h2>
        <ul className="small">
          <li>Each card can have a per-purchase limit and a monthly limit. Stripe enforces them too.</li>
          <li>Link a card to a spend policy and it only works at shops in that policy’s category (for example hotels or restaurants), and the policy’s per-item or daily limit applies.</li>
          <li>Frozen and cancelled cards are declined. If our check fails or is slow, the purchase is declined.</li>
          <li>Each charge lands in Transactions to match with a receipt and post, like an imported statement.</li>
        </ul>
        <p className="muted small">Showing the full card number needs Stripe’s secure card display (Issuing Elements), which isn’t built yet. Card holders can see their number in Stripe’s own tools for now.</p>
      </div>

      <div className="card table-wrap">
        <h2>Recent decisions</h2>
        {data.recent.length === 0 ? <EmptyState compact icon="money" title="No card purchases yet" line="Purchase checks show here as they happen." /> : (
          <table>
            <thead><tr><th>When</th><th>Merchant</th><th className="num">Amount</th><th>Decision</th></tr></thead>
            <tbody>
              {data.recent.map((d) => (
                <tr key={d.id} tabIndex={0} style={{ cursor: 'pointer' }} aria-label={`Open decision for ${d.merchant || 'unknown merchant'}`} onClick={(e) => { if (!(e.target as HTMLElement).closest('button, a, input, select')) { setOpenId(d.id); } }} onKeyDown={(e) => { if ((e.key === 'Enter' || e.key === ' ') && e.target === e.currentTarget) { e.preventDefault(); setOpenId(d.id); } }}>
                  <td>{new Date(d.created_at).toLocaleString()}</td>
                  <td>{d.merchant || 'Unknown'} <span className="muted small">{d.merchant_category?.replace(/_/g, ' ')}</span></td>
                  <td className="num">{new Intl.NumberFormat(undefined, { style: 'currency', currency: d.currency.toUpperCase() }).format(Number(d.amount))}</td>
                  <td><span className={`badge ${d.approved ? 'approved' : 'rejected'}`}>{d.approved ? 'Approved' : 'Declined'}</span> {d.reason && <span className="muted small">{d.reason}</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {(() => {
        const open = data.recent.find((d) => d.id === openId) || null;
        return (
          <Drawer open={!!open} title={open?.merchant || 'Unknown merchant'} subtitle={open ? new Date(open.created_at).toLocaleString() : undefined} onClose={() => setOpenId(null)}
            footer={<a className="button" href="/dashboard/spend/transactions">See transactions</a>}>
            {open && (
              <dl className="stack">
                <div><dt className="stat-label">Amount</dt><dd className="stat-value">{new Intl.NumberFormat(undefined, { style: 'currency', currency: open.currency.toUpperCase() }).format(Number(open.amount))}</dd></div>
                <div><dt className="stat-label">Decision</dt><dd><span className={`badge ${open.approved ? 'approved' : 'rejected'}`}>{open.approved ? 'Approved' : 'Declined'}</span></dd></div>
                {open.reason && <div><dt className="stat-label">Reason</dt><dd>{open.reason}</dd></div>}
                <div><dt className="stat-label">Shop category</dt><dd>{open.merchant_category?.replace(/_/g, ' ') || '—'}</dd></div>
                <div><dt className="stat-label">Stripe reference</dt><dd className="small">{open.provider_auth_id}</dd></div>
              </dl>
            )}
          </Drawer>
        );
      })()}
    </div>
  );
}
