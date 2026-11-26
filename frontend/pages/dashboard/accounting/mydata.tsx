import { useCallback, useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import DirectCredits from '@/components/DirectCredits';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { qrSvgPath } from '@/lib/qr';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Greece AADE myDATA, sent straight to AADE (migration 1116, pages/api/einvoice/mydata.ts). The myDATA user name and
// subscription key go to the server and on into Vault; this screen only sees whether each is set.

type Settings = { afm?: string; branch?: string; series?: string; payment_type?: string; exemption_category?: string; b2b_direct?: boolean };
type Profile = { environment: 'sandbox' | 'production'; status: string; settings: Settings; last_check: { ok: boolean; message: string; at: string } | null; secrets: Record<string, boolean> };
type Submission = { id: string; scheme: string; environment: string; invoice_id: string; number: string; status: string; official_id: string | null; qr: string | null;
  errors: { code: string; message?: string }[]; updated_at: string; customer: string | null; amount: number; currency: string | null };
type Overview = { role: string; is_demo: boolean; profiles: Record<string, Profile>; submissions: Submission[]; credit_notes: any[];
  invoices: { id: string; number: string; customer: string | null; amount: number; currency: string | null; date: string }[] };

const STATUS: Record<string, string> = { valid: 'Accepted (MARK issued)', demo: 'Demo', submitting: 'Sending', rejected: 'Rejected', failed: 'Not sent', cancelled: 'Cancelled' };
const PAYMENT: [string, string][] = [['', 'Automatic (on credit for businesses, cash for retail)'], ['1', 'Domestic bank account'], ['2', 'Foreign bank account'], ['3', 'Cash'], ['4', 'Cheque'], ['5', 'On credit'], ['6', 'Web banking'], ['7', 'Card terminal (POS / e-POS)'], ['8', 'IRIS instant payment']];

function Qr({ text }: { text: string }) {
  const qr = useMemo(() => { try { return qrSvgPath(text); } catch { return null; } }, [text]);
  if (!qr) return null;
  return <svg width={88} height={88} viewBox={`0 0 ${qr.size} ${qr.size}`} role="img" aria-label="myDATA QR code" shapeRendering="crispEdges"><rect width="100%" height="100%" fill="#fff" /><path d={qr.path} fill="#000" /></svg>;
}

export default function MyData() {
  return <AppShell><Screen /></AppShell>;
}

function Screen() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [env, setEnv] = useState<'sandbox' | 'production'>('sandbox');
  const [s, setS] = useState<Settings>({ series: 'A', branch: '0' });
  const [userId, setUserId] = useState('');
  const [key, setKey] = useState('');
  const [pick, setPick] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Overview>('einvoice', 'direct_overview');
      setData(d);
      const p = d.profiles.mydata;
      if (p) { setEnv(p.environment); setS({ series: 'A', branch: '0', ...(p.settings || {}) }); }
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const post = async (path: string, body: Record<string, unknown>) => api.post(path, { tenant: await currentTenantId(), ...body });
  const p = data?.profiles.mydata;
  const canManage = data ? ['owner', 'admin'].includes(data.role) : false;

  const save = () => run(async () => {
    try {
      const afm = String(s.afm || '').replace(/\D/g, '');
      if (!/^\d{9}$/.test(afm)) throw new Error('The ΑΦΜ is 9 digits');
      await rpc('einvoice', 'direct_save_profile', { p_scheme: 'mydata', p_environment: env, p_settings: { ...s, afm } });
      const secrets: Record<string, string> = {};
      if (userId.trim()) secrets.user_id = userId.trim();
      if (key.trim()) secrets.subscription_key = key.trim();
      if (Object.keys(secrets).length) await post('/api/einvoice/direct-secrets', { scheme: 'mydata', secrets });
      setUserId(''); setKey('');
      toast.info('Saved');
      await load();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  const act = (action: 'check' | 'send' | 'cancel', extra: Record<string, string> = {}) => run(async () => {
    try {
      const r: any = await post('/api/einvoice/mydata', { action, ...extra });
      if (action === 'check') r.ok ? toast.info(r.demo ? 'Demo company: nothing is sent' : 'AADE accepted the connection') : toast.error('AADE refused the connection', { detail: `HTTP ${r.status}` });
      else if (r.status === 'accepted') toast.info(`Accepted by AADE: MARK ${r.mark}`);
      else if (r.status === 'demo') toast.info(`Demo: invoice type ${r.type} built, not sent`);
      else if (r.status === 'cancelled') toast.info('Cancelled in myDATA');
      else toast.error('AADE rejected it', { detail: r.errors?.map((e: any) => `${e.code}: ${e.message}`).join(' · ') || '' });
      await load();
    } catch (err: any) { toast.error(action === 'check' ? 'Check failed' : 'Not sent', { detail: err.message }); }
  });

  if (error) return <div className="stack"><AccountingNav /><ErrorNotice message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><AccountingNav /><SkeletonTable /></div>;
  const subs = data.submissions.filter((x) => x.scheme === 'mydata');
  const sentIds = new Set(subs.filter((x) => (x as any).kind !== 'credit' && ['valid', 'demo', 'queued', 'submitting'].includes(x.status)).map((x) => x.invoice_id));

  return (
    <div className="stack">
      <AccountingNav />
      <div className="page-head">
        <div>
          <h1>myDATA (Greece)</h1>
          <p className="muted">Each invoice is sent to AADE and gets a MARK number and QR link.</p>
        </div>
      </div>

      <div className="card" role="note">
        <strong>Business invoices (B2B) may need a certified provider.</strong>
        <p className="muted small">Under Law 5222/2025, B2B e-invoicing became mandatory in 2026 (larger companies first). It may have to go through a certified e-invoicing provider rather than straight from your software. Until you have checked this with AADE or your accountant, Get-ly sends only retail receipts directly and blocks B2B invoices here. Turn on &quot;Send B2B invoices directly&quot; below only if AADE allows it for your company.</p>
      </div>

      <section className="card stack">
        <h3>Your company</h3>
        <div className="form-grid">
          <label>Environment
            <select value={env} disabled={!canManage} onChange={(e) => setEnv(e.target.value as any)}>
              <option value="sandbox">Test (mydataapidev)</option><option value="production">Live</option>
            </select>
          </label>
          <label>ΑΦΜ (tax number)<input value={s.afm || ''} disabled={!canManage} inputMode="numeric" placeholder="123456789" onChange={(e) => setS({ ...s, afm: e.target.value })} /></label>
          <label>Branch (0 = head office)<input value={s.branch || '0'} disabled={!canManage} inputMode="numeric" onChange={(e) => setS({ ...s, branch: e.target.value.replace(/\D/g, '') })} /></label>
          <label>Invoice series<input value={s.series || 'A'} disabled={!canManage} maxLength={50} onChange={(e) => setS({ ...s, series: e.target.value })} /></label>
          <label>How customers pay
            <select value={s.payment_type || ''} disabled={!canManage} onChange={(e) => setS({ ...s, payment_type: e.target.value })}>
              {PAYMENT.map(([v, l]) => <option key={v} value={v}>{l}</option>)}
            </select>
          </label>
          <label>VAT exemption reason for 0% lines (AADE code)<input value={s.exemption_category || ''} disabled={!canManage} inputMode="numeric" placeholder="e.g. 14 for intra-EU supplies" onChange={(e) => setS({ ...s, exemption_category: e.target.value.replace(/\D/g, '') })} /></label>
        </div>
        <label className="check"><input type="checkbox" checked={Boolean((s as any).auto_send)} disabled={!canManage} onChange={(e) => setS({ ...s, auto_send: e.target.checked } as any)} /> Send automatically: every invoice when it is issued, and credit notes against accepted invoices, with retries (to AADE)</label>
        <label className="check"><input type="checkbox" checked={Boolean(s.b2b_direct)} disabled={!canManage} onChange={(e) => setS({ ...s, b2b_direct: e.target.checked })} /> Send B2B invoices directly (only if AADE allows it for your company)</label>
        <h3>myDATA REST API keys</h3>
        <p className="muted small">From your myDATA REST API registration (test keys from the AADE developer registration, live keys from myAADE). Stored encrypted and never shown again. User name: {p?.secrets?.user_id ? 'saved' : 'not added'}. Subscription key: {p?.secrets?.subscription_key ? 'saved' : 'not added'}.</p>
        {canManage && (
          <div className="form-grid">
            <label>User name (aade-user-id)<input autoComplete="off" value={userId} onChange={(e) => setUserId(e.target.value)} /></label>
            <label>Subscription key<input type="password" autoComplete="off" value={key} onChange={(e) => setKey(e.target.value)} /></label>
          </div>
        )}
        {canManage && (
          <div className="row">
            <button className="primary" disabled={busy} onClick={save}>Save</button>
            <button disabled={busy || !p?.settings?.afm} onClick={() => act('check')}>Test connection</button>
          </div>
        )}
        {p?.last_check && <p className={`small ${p.last_check.ok ? 'muted' : 'error'}`}>Last check {formatDate(p.last_check.at)}: {p.last_check.message}</p>}
        {data.is_demo && <p className="muted small">This is a demo company: invoices are built and checked but never sent to AADE.</p>}
      </section>

      <section className="card stack">
        <h3>Send an invoice</h3>
        <div className="row">
          <select value={pick} onChange={(e) => setPick(e.target.value)} aria-label="Invoice to send">
            <option value="">Choose an invoice…</option>
            {data.invoices.filter((i) => !sentIds.has(i.id)).map((i) => <option key={i.id} value={i.id}>{i.number} · {i.customer || 'Retail customer'} · {money(i.amount, i.currency || 'EUR')}</option>)}
          </select>
          <button className="primary" disabled={busy || !pick || !canManage} onClick={() => act('send', { invoice_id: pick })}>Send to myDATA</button>
        </div>
      </section>

      <DirectCredits scheme="mydata" credits={data.credit_notes || []} submissions={subs as any} canManage={canManage} onDone={load} />

      <section className="card stack">
        <h3>Sent invoices</h3>
        {subs.length === 0 ? <p className="muted">Nothing sent yet.</p> : (
          <table className="table">
            <thead><tr><th>Invoice</th><th>Customer</th><th>Status</th><th>MARK</th><th>QR</th><th /></tr></thead>
            <tbody>
              {subs.map((x) => (
                <tr key={x.id}>
                  <td>{x.number}<div className="muted small">{x.environment === 'production' ? 'Live' : 'Test'} · {formatDate(x.updated_at)}</div></td>
                  <td>{x.customer || 'Retail'}</td>
                  <td>{STATUS[x.status] || x.status}{x.errors?.length ? <div className="error small">{x.errors.map((e) => `${e.code}: ${e.message || ''}`).join(' · ')}</div> : null}</td>
                  <td className="small">{x.official_id || '—'}</td>
                  <td>{x.qr && <Qr text={x.qr} />}</td>
                  <td>{x.status === 'valid' && canManage && <button className="small" disabled={busy} onClick={async () => { if ((await confirmDialog(`Cancel ${x.number} in myDATA? This can't be undone.`))) act('cancel', { submission_id: x.id }); }}>Cancel</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>
    </div>
  );
}
