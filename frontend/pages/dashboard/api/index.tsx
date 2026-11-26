import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { CodeBlock, IntegrationsLoading, OnlyManagers, ShowOnce, dateTime } from '@/components/IntegrationsNav';
import { api } from '@/lib/api';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/settings.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Developer API console: usage, charges, keys and spend limit in one place
export default function DeveloperApi() {
  return <AppShell><Console /></AppShell>;
}

const usd = (cents: number | string | null | undefined) =>
  `$${(Number(cents || 0) / 100).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
const n = (v: number | string) => Number(v || 0).toLocaleString();
const monthName = (d: string) => new Date(`${d}T00:00:00Z`).toLocaleString(undefined, { month: 'long', year: 'numeric', timeZone: 'UTC' });

type Tab = 'overview' | 'keys' | 'billing' | 'quickstart';

function Console() {
  const [tab, setTab] = useState<Tab>('overview');
  const [overview, setOverview] = useState<any>(null);
  const [billing, setBilling] = useState<any>(null);
  const [payment, setPayment] = useState<any>(null);
  const [error, setError] = useState('');
  const router = useRouter();

  useEffect(() => {
    if (!router.isReady) return;
    if (router.query.tab === 'billing') setTab('billing');
    if (router.query.card === 'added') toast.success('Card saved', { detail: 'API usage past the free tier will be charged to it monthly.' });
  }, [router.isReady]);

  const load = async () => {
    try {
      const [o, b, p] = await Promise.all([api.get('/api/integration/overview'), api.get('/api/integration/api-billing').catch(() => null),
        api.get('/api/integration/api-billing/payment').catch(() => null)]);
      setOverview(o);
      setBilling(b);
      setPayment(p);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const head = (
    <div className="page-head">
      <div>
        <h1>Developer API</h1>
        <p className="muted">Pay only for what you use. Keys, usage, charges and limits for the Get-ly API.</p>
      </div>
      <a className="button" href="https://api.get-ly.com" target="_blank" rel="noreferrer"><Icon name="external" size={15} />API docs</a>
    </div>
  );

  if (!overview) return <div className="stack">{head}{error ? <ErrorNotice message={error} onRetry={() => load()} /> : <IntegrationsLoading />}</div>;
  if (!overview.is_manager) return <div className="stack">{head}<OnlyManagers /></div>;

  return (
    <div className="stack">
      {head}
      <ErrorNotice message={error} onRetry={() => load()} />
      <div className="tabs" role="tablist">
        {(['overview', 'keys', 'billing', 'quickstart'] as Tab[]).map((t) => (
          <button key={t} role="tab" aria-selected={tab === t} className={tab === t ? 'active' : ''} onClick={() => setTab(t)}>
            {{ overview: 'Usage', keys: 'API keys', billing: payment?.billing_live ? 'Billing & limits' : 'Plan & limits', quickstart: 'Quickstart' }[t]}
          </button>
        ))}
      </div>
      {tab === 'overview' && <Usage billing={billing} live={Boolean(payment?.billing_live)} />}
      {tab === 'keys' && <Keys overview={overview} billing={billing} reload={load} setError={setError} />}
      {tab === 'billing' && !payment?.billing_live && <FreePlan billing={billing} />}
      {tab === 'billing' && payment?.billing_live && <BillingTab billing={billing} payment={payment} reload={load} setError={setError} />}
      {tab === 'quickstart' && <Quickstart />}
    </div>
  );
}

function Usage({ billing, live }: { billing: any; live: boolean }) {
  const [openKey, setOpenKey] = useState<any>(null);
  if (!billing) return <p className="muted">Usage isn’t available yet. Try again in a moment.</p>;
  const m = billing.month;
  const p = billing.prices;
  const cap = billing.spend_limit_cents;
  const max = Math.max(1, ...billing.daily.map((d: any) => Number(d.reads) + Number(d.writes) + Number(d.refused)));
  const freeReadsLeft = Math.max(p.free_reads - Number(m.reads), 0);
  if (!live) {
    const bar = (used: number, cap: number) => (
      <div style={{ height: 6, borderRadius: 3, background: 'var(--sunken)', marginTop: 8 }}>
        <div style={{ width: `${Math.min(100, (used / cap) * 100)}%`, height: '100%', borderRadius: 3, background: used >= cap ? 'var(--danger)' : 'var(--accent)' }} />
      </div>
    );
    return (
      <>
        <p className="notice" role="status">Free plan (beta). The API is free up to the monthly limits below. Paid usage-based plans are coming, and you will be told before anything is charged.</p>
        <div className="stats">
          <div className="card"><span className="stat-label muted">Reads this month</span><span className="stat-value">{n(m.reads)} <small className="muted">/ {n(p.free_reads)}</small></span>{bar(Number(m.reads), p.free_reads)}</div>
          <div className="card"><span className="stat-label muted">Writes this month</span><span className="stat-value">{n(m.writes)} <small className="muted">/ {n(p.free_writes)}</small></span>{bar(Number(m.writes), p.free_writes)}</div>
          <div className="card"><span className="stat-label muted">Refused calls</span><span className="stat-value">{n(m.refused)}</span><span className="muted">Limits reset on the 1st (UTC)</span></div>
        </div>
        <DailyChart billing={billing} max={max} />
      </>
    );
  }
  return (
    <>
      <div className="stats">
        <div className="card"><span className="stat-label muted">Charges this month</span><span className="stat-value">{usd(m.cost_cents)}</span><span className="muted">Projected {usd(m.projected_cents)}</span></div>
        <div className="card"><span className="stat-label muted">Read calls</span><span className="stat-value">{n(m.reads)}</span><span className="muted">{freeReadsLeft > 0 ? `${n(freeReadsLeft)} free left` : `${usd(p.read_cents_per_1000)} per 1,000`}</span></div>
        <div className="card"><span className="stat-label muted">Write calls</span><span className="stat-value">{n(m.writes)}</span><span className="muted">{n(p.free_writes)} free, then {usd(p.write_cents_per_1000)} per 1,000</span></div>
        <div className="card"><span className="stat-label muted">Spend limit</span><span className="stat-value">{cap === null ? 'None' : usd(cap)}</span><span className="muted">{cap === null ? 'Set one under Billing' : `${Math.min(100, Math.round((Number(m.cost_cents) / Math.max(cap, 1)) * 100))}% used`}</span></div>
      </div>
      <div className="card">
        <h2>Calls, last 30 days</h2>
        <div role="img" aria-label={`Daily API calls for the last 30 days: ${n(billing.daily.reduce((t: number, d: any) => t + Number(d.reads) + Number(d.writes), 0))} billable, ${n(billing.daily.reduce((t: number, d: any) => t + Number(d.refused), 0))} refused`} style={{ display: 'flex', alignItems: 'flex-end', gap: 3, height: 160, marginTop: 12 }}>
          {billing.daily.map((d: any) => {
            const ok = Number(d.reads) + Number(d.writes);
            const bad = Number(d.refused);
            return (
              <div key={d.day} title={`${d.day}: ${n(d.reads)} reads, ${n(d.writes)} writes, ${n(bad)} refused`}
                style={{ flex: 1, display: 'flex', flexDirection: 'column', justifyContent: 'flex-end', height: '100%' }}>
                <div style={{ height: `${(bad / max) * 100}%`, background: 'var(--danger)', borderRadius: '3px 3px 0 0', opacity: 0.7 }} />
                <div style={{ height: `${(ok / max) * 100}%`, minHeight: ok ? 2 : 0, background: 'var(--accent)', borderRadius: bad ? 0 : '3px 3px 0 0' }} />
              </div>
            );
          })}
        </div>
        <p className="muted small" style={{ marginBottom: 0 }}>Billable calls in colour, refused calls (never charged) in red. Times are UTC.</p>
      </div>
      <div className="card table-wrap">
        <h2 style={{ padding: '0 0 8px' }}>Usage by key this month</h2>
        <table>
          <thead><tr><th>Key</th><th className="num">Reads</th><th className="num">Writes</th><th>Last used</th></tr></thead>
          <tbody>
            {billing.keys.length === 0 && <tr><td colSpan={4} className="empty">No keys yet. <Link href="/dashboard/integrations/keys">Make an API key</Link> to start calling the API.</td></tr>}
            {billing.keys.map((k: any) => (
              <tr key={k.id} tabIndex={0} style={{ cursor: 'pointer' }} aria-label={`Open usage for ${k.name}`}
                onClick={() => setOpenKey(k)} onKeyDown={(e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setOpenKey(k); } }}><td><strong>{k.name}</strong> <code className="muted">{k.prefix}…</code>{k.revoked_at && <span className="badge cancelled" style={{ marginLeft: 6 }}>Revoked</span>}</td>
                <td className="num">{n(k.reads)}</td><td className="num">{n(k.writes)}</td><td>{k.last_used_at ? dateTime(k.last_used_at) : 'Never'}</td></tr>
            ))}
          </tbody>
        </table>
      </div>
      <Drawer open={!!openKey} title={openKey?.name} subtitle={openKey ? `${openKey.prefix}…` : ''} onClose={() => setOpenKey(null)}
        footer={<Link className="button primary" href="/dashboard/integrations/keys">See the request log</Link>}>
        {openKey && (
          <dl className="stack">
            <div><dt className="muted small">Status</dt><dd>{openKey.revoked_at ? 'Revoked' : 'Active'}</dd></div>
            <div><dt className="muted small">Reads this month</dt><dd>{n(openKey.reads)}</dd></div>
            <div><dt className="muted small">Writes this month</dt><dd>{n(openKey.writes)}</dd></div>
            <div><dt className="muted small">Last used</dt><dd>{openKey.last_used_at ? dateTime(openKey.last_used_at) : 'Never'}</dd></div>
          </dl>
        )}
      </Drawer>
    </>
  );
}

function Keys({ overview, billing, reload, setError }: { overview: any; billing: any; reload: () => Promise<void>; setError: (e: string) => void }) {
  const [name, setName] = useState('');
  const [scope, setScope] = useState<'read' | 'write'>('read');
  const [created, setCreated] = useState<{ name: string; key: string; scope: string } | null>(null);
  const { busy, run } = useSubmit();
  const usage = Object.fromEntries((billing?.keys || []).map((k: any) => [k.id, k]));

  const create = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await api.post('/api/integration/api-keys/scoped', { name, scope });
        setCreated({ name, key: result.key, scope });
        setName('');
        await reload();
      } catch (err: any) { setError(err.message); }
    });
  };
  const revoke = (row: any) => run(async () => {
    if (!(await confirmDialog(`Revoke ${row.name}? Anything using it stops working straight away.`))) return;
    try {
      await api.delete(`/api/integration/api-keys/${row.id}`);
      await reload();
      toast.success('Key revoked', { detail: `${row.name} no longer works.` });
    } catch (err: any) { setError(err.message); }
  });

  return (
    <>
      <div className="card">
        <div className={s.section}>
          <div className={s.sectionText}>
            <h2>Create a secret key</h2>
            <p>Use it from your server only, never in a browser or app. It is shown once. Calls made with it are billed to this company.</p>
          </div>
          <form className={s.inline} onSubmit={create}>
            <label>Name<input placeholder="Like Production server" required maxLength={80} value={name} onChange={(e) => setName(e.target.value)} /></label>
            <label style={{ flex: '0 0 auto' }}>Permissions
              <select value={scope} onChange={(e) => setScope(e.target.value as 'read' | 'write')}>
                <option value="read">Read only</option>
                <option value="write">Read and write</option>
              </select>
            </label>
            <button className="primary" disabled={busy}><Icon name="plus" size={16} />Create key</button>
          </form>
        </div>
      </div>
      <p className="sr-only" role="status" aria-live="polite">{overview.api_keys.filter((k: any) => !k.revoked_at).length} active keys of {overview.api_keys.length}</p>
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Name</th><th>Key</th><th>Permissions</th><th className="num">Calls this month</th><th>Last used</th><th>Status</th><th /></tr></thead>
          <tbody>
            {overview.api_keys.length === 0 && <tr><td colSpan={7}><EmptyState compact icon="integrations" title="No API keys yet" line="Create one above to start calling the API." /></td></tr>}
            {overview.api_keys.map((row: any) => (
              <tr key={row.id}>
                <td><strong>{row.name}</strong>{row.created_by && <div className="muted">{row.created_by}</div>}</td>
                <td><code>{row.prefix}…</code></td>
                <td>{row.scope === 'write' ? 'Read and write' : 'Read only'}</td>
                <td className="num">{n(usage[row.id]?.calls || 0)}</td>
                <td>{row.last_used_at ? dateTime(row.last_used_at) : 'Never'}</td>
                <td>{row.revoked_at ? <span className="badge cancelled">Revoked</span> : <span className="badge active">Active</span>}</td>
                <td><div className="row-actions">
                  <Link className="button small" href="/dashboard/integrations/keys">Log</Link>
                  {!row.revoked_at && <button className="small ghost danger" disabled={busy} onClick={() => revoke(row)}>Revoke</button>}
                </div></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {created && (
        <ShowOnce title={`Secret key: ${created.name}`} value={created.key}
          note="Store it in your server's environment, like a password. Only a hashed copy is kept, so it can't be shown again."
          onClose={() => setCreated(null)} />
      )}
    </>
  );
}

function BillingTab({ billing, payment, reload, setError }: { billing: any; payment: any; reload: () => Promise<void>; setError: (e: string) => void }) {
  const [limit, setLimit] = useState(billing?.spend_limit_cents == null ? '' : String(billing.spend_limit_cents / 100));
  const [alert, setAlert] = useState(String(billing?.alert_percent ?? 80));
  const { busy, run } = useSubmit();
  if (!billing) return <p className="muted">Billing isn’t available yet. Try again in a moment.</p>;
  const p = billing.prices;
  const charges: any[] = payment?.charges || [];
  const chargeOf = (month: string) => charges.find((c) => String(c.month).slice(0, 10) === String(month).slice(0, 10));

  const goStripe = (path: string) => run(async () => {
    try {
      const { url } = await api.post(path, {});
      window.location.href = url;
    } catch (err: any) { setError(err.message); }
  });

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await api.put('/api/integration/api-billing', { spend_limit_cents: limit.trim() === '' ? null : Math.round(Number(limit) * 100), alert_percent: Number(alert) });
        await reload();
        toast.success('Billing settings saved');
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <>
      <div className="card">
        <div className={s.section}>
          <div className={s.sectionText}><h2>Payment method</h2><p>Usage past the free tier is charged to this card on the 1st of each month. Cards are stored by Stripe, never by Get-ly.</p></div>
          <div className={s.sectionBody}>
            {payment?.card ? (
              <div className={s.row}>
                <Icon name="money" size={18} />
                <div className={s.rowText}><strong style={{ textTransform: 'capitalize' }}>{payment.card.brand} •••• {payment.card.last4}</strong><span>Expires {payment.card.exp}</span></div>
                <div className={s.rowActions}>
                  <button className="small" disabled={busy} onClick={() => goStripe('/api/integration/api-billing/portal')}>Manage in Stripe</button>
                  <button className="small ghost" disabled={busy} onClick={() => goStripe('/api/integration/api-billing/card')}>Replace card</button>
                </div>
              </div>
            ) : payment?.ready ? (
              <div><button className="primary" disabled={busy} onClick={() => goStripe('/api/integration/api-billing/card')}><Icon name="plus" size={16} />Add a card</button></div>
            ) : (
              <p className="muted">Card payments are being switched on. Until then, API usage is free.</p>
            )}
            {charges.some((c) => c.status === 'failed') && <p className="error">Your last API bill couldn’t be charged, so the API is paused. Replace the card to retry.</p>}
          </div>
        </div>
        <div className={s.section}>
          <div className={s.sectionText}><h2>Pricing</h2><p>Pay as you go. No monthly fee, no commitment. Refused calls (4xx, 5xx) are never charged.</p></div>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Call</th><th className="num">Free each month</th><th className="num">Then</th></tr></thead>
              <tbody>
                <tr><td>Read (GET)</td><td className="num">{n(p.free_reads)}</td><td className="num">{usd(p.read_cents_per_1000)} / 1,000</td></tr>
                <tr><td>Write (POST)</td><td className="num">{n(p.free_writes)}</td><td className="num">{usd(p.write_cents_per_1000)} / 1,000</td></tr>
              </tbody>
            </table>
          </div>
        </div>
        <div className={s.section}>
          <div className={s.sectionText}><h2>Monthly spend limit</h2><p>When this month's charges reach the limit, calls return 402 until you raise it or the month resets (UTC). Leave empty for no limit.</p></div>
          <form className={s.inline} onSubmit={save}>
            <label>Limit (USD)<input type="number" min="0" step="1" placeholder="No limit" value={limit} onChange={(e) => setLimit(e.target.value)} /></label>
            <label style={{ flex: '0 0 auto' }}>Warn at
              <select value={alert} onChange={(e) => setAlert(e.target.value)}>{[50, 75, 80, 90, 100].map((v) => <option key={v} value={v}>{v}%</option>)}</select>
            </label>
            <button className="primary" disabled={busy}>Save</button>
          </form>
        </div>
      </div>
      <div className="card table-wrap">
        <h2 style={{ padding: '0 0 8px' }}>Statements</h2>
        <table>
          <thead><tr><th>Month</th><th className="num">Reads</th><th className="num">Writes</th><th className="num">Amount</th><th>Status</th></tr></thead>
          <tbody>
            <tr><td><strong>{monthName(billing.month.start)}</strong></td><td className="num">{n(billing.month.reads)}</td><td className="num">{n(billing.month.writes)}</td><td className="num">{usd(billing.month.cost_cents)}</td><td><span className="badge">Current</span></td></tr>
            {billing.invoices.map((i: any) => (
              <tr key={i.month}><td>{monthName(i.month)}</td><td className="num">{n(i.reads)}</td><td className="num">{n(i.writes)}</td><td className="num">{usd(i.cost_cents)}</td>
                <td><ChargeStatus cost={i.cost_cents} charge={chargeOf(i.month)} /></td></tr>
            ))}
          </tbody>
        </table>
      </div>
    </>
  );
}

function Quickstart() {
  return (
    <div className="card stack">
      <h2>Make your first call</h2>
      <p className="muted">Create a key under API keys, then:</p>
      <CodeBlock value={`curl https://api.get-ly.com/api/v1/contacts?limit=5 \\\n  -H "Authorization: Bearer gk_your_key"`} />
      <CodeBlock value={`const res = await fetch('https://api.get-ly.com/api/v1/leads', {\n  method: 'POST',\n  headers: { Authorization: 'Bearer ' + process.env.GETLY_API_KEY, 'Content-Type': 'application/json' },\n  body: JSON.stringify({ name: 'Ada Lovelace', email: 'ada@example.com' })\n});`} />
      <p className="muted">Full reference, errors and rate limits: <a href="https://api.get-ly.com" target="_blank" rel="noreferrer">api.get-ly.com</a> · <Link href="/dashboard/integrations/api">in-app guide</Link></p>
    </div>
  );
}

function ChargeStatus({ cost, charge }: { cost: any; charge: any }) {
  if (Number(cost) === 0) return <span className="badge active">Free</span>;
  if (!charge) return <span className="badge">Due</span>;
  const label = { paid: 'Paid', failed: 'Failed', pending: 'Processing', waived: 'Waived' }[charge.status as string] || charge.status;
  const tone = charge.status === 'paid' ? 'active' : charge.status === 'failed' ? 'failed' : '';
  return (
    <>
      <span className={`badge ${tone}`} title={charge.error || ''}>{label}</span>
      {charge.hosted_invoice_url && <a style={{ marginLeft: 8 }} href={charge.hosted_invoice_url} target="_blank" rel="noreferrer">Invoice</a>}
    </>
  );
}

function DailyChart({ billing, max }: { billing: any; max: number }) {
  return (
    <div className="card">
      <h2>Calls, last 30 days</h2>
      <div role="img" aria-label={`Daily API calls for the last 30 days: ${n(billing.daily.reduce((t: number, d: any) => t + Number(d.reads) + Number(d.writes), 0))} billable, ${n(billing.daily.reduce((t: number, d: any) => t + Number(d.refused), 0))} refused`} style={{ display: 'flex', alignItems: 'flex-end', gap: 3, height: 160, marginTop: 12 }}>
        {billing.daily.map((d: any) => {
          const ok = Number(d.reads) + Number(d.writes);
          const bad = Number(d.refused);
          return (
            <div key={d.day} title={`${d.day}: ${n(d.reads)} reads, ${n(d.writes)} writes, ${n(bad)} refused`}
              style={{ flex: 1, display: 'flex', flexDirection: 'column', justifyContent: 'flex-end', height: '100%' }}>
              <div style={{ height: `${(bad / max) * 100}%`, background: 'var(--danger)', borderRadius: '3px 3px 0 0', opacity: 0.7 }} />
              <div style={{ height: `${(ok / max) * 100}%`, minHeight: ok ? 2 : 0, background: 'var(--accent)', borderRadius: bad ? 0 : '3px 3px 0 0' }} />
            </div>
          );
        })}
      </div>
      <p className="muted small" style={{ marginBottom: 0 }}>Successful calls in colour, refused calls in red. Times are UTC.</p>
    </div>
  );
}

function FreePlan({ billing }: { billing: any }) {
  if (!billing) return <p className="muted">Plan details are not available yet. Try again in a moment.</p>;
  const p = billing.prices;
  return (
    <div className="card">
      <div className={s.section}>
        <div className={s.sectionText}><h2>Free plan (beta)</h2><p>No card needed and nothing is charged. When a limit is reached, calls get 429 until the 1st of next month (UTC).</p></div>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Limit</th><th className="num">Free plan</th></tr></thead>
            <tbody>
              <tr><td>Reads (GET) per month</td><td className="num">{n(p.free_reads)}</td></tr>
              <tr><td>Writes (POST) per month</td><td className="num">{n(p.free_writes)}</td></tr>
              <tr><td>Calls per minute, per key</td><td className="num">60</td></tr>
              <tr><td>Active keys per company</td><td className="num">20</td></tr>
            </tbody>
          </table>
        </div>
      </div>
      <div className={s.section}>
        <div className={s.sectionText}><h2>Coming soon: pay as you go</h2><p>The same free allowance every month, then {usd(p.read_cents_per_1000)} per 1,000 reads and {usd(p.write_cents_per_1000)} per 1,000 writes. Need higher limits now? <a href="mailto:developers@get-ly.com">developers@get-ly.com</a></p></div>
      </div>
    </div>
  );
}
