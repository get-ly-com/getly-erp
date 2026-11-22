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

// Colombia DIAN factura electrónica, sent straight to DIAN as "software propio" (migration 1117, pages/api/einvoice/dian.ts).
// The certificate, private key, software PIN and technical key go to the server and on into Vault; this screen only
// sees whether each is set.

type Profile = { environment: 'sandbox' | 'production'; status: string; settings: Record<string, string>; last_check: { ok: boolean; message: string; at: string } | null; secrets: Record<string, boolean>; next_number: number };
type Submission = { id: string; scheme: string; environment: string; invoice_id: string; number: string; status: string; official_id: string | null; qr: string | null;
  errors: { code: string; message?: string }[]; updated_at: string; customer: string | null; amount: number; currency: string | null };
type Overview = { role: string; is_demo: boolean; profiles: Record<string, Profile>; submissions: Submission[]; credit_notes: any[];
  invoices: { id: string; number: string; customer: string | null; amount: number; currency: string | null; date: string }[] };

const STATUS: Record<string, string> = { valid: 'Accepted by DIAN', demo: 'Demo', submitting: 'Sending', submitted: 'Sent, waiting for DIAN', rejected: 'Rejected', failed: 'Not sent' };
const FIELDS: [string, string, string?][] = [
  ['nit', 'Company NIT (without check digit)', '900123456'], ['dv', 'Check digit (DV)', '7'], ['legal_name', 'Legal name'], ['trade_name', 'Trade name (optional)'],
  ['account_type', 'Organisation type (1 company, 2 person)', '1'], ['tax_level', 'Tax responsibilities (TaxLevelCode)', 'O-13'],
  ['municipality_code', 'Municipality code (DIVIPOLA, 5 digits)', '11001'], ['city', 'City', 'Bogotá, D.C.'], ['department', 'Department', 'Bogotá'], ['department_code', 'Department code', '11'],
  ['address_line', 'Address'], ['email', 'Invoicing email (optional)'],
  ['software_id', 'Software ID (from the DIAN portal)'], ['provider_nit', 'Software provider NIT (blank = your own)'], ['provider_dv', 'Software provider DV'],
  ['prefix', 'Numbering prefix', 'SETP'], ['resolution', 'Numbering resolution number', '18760000001'], ['range_from', 'Range from', '990000000'], ['range_to', 'Range to', '995000000'],
  ['valid_from', 'Resolution valid from (yyyy-mm-dd)', '2019-01-19'], ['valid_to', 'Resolution valid to (yyyy-mm-dd)', '2030-01-19'],
  ['test_set_id', 'TestSetId (habilitación only)'], ['payment_means', 'Payment means code (10 = cash)', '10']
];

function Qr({ text }: { text: string }) {
  const qr = useMemo(() => { try { return qrSvgPath(text); } catch { return null; } }, [text]);
  if (!qr) return null;
  return <svg width={88} height={88} viewBox={`0 0 ${qr.size} ${qr.size}`} role="img" aria-label="DIAN QR code" shapeRendering="crispEdges"><rect width="100%" height="100%" fill="#fff" /><path d={qr.path} fill="#000" /></svg>;
}

export default function Dian() {
  return <AppShell><Screen /></AppShell>;
}

function Screen() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [env, setEnv] = useState<'sandbox' | 'production'>('sandbox');
  const [s, setS] = useState<Record<string, string>>({});
  const [sec, setSec] = useState<Record<string, string>>({ cert_pem: '', key_pem: '', software_pin: '', technical_key: '' });
  const [pick, setPick] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Overview>('einvoice', 'direct_overview');
      setData(d);
      const p = d.profiles.dian;
      if (p) { setEnv(p.environment); setS({ account_type: '1', payment_means: '10', ...(p.settings || {}) }); }
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const post = async (path: string, body: Record<string, unknown>) => api.post(path, { tenant: await currentTenantId(), ...body });
  const p = data?.profiles.dian;
  const canManage = data ? ['owner', 'admin'].includes(data.role) : false;

  const save = () => run(async () => {
    try {
      const nit = String(s.nit || '').replace(/\D/g, '');
      if (!/^\d{5,15}$/.test(nit)) throw new Error('The NIT is digits only, without the check digit');
      await rpc('einvoice', 'direct_save_profile', { p_scheme: 'dian', p_environment: env, p_settings: { ...s, nit } });
      const filled = Object.fromEntries(Object.entries(sec).filter(([, v]) => v.trim()));
      if (Object.keys(filled).length) await post('/api/einvoice/direct-secrets', { scheme: 'dian', secrets: filled });
      setSec({ cert_pem: '', key_pem: '', software_pin: '', technical_key: '' });
      toast.info('Saved');
      await load();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  const [ranges, setRanges] = useState<any[] | null>(null);
  const getRanges = () => run(async () => {
    try {
      const r: any = await post('/api/einvoice/dian', { action: 'ranges' });
      if (r.demo) { toast.info('Demo company: DIAN is not asked'); return; }
      setRanges(r.ranges || []);
      if (!r.ranges?.length) toast.error('DIAN lists no numbering ranges for this software', { detail: r.description || '' });
    } catch (err: any) { toast.error('Could not get the ranges', { detail: err.message }); }
  });
  const applyRange = (x: any) => run(async () => {
    try {
      const r: any = await post('/api/einvoice/dian', { action: 'use_range', resolution: x.resolution, prefix: x.prefix });
      const g = r.range;
      const next = { ...s, prefix: g.prefix, resolution: g.resolution, range_from: g.from, range_to: g.to, valid_from: g.validFrom || s.valid_from, valid_to: g.validTo || s.valid_to };
      await rpc('einvoice', 'direct_save_profile', { p_scheme: 'dian', p_environment: env, p_settings: next });
      setRanges(null);
      toast.info(`Using range ${g.prefix}${g.from}–${g.to}; technical key saved`);
      await load();
    } catch (err: any) { toast.error('Range not saved', { detail: err.message }); }
  });

  const act = (action: 'check' | 'send' | 'status', extra: Record<string, string> = {}) => run(async () => {
    try {
      const r: any = await post('/api/einvoice/dian', { action, ...extra });
      if (action === 'check') toast.info(r.demo ? 'Demo company: nothing is sent' : 'Certificate and key match');
      else if (r.status === 'valid') toast.info('Accepted by DIAN');
      else if (r.status === 'submitted') toast.info('Sent to DIAN’s test set. Check the status in a minute.');
      else if (r.status === 'demo') toast.info(`Demo: ${r.number} built, not sent`);
      else toast.error('DIAN did not accept it', { detail: (r.errors || []).slice(0, 3).join(' · ') || r.fault || r.description || '' });
      await load();
    } catch (err: any) { toast.error(action === 'check' ? 'Check failed' : 'Not sent', { detail: err.message }); }
  });

  if (error) return <div className="stack"><AccountingNav /><ErrorNotice message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><AccountingNav /><SkeletonTable /></div>;
  const subs = data.submissions.filter((x) => x.scheme === 'dian');
  const sentIds = new Set(subs.filter((x) => (x as any).kind !== 'credit' && ['valid', 'demo', 'submitted', 'queued', 'submitting'].includes(x.status)).map((x) => x.invoice_id));

  return (
    <div className="stack">
      <AccountingNav />
      <div className="page-head">
        <div>
          <h1>DIAN factura electrónica (Colombia)</h1>
          <p className="muted">Each invoice is signed, gets a CUFE and is validated by DIAN before it reaches the customer. Start in habilitación: send DIAN&apos;s test set, then switch to production in the DIAN portal and here.</p>
        </div>
      </div>

      <section className="card stack">
        <h3>Your company and software</h3>
        <label>Environment
          <select value={env} disabled={!canManage} onChange={(e) => setEnv(e.target.value as any)}>
            <option value="sandbox">Habilitación (test set)</option><option value="production">Production</option>
          </select>
        </label>
        <div className="form-grid">
          {FIELDS.map(([k, label, ph]) => <label key={k}>{label}<input value={s[k] || ''} placeholder={ph} disabled={!canManage} onChange={(e) => setS({ ...s, [k]: e.target.value })} /></label>)}
        </div>
        <label className="check"><input type="checkbox" checked={Boolean(s.auto_send === 'true' || (s as any).auto_send === true)} disabled={!canManage} onChange={(e) => setS({ ...s, auto_send: e.target.checked } as any)} /> Send automatically: every invoice when it is issued, and credit notes against accepted invoices, with retries (to DIAN)</label>
        <h3>Certificate and keys</h3>
        <p className="muted small">The signing certificate and private key in PEM format (convert a .p12 with <code>openssl pkcs12 -in cert.p12 -nodes</code>), the software PIN you set in the DIAN portal, and the technical key (ClTec) of your numbering range. Stored encrypted and never shown again.
          {' '}Certificate: {p?.secrets?.cert_pem ? 'saved' : 'not added'} · Key: {p?.secrets?.key_pem ? 'saved' : 'not added'} · PIN: {p?.secrets?.software_pin ? 'saved' : 'not added'} · Technical key: {p?.secrets?.technical_key ? 'saved' : 'not added'}.</p>
        {canManage && (
          <div className="form-grid">
            <label>Certificate (PEM)<textarea rows={4} value={sec.cert_pem} onChange={(e) => setSec({ ...sec, cert_pem: e.target.value })} /></label>
            <label>Private key (PEM, no password)<textarea rows={4} value={sec.key_pem} onChange={(e) => setSec({ ...sec, key_pem: e.target.value })} /></label>
            <label>Software PIN<input type="password" autoComplete="off" value={sec.software_pin} onChange={(e) => setSec({ ...sec, software_pin: e.target.value })} /></label>
            <label>Technical key (ClTec)<input type="password" autoComplete="off" value={sec.technical_key} onChange={(e) => setSec({ ...sec, technical_key: e.target.value })} /></label>
          </div>
        )}
        {canManage && (
          <div className="row">
            <button className="primary" disabled={busy} onClick={save}>Save</button>
            <button disabled={busy || !p?.settings?.nit} onClick={() => act('check')}>Check certificate</button>
            <button disabled={busy || !p?.settings?.software_id || env !== 'production'} title={env !== 'production' ? 'DIAN lists ranges in production only' : ''} onClick={getRanges}>Get numbering ranges from DIAN</button>
          </div>
        )}
        {ranges && ranges.length > 0 && (
          <table className="table">
            <thead><tr><th>Prefix</th><th>Resolution</th><th>Numbers</th><th>Valid</th><th /></tr></thead>
            <tbody>{ranges.map((x) => (
              <tr key={`${x.resolution}-${x.prefix}`}>
                <td>{x.prefix || '—'}</td><td>{x.resolution}{x.resolutionDate ? <div className="muted small">{x.resolutionDate}</div> : null}</td>
                <td>{x.from}–{x.to}</td><td className="small">{x.validFrom || '?'} to {x.validTo || '?'}</td>
                <td><button className="small" disabled={busy || !x.has_key} onClick={() => applyRange(x)}>Use this range</button></td>
              </tr>))}</tbody>
          </table>
        )}
        {p?.last_check && <p className={`small ${p.last_check.ok ? 'muted' : 'error'}`}>Last check {formatDate(p.last_check.at)}: {p.last_check.message}</p>}
        {data.is_demo && <p className="muted small">This is a demo company: invoices are numbered but never signed or sent to DIAN.</p>}
      </section>

      <section className="card stack">
        <h3>Send an invoice</h3>
        <p className="muted small">The DIAN number is the next one in your authorised range ({p?.settings?.prefix || 'prefix'}{p?.settings?.range_from ? String(BigInt(p.settings.range_from) + BigInt((p?.next_number || 1) - 1)) : '…'}).</p>
        <div className="row">
          <select value={pick} onChange={(e) => setPick(e.target.value)} aria-label="Invoice to send">
            <option value="">Choose an invoice…</option>
            {data.invoices.filter((i) => !sentIds.has(i.id)).map((i) => <option key={i.id} value={i.id}>{i.number} · {i.customer || 'Consumidor final'} · {money(i.amount, i.currency || 'COP')}</option>)}
          </select>
          <button className="primary" disabled={busy || !pick || !canManage} onClick={() => act('send', { invoice_id: pick })}>Send to DIAN</button>
        </div>
      </section>

      <DirectCredits scheme="dian" credits={data.credit_notes || []} submissions={subs as any} canManage={canManage} onDone={load} />

      <section className="card stack">
        <h3>Sent invoices</h3>
        {subs.length === 0 ? <p className="muted">Nothing sent yet.</p> : (
          <table className="table">
            <thead><tr><th>Invoice</th><th>Customer</th><th>Status</th><th>CUFE</th><th>QR</th><th /></tr></thead>
            <tbody>
              {subs.map((x) => (
                <tr key={x.id}>
                  <td>{x.number}<div className="muted small">{x.environment === 'production' ? 'Production' : 'Habilitación'} · {formatDate(x.updated_at)}</div></td>
                  <td>{x.customer || 'Consumidor final'}</td>
                  <td>{STATUS[x.status] || x.status}{x.errors?.length ? <div className="error small">{x.errors.slice(0, 4).map((e) => e.message || e.code).join(' · ')}</div> : null}</td>
                  <td className="small" style={{ wordBreak: 'break-all', maxWidth: 180 }}>{x.official_id || '—'}</td>
                  <td>{x.qr && <Qr text={x.qr} />}</td>
                  <td>{x.status === 'submitted' && canManage && <button className="small" disabled={busy} onClick={() => act('status', { submission_id: x.id })}>Check status</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>
    </div>
  );
}
