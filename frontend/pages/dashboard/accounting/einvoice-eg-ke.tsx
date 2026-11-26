import { useCallback, useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { api, formatDate, money } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { qrSvgPath } from '@/lib/qr';
import useSubmit from '@/lib/useSubmit';

// Egypt (ETA e-invoicing) and Kenya (KRA eTIMS), sent straight to the tax authority with no
// provider in between (migrations 1000-1001, pages/api/einvoice/eta.ts and etims.ts).
// Secrets go to the server routes and on into Vault; this screen only sees whether each is set.
export default function EinvoiceEgKe() {
  return <AppShell><Screen /></AppShell>;
}

type Scheme = 'eta' | 'etims';
type Profile = { scheme: Scheme; name: string; authority: string; environment: 'sandbox' | 'production'; status: string;
  settings: Record<string, string>; device: Record<string, any>; last_check: { ok: boolean; message: string; at: string } | null;
  next_number: number; secrets: Record<string, boolean> };
type Submission = { id: string; scheme: Scheme; environment: string; invoice_id: string; number: string; seq_no: number | null; status: string;
  official_id: string | null; long_id: string | null; qr: string | null; receipt: Record<string, any> | null;
  errors: { code: string; plain: string; target?: string }[]; attempts: number; submitted_at: string | null; updated_at: string;
  customer: string | null; amount: number; currency: string | null };
type Overview = { role: string; is_demo: boolean; profiles: Record<Scheme, Profile>; item_codes: { scheme: Scheme; item_key: string; label: string | null; codes: Record<string, string> }[];
  submissions: Submission[]; invoices: { id: string; number: string; customer: string | null; amount: number; currency: string | null; date: string }[] };
type Item = { item_id: string; description: string; price: number | null; uses: number };

const BADGE: Record<string, string> = { valid: 'paid', demo: 'paid', submitted: 'sent', submitting: 'sent', awaiting_signature: 'draft', queued: 'draft',
  invalid: 'failed', rejected: 'failed', failed: 'failed', cancelled: 'void' };
const STATUS: Record<string, string> = { valid: 'Accepted', demo: 'Demo', submitted: 'Submitted, checking', submitting: 'Sending', awaiting_signature: 'Needs signature',
  queued: 'Queued', invalid: 'Invalid', rejected: 'Rejected', failed: 'Not sent', cancelled: 'Cancelled' };

const ETA_FIELDS: [string, string, string?][] = [['rin', 'Tax registration number (RIN, 9 digits)', '123456789'], ['name', 'Registered company name'],
  ['branch_id', 'Branch ID (0 for main)', '0'], ['activity_code', 'Activity code', '4620'], ['governate', 'Governorate', 'Cairo'],
  ['region_city', 'City / region', 'Nasr City'], ['street', 'Street'], ['building_number', 'Building number'], ['postal_code', 'Postal code (optional)']];
const ETIMS_FIELDS: [string, string, string?][] = [['tin', 'KRA PIN', 'P051234567X'], ['bhf_id', 'Branch ID (00 for head office)', '00'],
  ['device_serial', 'Device serial number (from the approved OSCU request)'], ['trade_name', 'Trade name on receipts (optional)']];
const CODE_FIELDS: Record<Scheme, [string, string, string?][]> = {
  eta: [['item_type', 'Type (EGS or GS1)', 'EGS'], ['item_code', 'Item code', 'EG-123456789-1001'], ['unit_type', 'Unit (ETA unit code)', 'EA'], ['tax_subtype', 'VAT subtype (optional)', 'V009']],
  etims: [['item_code', 'eTIMS item code', 'KE2NTU0000001'], ['item_class_code', 'Classification (10 digits)', '5059690800'], ['pkg_unit', 'Packaging unit', 'NT'], ['qty_unit', 'Quantity unit', 'U'], ['tax_type', 'Tax type (A–E, optional)', 'B']]
};

function Qr({ text, label }: { text: string; label: string }) {
  const qr = useMemo(() => { try { return qrSvgPath(text); } catch { return null; } }, [text]);
  if (!qr) return null;
  return <svg width={96} height={96} viewBox={`0 0 ${qr.size} ${qr.size}`} role="img" aria-label={label} shapeRendering="crispEdges"><rect width="100%" height="100%" fill="#fff" /><path d={qr.path} fill="#000" /></svg>;
}

function Screen() {
  const [data, setData] = useState<Overview | null>(null);
  const [items, setItems] = useState<Item[]>([]);
  const [error, setError] = useState('');
  const [scheme, setScheme] = useState<Scheme>('etims');
  const [form, setForm] = useState<Record<Scheme, { environment: string; settings: Record<string, string> }>>({ eta: { environment: 'sandbox', settings: {} }, etims: { environment: 'sandbox', settings: {} } });
  const [secrets, setSecrets] = useState<Record<string, string>>({});
  const [invoice, setInvoice] = useState('');
  const [code, setCode] = useState<{ item_key: string; codes: Record<string, string> }>({ item_key: '*', codes: {} });
  const [signing, setSigning] = useState<{ id: string; text: string } | null>(null);
  const [signature, setSignature] = useState('');
  const [cmcKey, setCmcKey] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const [d, it] = await Promise.all([rpc<Overview>('einvoice', 'direct_overview'), rpc<Item[]>('einvoice', 'direct_items').catch(() => [])]);
      setData(d); setItems(it || []);
      setForm({
        eta: { environment: d.profiles.eta?.environment || 'sandbox', settings: { signer: 'manual', version: '1.0', ...(d.profiles.eta?.settings || {}) } },
        etims: { environment: d.profiles.etims?.environment || 'sandbox', settings: { payment_type: '02', ...(d.profiles.etims?.settings || {}) } }
      });
      setInvoice((v) => v || d.invoices[0]?.id || '');
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const manager = ['owner', 'admin', 'manager'].includes(data?.role || '');
  const p = data?.profiles[scheme];
  const f = form[scheme];
  const set = (k: string, v: string) => setForm({ ...form, [scheme]: { ...f, settings: { ...f.settings, [k]: v } } });
  const post = async (path: string, body: Record<string, unknown>) => api.post(path, { tenant: await currentTenantId(), ...body });

  const save = () => run(async () => {
    try {
      await rpc('einvoice', 'direct_save_profile', { p_scheme: scheme, p_environment: f.environment, p_settings: f.settings });
      const filled = Object.fromEntries(Object.entries(secrets).filter(([, v]) => v.trim() !== ''));
      if (Object.keys(filled).length) await post('/api/einvoice/direct-secrets', { scheme, secrets: filled });
      setSecrets({});
      toast.success('Saved');
      await load();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const clearSecret = (k: string) => run(async () => {
    try { await post('/api/einvoice/direct-secrets', { scheme, secrets: { [k]: '' } }); await load(); } catch (err: any) { toast.error('Not cleared', { detail: err.message }); }
  });
  const act = (body: Record<string, unknown>, done: string) => run(async () => {
    try {
      const r = await post(`/api/einvoice/${scheme}`, body);
      if (r.status === 'awaiting_signature') toast.success('Built and waiting for your signature', { detail: 'Sign it below with your ETA signing tool, then paste the signature.' });
      else if (['invalid', 'rejected', 'failed'].includes(r.status)) toast.error(STATUS[r.status], { detail: r.errors?.map((e: any) => e.plain).join(' ') });
      else toast.success(done, { detail: r.status ? STATUS[r.status] || r.status : undefined });
    } catch (err: any) { toast.error('That didn’t go through', { detail: err.message }); }
    await load();
  });
  const saveCode = (remove = false) => run(async () => {
    try {
      const label = code.item_key === '*' ? 'Default for every item' : items.find((i) => i.item_id === code.item_key)?.description || code.item_key;
      await rpc('einvoice', 'direct_save_item_code', { p_scheme: scheme, p_item_key: code.item_key, p_label: label, p_codes: remove ? null : code.codes });
      toast.success(remove ? 'Removed' : 'Item code saved');
      setCode({ item_key: '*', codes: {} });
      await load();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const registerItems = () => act({ action: 'register', codes: (data?.item_codes || []).filter((c) => c.scheme === 'etims').map((c) => ({ ...c.codes, label: c.label,
    price: items.find((i) => i.item_id === c.item_key)?.price || 0 })) }, 'Items sent to KRA');
  const openSigning = async (s: Submission) => {
    try {
      const r = await rpc<{ to_sign: string }>('einvoice', 'direct_to_sign', { p_id: s.id });
      setSigning({ id: s.id, text: r.to_sign }); setSignature('');
    } catch (err: any) { toast.error('Couldn’t load the document', { detail: err.message }); }
  };

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="E-invoicing didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={6} columns={5} />}</div>;

  const subs = data.submissions.filter((s) => s.scheme === scheme);
  const codes = data.item_codes.filter((c) => c.scheme === scheme);
  const fields = scheme === 'eta' ? ETA_FIELDS : ETIMS_FIELDS;
  const secretFields: [string, string][] = scheme === 'eta'
    ? [['client_id', 'ERP client ID'], ['client_secret', 'ERP client secret'], ...(f.settings.signer === 'external' ? [['signer_token', 'Signing service token'] as [string, string]] : []),
       ...(f.settings.signer === 'server' ? [['signing_key', 'Signing private key (PEM)'] as [string, string]] : [])]
    : [];
  const needs = subs.filter((s) => ['awaiting_signature', 'invalid', 'rejected', 'failed'].includes(s.status)).length;

  return (
    <div className="stack">
      <AccountingNav />
      <div className="page-head">
        <div>
          <h1>Egypt and Kenya e-invoicing</h1>
          <span className="muted">Send invoices straight to the Egyptian Tax Authority (ETA) or Kenya Revenue Authority (eTIMS), with no provider in between, and keep the official number and QR code on each invoice.</span>
        </div>
      </div>

      <Segmented label="Country" value={scheme} onChange={(v) => { setScheme(v as Scheme); setSecrets({}); setCode({ item_key: '*', codes: {} }); }}
        options={[{ value: 'etims', label: 'Kenya · eTIMS' }, { value: 'eta', label: 'Egypt · ETA' }]} />

      {data.is_demo && <p className="notice">This is a demo company: nothing is ever sent to the tax authority. Results are marked Demo.</p>}
      {needs > 0 && <div className="card" role="note"><strong>Needs attention:</strong> {needs} {needs === 1 ? 'invoice needs' : 'invoices need'} a signature or a fix. See the list below.</div>}

      <div className="card">
        <h2>1. Company details</h2>
        <p className="small muted">{scheme === 'etims'
          ? 'From your eTIMS sign-up: register at etims-sbx.kra.go.ke (test) or etims.kra.go.ke, ask for an OSCU device under Service Request, and KRA approves a device serial number for your PIN and branch.'
          : 'From the ETA portal: register Get-ly as an ERP system under your taxpayer profile to get a client ID and secret (pre-production first). Your items need approved EGS or GS1 codes.'}</p>
        <div className="form-grid">
          <label>Environment<select value={f.environment} disabled={!manager} onChange={(e) => setForm({ ...form, [scheme]: { ...f, environment: e.target.value } })}>
            <option value="sandbox">{scheme === 'eta' ? 'Pre-production (test)' : 'Sandbox (test)'}</option><option value="production">Production (live)</option></select></label>
          {fields.map(([k, label, ph]) => <label key={k}>{label}<input value={f.settings[k] || ''} placeholder={ph} disabled={!manager} onChange={(e) => set(k, e.target.value)} /></label>)}
          {scheme === 'etims' && <label>Usual payment<select value={f.settings.payment_type || '02'} disabled={!manager} onChange={(e) => set('payment_type', e.target.value)}>
            {[['01', 'Cash'], ['02', 'Credit'], ['03', 'Cash and credit'], ['04', 'Bank cheque'], ['05', 'Card'], ['06', 'Mobile money'], ['07', 'Other']].map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></label>}
          {scheme === 'eta' && <label>How invoices are signed<select value={f.settings.signer || 'manual'} disabled={!manager} onChange={(e) => set('signer', e.target.value)}>
            <option value="manual">By hand with the ETA signing tool and USB token</option>
            <option value="external">By our own signing service next to the token</option>
            <option value="server">On the Get-ly server with a certificate file (HSM or soft certificate)</option></select></label>}
          {scheme === 'eta' && f.environment === 'sandbox' && <label>Document version<select value={f.settings.version || '1.0'} disabled={!manager} onChange={(e) => set('version', e.target.value)}>
            <option value="1.0">1.0 (signed)</option><option value="0.9">0.9 (pre-production only, no signature check)</option></select></label>}
          {scheme === 'eta' && f.settings.signer === 'external' && <label>Signing service address (https)<input value={f.settings.signer_url || ''} disabled={!manager} placeholder="https://signer.example.com/sign" onChange={(e) => set('signer_url', e.target.value)} /></label>}
          {secretFields.map(([k, label]) => (
            <label key={k}>{label} {p?.secrets?.[k] ? <span className="badge paid">Set</span> : <span className="badge draft">Not set</span>}
              {k === 'signing_key'
                ? <textarea rows={3} value={secrets[k] || ''} disabled={!manager} placeholder={p?.secrets?.[k] ? 'Leave empty to keep' : '-----BEGIN PRIVATE KEY-----'} onChange={(e) => setSecrets({ ...secrets, [k]: e.target.value })} />
                : <input type="password" autoComplete="off" value={secrets[k] || ''} disabled={!manager} placeholder={p?.secrets?.[k] ? 'Leave empty to keep' : ''} onChange={(e) => setSecrets({ ...secrets, [k]: e.target.value })} />}
              {p?.secrets?.[k] && manager && <button type="button" className="link small" onClick={() => clearSecret(k)}>Clear</button>}
            </label>))}
        </div>
        {scheme === 'eta' && f.settings.signer === 'server' && <label className="stack">Signing certificate (PEM, public part)
          <textarea rows={3} value={f.settings.certificate || ''} disabled={!manager} placeholder="-----BEGIN CERTIFICATE-----" onChange={(e) => set('certificate', e.target.value)} /></label>}
        {scheme === 'eta' && f.settings.signer === 'external' && <p className="small muted">Get-ly sends your service a POST with JSON <code>{'{ serialized, sha256, internal_id, rin }'}</code> and the token as <code>Authorization: Bearer</code>. It must answer <code>{'{ "signature": "<base64 CAdES-BES>" }'}</code>, signed with your e-seal over the serialized text.</p>}
        {manager && <div className="row-actions"><button className="primary" disabled={busy} onClick={save}>Save</button></div>}
      </div>

      <div className="card">
        <h2>2. Connect</h2>
        <p>Status: <span className={`badge ${p?.status === 'active' ? 'paid' : 'draft'}`}>{p?.status === 'active' ? 'Connected' : 'Not connected'}</span>
          {p?.last_check && <span className={`small ${p.last_check.ok ? 'muted' : ''}`}> {p.last_check.message} ({formatDate(p.last_check.at)})</span>}</p>
        {scheme === 'etims' && p?.device?.sdcId && <p className="small muted">Device: CU ID {p.device.sdcId} · MRC {p.device.mrcNo} · {p.device.taxprNm} · {p.device.bhfNm || `branch ${f.settings.bhf_id}`} · next invoice number {p.next_number}</p>}
        {manager && <div className="row-actions">
          {scheme === 'etims'
            ? <button disabled={busy} onClick={() => act({ action: 'init' }, 'Device initialised with KRA')}>Initialise device with KRA</button>
            : <button disabled={busy} onClick={() => act({ action: 'test' }, 'Signed in to the ETA')}>Test ETA sign-in</button>}
        </div>}
        {scheme === 'etims' && manager && <details><summary className="small">Device already initialised elsewhere?</summary>
          <p className="small muted">KRA hands out the communication key only once. If another system initialised this device, paste its key here, or ask timsupport@kra.go.ke to reset the device.</p>
          <div className="row-actions"><input type="password" autoComplete="off" aria-label="Communication key" value={cmcKey} onChange={(e) => setCmcKey(e.target.value)} />
            <button disabled={busy || !cmcKey} onClick={() => { act({ action: 'reset_key', cmc_key: cmcKey }, 'Communication key saved'); setCmcKey(''); }}>Save key</button></div></details>}
      </div>

      <div className="card">
        <h2>3. Item codes</h2>
        <p className="small muted">{scheme === 'etims'
          ? 'Every line sent to eTIMS needs a KRA item code and a 10-digit classification code. Set a default for everything, and specific codes for items that differ.'
          : 'Every line sent to the ETA needs an approved EGS (EG-yourRIN-code) or GS1 code. Set a default, and specific codes for items that differ.'}</p>
        <div className="table-wrap"><table>
          <thead><tr><th>Item</th>{CODE_FIELDS[scheme].map(([k, l]) => <th key={k}>{l}</th>)}<th></th></tr></thead>
          <tbody>
            {codes.map((c) => <tr key={c.item_key}><td>{c.item_key === '*' ? <b>Default</b> : c.label || c.item_key}</td>
              {CODE_FIELDS[scheme].map(([k]) => <td key={k} className="small">{c.codes[k] || '—'}</td>)}
              <td>{manager && <button className="small ghost" onClick={() => setCode({ item_key: c.item_key, codes: c.codes })}>Edit</button>}</td></tr>)}
            {!codes.length && <tr><td colSpan={CODE_FIELDS[scheme].length + 2} className="muted">No item codes yet.</td></tr>}
          </tbody>
        </table></div>
        {manager && <div className="form-grid">
          <label>Item<select value={code.item_key} onChange={(e) => setCode({ item_key: e.target.value, codes: codes.find((c) => c.item_key === e.target.value)?.codes || {} })}>
            <option value="*">Default for every item</option>
            {items.map((i) => <option key={i.item_id} value={i.item_id}>{i.description} ({i.uses}×)</option>)}</select></label>
          {CODE_FIELDS[scheme].map(([k, l, ph]) => <label key={k}>{l}<input value={code.codes[k] || ''} placeholder={ph} onChange={(e) => setCode({ ...code, codes: { ...code.codes, [k]: e.target.value.trim() } })} /></label>)}
        </div>}
        {manager && <div className="row-actions">
          <button disabled={busy || !code.codes.item_code} onClick={() => saveCode()}>Save item code</button>
          {codes.some((c) => c.item_key === code.item_key) && <button className="ghost" disabled={busy} onClick={() => saveCode(true)}>Remove</button>}
          {scheme === 'etims' && p?.status === 'active' && codes.length > 0 && <button className="ghost" disabled={busy} onClick={registerItems}>Register items with KRA</button>}
        </div>}
      </div>

      <div className="card">
        <h2>4. Send an invoice</h2>
        {data.invoices.length ? <div className="row-actions">
          <select aria-label="Invoice to send" value={invoice} onChange={(e) => setInvoice(e.target.value)}>
            {data.invoices.map((i) => <option key={i.id} value={i.id}>{i.number} · {i.customer || 'No customer'} · {money(i.amount, i.currency || undefined)}</option>)}
          </select>
          {manager && <button className="primary" disabled={busy || !invoice || (p?.status !== 'active' && !data.is_demo)}
            onClick={() => act({ action: 'send', invoice_id: invoice }, scheme === 'etims' ? 'KRA accepted the sale' : 'Sent to the ETA')}>
            Send to {scheme === 'etims' ? 'KRA eTIMS' : 'the ETA'}</button>}
        </div> : <p className="muted">There are no sent invoices yet. Drafts and void invoices aren’t e-invoiced.</p>}
        {p?.status !== 'active' && !data.is_demo && <p className="small muted">Connect first (step 2).</p>}
      </div>

      {signing && <div className="card">
        <h2>Sign this invoice</h2>
        <p className="small muted">Sign the text below exactly as it is (CAdES-BES, with your company e-seal on the USB token) using the ETA signing tool, then paste the base64 signature it gives you.</p>
        <textarea rows={4} readOnly value={signing.text} aria-label="Text to sign" />
        <div className="row-actions">
          <button className="ghost" onClick={() => { const a = document.createElement('a'); a.href = URL.createObjectURL(new Blob([signing.text], { type: 'text/plain' })); a.download = 'eta-document-to-sign.txt'; a.click(); }}>Download text</button>
        </div>
        <textarea rows={4} value={signature} placeholder="Paste the signature (base64)" aria-label="Signature" onChange={(e) => setSignature(e.target.value)} />
        <div className="row-actions">
          <button className="primary" disabled={busy || signature.length < 100} onClick={() => { act({ action: 'sign', submission_id: signing.id, signature }, 'Signed and sent to the ETA'); setSigning(null); }}>Send signed invoice</button>
          <button className="ghost" onClick={() => setSigning(null)}>Close</button>
        </div>
      </div>}

      <div className="card">
        <h2>Sent to {scheme === 'etims' ? 'KRA' : 'the ETA'}</h2>
        <div className="table-wrap"><table>
          <thead><tr><th>Invoice</th><th>Status</th><th>Official number</th><th>QR</th><th></th></tr></thead>
          <tbody>
            {subs.map((s) => (
              <tr key={s.id}>
                <td>{s.number}<div className="small muted">{s.customer || '—'} · {money(s.amount, s.currency || undefined)}{s.environment !== 'production' && ' · test'}</div></td>
                <td><span className={`badge ${BADGE[s.status] || ''}`}>{STATUS[s.status] || s.status}</span>
                  {s.errors?.length > 0 && <ul className="small">{s.errors.slice(0, 5).map((e, i) => <li key={i}>{e.plain}{e.target ? ` (${e.target})` : ''}</li>)}</ul>}
                  {s.attempts > 1 && <div className="small muted">{s.attempts} tries</div>}</td>
                <td className="small">{scheme === 'etims' && s.receipt ? <>
                    <div>CU invoice {s.official_id}</div>
                    {s.receipt.intrl_data_printed && <div className="muted">Internal data {s.receipt.intrl_data_printed}</div>}
                    {s.receipt.rcpt_sign_printed && <div className="muted">Signature {s.receipt.rcpt_sign_printed}</div>}
                    {s.seq_no && <div className="muted">eTIMS invoice no. {s.seq_no}</div>}</>
                  : s.official_id ? <><div>ETA {s.official_id}</div>{s.long_id && <div className="muted">Long ID {s.long_id}</div>}</> : '—'}
                  {s.submitted_at && <div className="muted">{formatDate(s.submitted_at)}</div>}</td>
                <td>{s.qr ? <a href={s.qr} target="_blank" rel="noreferrer" title="Open the official verification page"><Qr text={s.qr} label={`Official QR for ${s.number}`} /></a> : '—'}</td>
                <td><div className="row-actions">
                  {manager && s.status === 'awaiting_signature' && <button className="small" disabled={busy} onClick={() => openSigning(s)}>Sign</button>}
                  {manager && scheme === 'eta' && ['submitted', 'valid'].includes(s.status) && <button className="small ghost" disabled={busy} onClick={() => act({ action: 'refresh', submission_id: s.id }, 'Status checked')}>Check status</button>}
                  {manager && ['failed', 'rejected', 'invalid', 'awaiting_signature'].includes(s.status) && <button className="small ghost" disabled={busy} onClick={() => act({ action: 'send', invoice_id: s.invoice_id }, 'Sent again')}>{s.status === 'awaiting_signature' ? 'Rebuild' : 'Try again'}</button>}
                  <a className="small" href={`/dashboard/accounting/invoice/${s.invoice_id}`}>Invoice</a>
                </div></td>
              </tr>))}
            {!subs.length && <tr><td colSpan={5} className="muted">Nothing sent yet.</td></tr>}
          </tbody>
        </table></div>
      </div>
    </div>
  );
}
