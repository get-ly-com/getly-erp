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

// Spain VERI*FACTU, sent straight to the AEAT (migration 1115, pages/api/einvoice/verifactu.ts). The company's
// certificate (.p12/.pfx) and its password go to the server and on into Vault; this screen only sees whether each is set.

type Settings = { nif?: string; legal_name?: string; seal?: boolean; exempt_cause?: string; allow_simplified?: boolean };
type Profile = { environment: 'sandbox' | 'production'; status: string; settings: Settings; last_check: { ok: boolean; message: string; at: string } | null; secrets: Record<string, boolean> };
type Submission = { id: string; scheme: string; environment: string; invoice_id: string; number: string; status: string; official_id: string | null; qr: string | null;
  errors: { code: string; message?: string; plain?: string }[]; updated_at: string; customer: string | null; amount: number; currency: string | null };
type Overview = { role: string; is_demo: boolean; profiles: Record<string, Profile>; submissions: Submission[]; credit_notes: any[];
  invoices: { id: string; number: string; customer: string | null; amount: number; currency: string | null; date: string }[] };

const STATUS: Record<string, string> = { valid: 'Accepted', demo: 'Demo', submitting: 'Sending', rejected: 'Rejected', failed: 'Not sent', cancelled: 'Cancelled' };
const EXEMPT: [string, string][] = [['E1', 'E1 – exempt under article 20 (health, education, finance…)'], ['E2', 'E2 – exports (article 21)'], ['E5', 'E5 – deliveries to EU businesses (article 25)'], ['E6', 'E6 – other exemptions']];

function Qr({ text }: { text: string }) {
  const qr = useMemo(() => { try { return qrSvgPath(text); } catch { return null; } }, [text]);
  if (!qr) return null;
  return (
    <figure style={{ margin: 0, textAlign: 'center', width: 112 }}>
      <svg width={96} height={96} viewBox={`0 0 ${qr.size} ${qr.size}`} role="img" aria-label="VERI*FACTU QR code" shapeRendering="crispEdges"><rect width="100%" height="100%" fill="#fff" /><path d={qr.path} fill="#000" /></svg>
      <figcaption className="small">VERI*FACTU</figcaption>
    </figure>
  );
}

export default function Verifactu() {
  return <AppShell><Screen /></AppShell>;
}

function Screen() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [env, setEnv] = useState<'sandbox' | 'production'>('sandbox');
  const [s, setS] = useState<Settings>({ exempt_cause: 'E1' });
  const [password, setPassword] = useState('');
  const [pfx, setPfx] = useState('');
  const [pick, setPick] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Overview>('einvoice', 'direct_overview');
      setData(d);
      const p = d.profiles.verifactu;
      if (p) { setEnv(p.environment); setS({ exempt_cause: 'E1', ...(p.settings || {}) }); }
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const post = async (path: string, body: Record<string, unknown>) => api.post(path, { tenant: await currentTenantId(), ...body });
  const p = data?.profiles.verifactu;
  const canManage = data ? ['owner', 'admin'].includes(data.role) : false;

  const onFile = (file: File | undefined) => {
    if (!file) return;
    if (file.size > 14000) { toast.error('That file is too big for a certificate', { detail: 'Upload the .p12 or .pfx file only.' }); return; }
    const reader = new FileReader();
    reader.onload = () => { const b = String(reader.result || ''); setPfx(b.slice(b.indexOf(',') + 1)); };
    reader.readAsDataURL(file);
  };

  const save = () => run(async () => {
    try {
      const nif = String(s.nif || '').toUpperCase().replace(/[^A-Z0-9]/g, '');
      if (!/^[A-Z0-9]{9}$/.test(nif)) throw new Error('The NIF is 9 letters or digits, like B12345678');
      await rpc('einvoice', 'direct_save_profile', { p_scheme: 'verifactu', p_environment: env, p_settings: { ...s, nif } });
      const secrets: Record<string, string> = {};
      if (pfx) secrets.cert_pfx = pfx;
      if (password) secrets.cert_password = password;
      if (Object.keys(secrets).length) await post('/api/einvoice/direct-secrets', { scheme: 'verifactu', secrets });
      setPfx(''); setPassword('');
      toast.info('Saved');
      await load();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  const act = (action: 'check' | 'send' | 'cancel', invoice_id?: string) => run(async () => {
    try {
      const r: any = await post('/api/einvoice/verifactu', { action, invoice_id });
      if (action === 'check') toast.info(r.demo ? 'Demo company: nothing is sent' : 'Certificate loaded and hash checks passed');
      else if (r.status === 'accepted' || r.status === 'demo') toast.info(action === 'cancel' ? 'Cancellation accepted' : r.status === 'demo' ? 'Demo: record built, not sent' : `Accepted by the AEAT${r.state === 'AceptadoConErrores' ? ' with warnings' : ''}`);
      else toast.error('The AEAT rejected it', { detail: r.errors?.[0]?.message || r.state || '' });
      await load();
    } catch (err: any) { toast.error(action === 'check' ? 'Check failed' : 'Not sent', { detail: err.message }); }
  });

  if (error) return <div className="stack"><AccountingNav /><ErrorNotice message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><AccountingNav /><SkeletonTable /></div>;
  const subs = data.submissions.filter((x) => x.scheme === 'verifactu');
  const sentIds = new Set(subs.filter((x) => (x as any).kind !== 'credit' && ['valid', 'demo', 'queued', 'submitting'].includes(x.status)).map((x) => x.invoice_id));

  return (
    <div className="stack">
      <AccountingNav />
      <div className="page-head">
        <div>
          <h1>VERI*FACTU (Spain)</h1>
          <p className="muted">Each invoice is chained to the one before and sent to the Agencia Tributaria as it is issued. Required from 1 January 2027 for companies paying corporate tax, and 1 July 2027 for everyone else.</p>
        </div>
      </div>

      <section className="card stack">
        <h3>Your company</h3>
        <div className="form-grid">
          <label>Environment
            <select value={env} disabled={!canManage} onChange={(e) => setEnv(e.target.value as any)}>
              <option value="sandbox">Test (AEAT pre-production)</option><option value="production">Live</option>
            </select>
          </label>
          <label>NIF<input value={s.nif || ''} disabled={!canManage} placeholder="B12345678" onChange={(e) => setS({ ...s, nif: e.target.value })} /></label>
          <label>Legal name<input value={s.legal_name || ''} disabled={!canManage} onChange={(e) => setS({ ...s, legal_name: e.target.value })} /></label>
          <label>Exempt lines are
            <select value={s.exempt_cause || 'E1'} disabled={!canManage} onChange={(e) => setS({ ...s, exempt_cause: e.target.value })}>
              {EXEMPT.map(([v, l]) => <option key={v} value={v}>{l}</option>)}
            </select>
          </label>
        </div>
        <label className="check"><input type="checkbox" checked={Boolean(s.allow_simplified)} disabled={!canManage} onChange={(e) => setS({ ...s, allow_simplified: e.target.checked })} /> Send invoices to customers without a NIF as simplified invoices (F2)</label>
        <label className="check"><input type="checkbox" checked={Boolean((s as any).auto_send)} disabled={!canManage} onChange={(e) => setS({ ...s, auto_send: e.target.checked } as any)} /> Send automatically: every invoice when it is issued, and credit notes against accepted invoices, with retries (to the AEAT)</label>
        <label className="check"><input type="checkbox" checked={Boolean(s.seal)} disabled={!canManage} onChange={(e) => setS({ ...s, seal: e.target.checked })} /> My certificate is a seal certificate (certificado de sello)</label>
        <h3>Certificate</h3>
        <p className="muted small">The AEAT identifies your company by its electronic certificate (FNMT or another qualified certificate). It is stored encrypted and never shown again. Certificate: {p?.secrets?.cert_pfx ? 'saved' : 'not added'}. Password: {p?.secrets?.cert_password ? 'saved' : 'not added'}.</p>
        {canManage && (
          <div className="form-grid">
            <label>Certificate file (.p12 or .pfx)<input type="file" accept=".p12,.pfx,application/x-pkcs12" onChange={(e) => onFile(e.target.files?.[0])} /></label>
            <label>Certificate password<input type="password" autoComplete="off" value={password} onChange={(e) => setPassword(e.target.value)} /></label>
          </div>
        )}
        {canManage && (
          <div className="row">
            <button className="primary" disabled={busy} onClick={save}>Save</button>
            <button disabled={busy || !p?.settings?.nif} onClick={() => act('check')}>Check certificate</button>
          </div>
        )}
        {p?.last_check && <p className={`small ${p.last_check.ok ? 'muted' : 'error'}`}>Last check {formatDate(p.last_check.at)}: {p.last_check.message}</p>}
        {data.is_demo && <p className="muted small">This is a demo company: records are built and checked but never sent to the AEAT.</p>}
      </section>

      <section className="card stack">
        <h3>Send an invoice</h3>
        <div className="row">
          <select value={pick} onChange={(e) => setPick(e.target.value)} aria-label="Invoice to send">
            <option value="">Choose an invoice…</option>
            {data.invoices.filter((i) => !sentIds.has(i.id)).map((i) => <option key={i.id} value={i.id}>{i.number} · {i.customer || 'No customer'} · {money(i.amount, i.currency || 'EUR')}</option>)}
          </select>
          <button className="primary" disabled={busy || !pick || !canManage} onClick={() => act('send', pick)}>Send to the AEAT</button>
        </div>
      </section>

      <DirectCredits scheme="verifactu" credits={data.credit_notes || []} submissions={subs as any} canManage={canManage} onDone={load} />

      <section className="card stack">
        <h3>Sent records</h3>
        {subs.length === 0 ? <p className="muted">Nothing sent yet.</p> : (
          <table className="table">
            <thead><tr><th>Invoice</th><th>Customer</th><th>Status</th><th>AEAT code (CSV)</th><th>QR</th><th /></tr></thead>
            <tbody>
              {subs.map((x) => (
                <tr key={x.id}>
                  <td>{x.number}<div className="muted small">{x.environment === 'production' ? 'Live' : 'Test'} · {formatDate(x.updated_at)}</div></td>
                  <td>{x.customer || '—'}</td>
                  <td>{STATUS[x.status] || x.status}{x.errors?.length ? <div className="error small">{x.errors.map((e) => `${e.code}: ${e.message || e.plain || ''}`).join(' · ')}</div> : null}</td>
                  <td className="small">{x.official_id || '—'}</td>
                  <td>{x.qr && <Qr text={x.qr} />}</td>
                  <td>{x.status === 'valid' && canManage && <button className="small" disabled={busy} onClick={async () => { if ((await confirmDialog(`Send a cancellation record for ${x.number}? This can't be undone.`))) act('cancel', x.invoice_id); }}>Cancel record</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>
    </div>
  );
}
