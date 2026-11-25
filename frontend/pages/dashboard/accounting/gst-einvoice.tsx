import { useCallback, useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { STATES } from '@/lib/gstIrp/states';
import { SUPPLY_TYPES, TRANS_MODES, UNITS } from '@/lib/gstIrp/build';
import { qrSvgPath } from '@/lib/qr';
import useSubmit from '@/lib/useSubmit';
import kit from '@/styles/accounting.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// India GST e-invoicing (supabase-migration-1025): registers B2B, SEZ and export invoices and credit
// notes with the Invoice Registration Portal (IRP) for an IRN and signed QR code, cancels an IRN within
// 24 hours, and makes e-way bills from an IRN. API credentials go to Vault through /api/gst/credentials
// and never come back to the browser.
export default function GstEinvoicePage() {
  return <AppShell><GstEinvoice /></AppShell>;
}

type Env = 'sandbox' | 'production';
type Settings = {
  environment: Env; irp: 'nic1' | 'nic2'; enabled: boolean; auto: boolean; report_within_30: boolean;
  gstin: string; legal_name: string; trade_name: string; address1: string; address2: string; location: string; pincode: string;
  state_code: string; phone: string; email: string; default_hsn: string; default_unit: string; default_is_service: boolean; production_url: string;
  last_check?: { ok: boolean; at: string; errors?: { plain: string }[] } | null;
};
type Problem = { code: string; plain: string; message?: string };
type Doc = {
  id: string; environment: Env; source_type: 'invoice' | 'credit_note'; source_id: string; doc_type: string; number: string | null;
  doc_date: string | null; customer_name: string | null; total: number | null; status: string; irn: string | null; ack_no: string | null;
  ack_date: string | null; signed_qr: string | null; errors: Problem[]; attempts: number; can_cancel: boolean; cancelled_at: string | null;
  ewb_no: string | null; ewb_valid_till: string | null; ewb_errors: Problem[]; updated_at: string;
};
type Source = { source_type: 'invoice' | 'credit_note'; id: string; number: string; customer: string | null; customer_id?: string; amount: number;
  currency?: string | null; date: string; gst_status: string | null; irn: string | null; ewb_no?: string | null; invoice_number?: string };
type Overview = {
  role: string | null; is_demo: boolean; settings: Settings | null; public_keys: Record<Env, boolean>; secrets: Record<string, boolean>;
  counts: Record<string, number>; documents: Doc[]; invoices: Source[]; credit_notes: Source[];
};
type Party = { supply_type: string; gstin: string; legal_name: string; trade_name: string; address1: string; address2: string; location: string; pincode: string; state_code: string; country: string };
type Masters = {
  customers: { id: string; name: string; tax_number: string | null; address: string | null; gst: Partial<Party> | null }[];
  items: { id: string; name: string; sku: string | null; unit: string | null; inventory_hs: string | null; gst: { hsn: string | null; unit: string | null; is_service: boolean; cess_rate: number } | null }[];
};

const EMPTY: Settings = { environment: 'sandbox', irp: 'nic1', enabled: false, auto: false, report_within_30: false, gstin: '', legal_name: '', trade_name: '',
  address1: '', address2: '', location: '', pincode: '', state_code: '', phone: '', email: '', default_hsn: '', default_unit: 'NOS', default_is_service: false, production_url: '' };
const NO_PARTY: Party = { supply_type: 'B2B', gstin: '', legal_name: '', trade_name: '', address1: '', address2: '', location: '', pincode: '', state_code: '', country: '' };
const CREDS = [
  { k: 'api_user', label: 'API user name' }, { k: 'api_password', label: 'API password' },
  { k: 'client_id', label: 'Client id' }, { k: 'client_secret', label: 'Client secret' }
] as const;
const BADGE: Record<string, string> = { registered: 'paid', queued: 'draft', sending: 'sent', failed: 'failed', rejected: 'failed', cancelled: 'void', demo: 'void' };
const LABEL: Record<string, string> = { registered: 'IRN issued', queued: 'Waiting', sending: 'Sending', failed: 'Will retry', rejected: 'Refused', cancelled: 'Cancelled', demo: 'Demo' };
const STATE_LIST = Object.entries(STATES).filter(([c]) => c !== '96' && c !== '97');
const blank = (o: any, base: any) => ({ ...base, ...Object.fromEntries(Object.entries(o || {}).map(([k, v]) => [k, v ?? (typeof base[k] === 'string' ? '' : v)])) });

function GstEinvoice() {
  const [data, setData] = useState<Overview | null>(null);
  const [masters, setMasters] = useState<Masters | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<Settings>(EMPTY);
  const [creds, setCreds] = useState<Record<string, string>>({});
  const [pubKey, setPubKey] = useState('');
  const [customer, setCustomer] = useState('');
  const [party, setParty] = useState<Party>(NO_PARTY);
  const [item, setItem] = useState('');
  const [itemForm, setItemForm] = useState({ hsn: '', unit: '', is_service: false, cess_rate: '0' });
  const [open, setOpen] = useState<string | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Overview>('einvoice', 'gst_overview');
      setData(d);
      if (d.settings) setForm(blank(d.settings, EMPTY));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  const loadMasters = useCallback(async () => {
    try { setMasters(await rpc<Masters>('einvoice', 'gst_masters')); } catch (err: any) { toast.error('Could not load customers and items', { detail: err.message }); }
  }, []);
  useEffect(() => { load(); loadMasters(); }, [load, loadMasters]);

  const manager = ['owner', 'admin', 'manager'].includes(String(data?.role));
  const env = form.environment;
  const set = (k: keyof Settings, v: any) => setForm({ ...form, [k]: v });
  const saved = (k: string) => !!data?.secrets?.[`${env}_${k}`];
  const allCreds = CREDS.every((c) => saved(c.k)) && !!data?.public_keys?.[env] && (env === 'sandbox' || !!data?.settings?.production_url);

  const save = () => run(async () => {
    try {
      await rpc('einvoice', 'gst_save_settings', { p_data: form });
      const tenant = await currentTenantId();
      const values = Object.fromEntries(Object.entries(creds).filter(([, v]) => v.trim()));
      if (Object.keys(values).length) await api.post('/api/gst/credentials', { tenant, environment: env, values });
      if (pubKey.trim()) await rpc('einvoice', 'gst_save_public_key', { p_env: env, p_key: pubKey.trim() });
      if ((form.production_url || '') !== (data?.settings?.production_url || '')) await rpc('einvoice', 'gst_save_production_url', { p_url: form.production_url || null });
      setCreds({}); setPubKey('');
      toast.success('GST e-invoice settings saved');
      await load();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const clearCreds = () => run(async () => {
    if (!(await confirmDialog(`Remove the saved IRP ${env} API credentials?`))) return;
    try {
      await api.post('/api/gst/credentials', { tenant: await currentTenantId(), environment: env, values: Object.fromEntries(CREDS.map((c) => [c.k, null])) });
      toast.success('Credentials removed'); await load();
    } catch (err: any) { toast.error('Not removed', { detail: err.message }); }
  });
  const check = () => run(async () => {
    try {
      const r = await api.post('/api/gst/action', { tenant: await currentTenantId(), action: 'check' });
      if (r.ok) toast.success(`Signed in to the IRP ${r.environment}`, { detail: 'The credentials work.' });
      else toast.error('The IRP sign-in didn’t work', { detail: (r.errors || []).map((e: Problem) => e.plain).join(' ') });
      await load();
    } catch (err: any) { toast.error('Not checked', { detail: err.message }); }
  });

  const send = (s: { source_type: string; id: string }) => run(async () => {
    try {
      const r = await api.post('/api/gst/send', { tenant: await currentTenantId(), source_type: s.source_type, source_id: s.id });
      if (r.status === 'registered') toast.success('IRN issued', { detail: `Acknowledgement ${r.ack_no}` });
      else toast.error(r.status === 'failed' ? 'Not registered yet: it will be tried again' : 'The IRP didn’t register it', { detail: (r.errors || []).map((e: Problem) => e.plain).join(' ') });
      await load();
    } catch (err: any) { toast.error('Not sent', { detail: err.message }); }
  });

  const pickCustomer = (id: string) => {
    setCustomer(id);
    const c = masters?.customers.find((x) => x.id === id);
    const tax = String(c?.tax_number || '').toUpperCase().replace(/\s/g, '');
    setParty(c?.gst ? blank(c.gst, NO_PARTY) : { ...NO_PARTY, legal_name: c?.name || '', gstin: /^[0-9]{2}[0-9A-Z]{13}$/.test(tax) ? tax : '',
      state_code: /^[0-9]{2}/.test(tax) ? tax.slice(0, 2) : '', address1: String(c?.address || '').split(/\r?\n|,/)[0] || '',
      pincode: /\b([1-9][0-9]{5})\b/.exec(String(c?.address || ''))?.[1] || '' });
  };
  const saveParty = () => run(async () => {
    try { await rpc('einvoice', 'gst_save_party', { p_customer: customer, p_data: party }); toast.success('Customer GST details saved'); await loadMasters(); }
    catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const pickItem = (id: string) => {
    setItem(id);
    const i = masters?.items.find((x) => x.id === id);
    setItemForm({ hsn: i?.gst?.hsn || String(i?.inventory_hs || '').replace(/[^0-9]/g, ''), unit: i?.gst?.unit || String(i?.unit || '').toUpperCase().slice(0, 3),
      is_service: !!i?.gst?.is_service, cess_rate: String(i?.gst?.cess_rate ?? 0) });
  };
  const saveItem = () => run(async () => {
    try { await rpc('einvoice', 'gst_save_item', { p_item: item, p_data: itemForm }); toast.success('Item HSN details saved'); await loadMasters(); }
    catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  const count = (k: string) => Number(data?.counts?.[k] || 0);
  const docsBySource = useMemo(() => new Map((data?.documents || []).map((d) => [d.source_id, d])), [data?.documents]);

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="GST e-invoicing didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={6} columns={5} />}</div>;

  const sources = [...data.invoices, ...data.credit_notes];

  return (
    <div className="stack">
      <AccountingNav />
      <div className="page-head">
        <div>
          <h1>GST e-invoice (India)</h1>
          <span className="muted">Register B2B, SEZ and export invoices and credit notes with the GST Invoice Registration Portal (IRP). It gives back an IRN and a signed QR code, which print on the invoice. Make e-way bills from the IRN when goods move.</span>
        </div>
      </div>

      {data.is_demo && <p className="notice">This is a demo company, so nothing is ever sent to the IRP.</p>}
      <p className="small muted">E-invoicing is required once your aggregate annual turnover in any year since 2017-18 is above INR 5 crore. If it is INR 10 crore or more, an invoice must be registered within 30 days of its date. Invoices to consumers (B2C) don’t need an IRN.</p>

      {(form.enabled && !allCreds) || count('rejected') + count('failed') > 0 ? (
        <div className={`card ${kit.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {form.enabled && !allCreds && <li>E-invoicing is on but the IRP {env} API credentials or public key aren’t all saved. Documents wait until they are.</li>}
            {count('rejected') > 0 && <li><b>{count('rejected')}</b> refused by the IRP or missing details. Open each one below to see why.</li>}
            {count('failed') > 0 && <li><b>{count('failed')}</b> waiting to be tried again (the IRP couldn’t be reached).</li>}
          </ul>
        </div>
      ) : null}

      <div className="card">
        <h2>Your business</h2>
        <div className="form-grid">
          <label>GSTIN<input value={form.gstin} maxLength={15} disabled={!manager} onChange={(e) => { const g = e.target.value.toUpperCase().replace(/\s/g, ''); setForm({ ...form, gstin: g, state_code: /^[0-9]{2}/.test(g) ? g.slice(0, 2) : form.state_code }); }} /></label>
          <label>Legal name (as on GST registration)<input value={form.legal_name} disabled={!manager} onChange={(e) => set('legal_name', e.target.value)} /></label>
          <label>Trade name<input value={form.trade_name} disabled={!manager} onChange={(e) => set('trade_name', e.target.value)} /></label>
          <label>Address line 1<input value={form.address1} disabled={!manager} onChange={(e) => set('address1', e.target.value)} /></label>
          <label>Address line 2<input value={form.address2} disabled={!manager} onChange={(e) => set('address2', e.target.value)} /></label>
          <label>Town or city<input value={form.location} disabled={!manager} onChange={(e) => set('location', e.target.value)} /></label>
          <label>PIN code<input value={form.pincode} inputMode="numeric" maxLength={6} disabled={!manager} onChange={(e) => set('pincode', e.target.value.replace(/[^0-9]/g, ''))} /></label>
          <label>State<select value={form.state_code} disabled={!manager} onChange={(e) => set('state_code', e.target.value)}>
            <option value="">Choose…</option>{STATE_LIST.map(([c, n]) => <option key={c} value={c}>{c} · {n}</option>)}</select></label>
          <label>Phone<input value={form.phone} inputMode="tel" disabled={!manager} onChange={(e) => set('phone', e.target.value)} /></label>
          <label>Email<input value={form.email} type="email" disabled={!manager} onChange={(e) => set('email', e.target.value)} /></label>
          <label>Default HSN or SAC code (when an item has none)<input value={form.default_hsn} inputMode="numeric" maxLength={8} disabled={!manager} onChange={(e) => set('default_hsn', e.target.value.replace(/[^0-9]/g, ''))} /></label>
          <label>Default unit<select value={form.default_unit} disabled={!manager} onChange={(e) => set('default_unit', e.target.value)}>{UNITS.map((u) => <option key={u} value={u}>{u}</option>)}</select></label>
        </div>
        <div className="row-actions">
          <label><input type="checkbox" checked={form.default_is_service} disabled={!manager} onChange={(e) => set('default_is_service', e.target.checked)} /> Lines are services unless an item says otherwise</label>
          <label><input type="checkbox" checked={form.report_within_30} disabled={!manager} onChange={(e) => set('report_within_30', e.target.checked)} /> Turnover INR 10 crore or more (30-day limit applies)</label>
        </div>
      </div>

      <div className="card">
        <h2>IRP API access</h2>
        <p className="small muted">Register for API access on the IRP’s API portal (sandbox first: einv-apisandbox.nic.in, which needs your PAN or GSTIN and the mobile and email registered on the GST portal), create an API user, and paste the details here with the IRP’s public key. Credentials are kept in the vault and never shown again.</p>
        <div className="form-grid">
          <label>Environment<select value={form.environment} disabled={!manager} onChange={(e) => set('environment', e.target.value)}>
            <option value="sandbox">Sandbox (test)</option><option value="production">Production (live)</option></select></label>
          <label>Portal<select value={form.irp} disabled={!manager} onChange={(e) => set('irp', e.target.value)}>
            <option value="nic1">NIC IRP 1 (einvoice1.gst.gov.in)</option><option value="nic2">NIC IRP 2 (einvoice2.gst.gov.in)</option></select></label>
          {env === 'production' && <label>Production API URL (given by the IRP after IP whitelisting)<input value={form.production_url} placeholder="https://…" disabled={!manager} onChange={(e) => set('production_url', e.target.value.trim())} /></label>}
          {CREDS.map((c) => (
            <label key={c.k}>{c.label} ({env}){saved(c.k) ? <span className="small muted"> · saved</span> : null}
              <input type={c.k === 'api_user' || c.k === 'client_id' ? 'text' : 'password'} autoComplete="off" value={creds[c.k] || ''} disabled={!manager}
                placeholder={saved(c.k) ? 'Saved. Type a new one to replace it' : ''} onChange={(e) => setCreds({ ...creds, [c.k]: e.target.value })} /></label>
          ))}
          <label>IRP public key ({env}){data.public_keys?.[env] ? <span className="small muted"> · saved</span> : null}
            <textarea rows={3} value={pubKey} disabled={!manager} placeholder={data.public_keys?.[env] ? 'Saved. Paste a new one to replace it' : 'Paste the public key downloaded from the IRP API portal'} onChange={(e) => setPubKey(e.target.value)} /></label>
        </div>
        <div className="row-actions">
          <label><input type="checkbox" checked={form.enabled} disabled={!manager} onChange={(e) => set('enabled', e.target.checked)} /> E-invoicing on</label>
          <label><input type="checkbox" checked={form.auto} disabled={!manager || !form.enabled} onChange={(e) => set('auto', e.target.checked)} /> Register every new invoice to a GST-registered customer automatically</label>
        </div>
        {form.last_check && <p className="small">{form.last_check.ok ? 'Last sign-in check worked' : `Last sign-in check failed: ${(form.last_check.errors || []).map((e) => e.plain).join(' ')}`} <span className="muted">({new Date(form.last_check.at).toLocaleString()})</span></p>}
        {manager && <div className="row-actions">
          <button className="primary" disabled={busy} onClick={save}>Save settings</button>
          <button className="ghost" disabled={busy || !allCreds || data.is_demo} onClick={check}>Check sign-in</button>
          {CREDS.some((c) => saved(c.k)) && <button className="small ghost" disabled={busy} onClick={clearCreds}>Remove credentials</button>}
        </div>}
      </div>

      <div className="card">
        <h2>Customer GST details</h2>
        <p className="small muted">The IRP needs each buyer’s GSTIN, legal name, address, PIN code and state. For exports the GSTIN is “URP” and the place of supply is “Other country”.</p>
        <label>Customer<select value={customer} onChange={(e) => pickCustomer(e.target.value)}>
          <option value="">Choose a customer…</option>{(masters?.customers || []).map((c) => <option key={c.id} value={c.id}>{c.name}{c.gst?.gstin ? ` · ${c.gst.gstin}` : ''}</option>)}</select></label>
        {customer && <>
          <div className="form-grid">
            <label>Type of supply<select value={party.supply_type} onChange={(e) => setParty({ ...party, supply_type: e.target.value })}>{SUPPLY_TYPES.map((s) => <option key={s.id} value={s.id}>{s.label}</option>)}</select></label>
            {!party.supply_type.startsWith('EXP') && <label>GSTIN<input value={party.gstin} maxLength={15} onChange={(e) => { const g = e.target.value.toUpperCase().replace(/\s/g, ''); setParty({ ...party, gstin: g, state_code: /^[0-9]{2}/.test(g) ? g.slice(0, 2) : party.state_code }); }} /></label>}
            <label>Legal name<input value={party.legal_name} onChange={(e) => setParty({ ...party, legal_name: e.target.value })} /></label>
            <label>Address line 1<input value={party.address1} onChange={(e) => setParty({ ...party, address1: e.target.value })} /></label>
            <label>Town or city<input value={party.location} onChange={(e) => setParty({ ...party, location: e.target.value })} /></label>
            {party.supply_type.startsWith('EXP') ? (
              <label>Country (2-letter code)<input value={party.country} maxLength={2} onChange={(e) => setParty({ ...party, country: e.target.value.toUpperCase() })} /></label>
            ) : <>
              <label>PIN code<input value={party.pincode} inputMode="numeric" maxLength={6} onChange={(e) => setParty({ ...party, pincode: e.target.value.replace(/[^0-9]/g, '') })} /></label>
              <label>State<select value={party.state_code} onChange={(e) => setParty({ ...party, state_code: e.target.value })}>
                <option value="">Choose…</option>{STATE_LIST.map(([c, n]) => <option key={c} value={c}>{c} · {n}</option>)}</select></label>
            </>}
          </div>
          <div className="row-actions"><button disabled={busy} onClick={saveParty}>Save customer</button></div>
        </>}
      </div>

      <div className="card">
        <h2>Item HSN and SAC codes</h2>
        <p className="small muted">Every line needs an HSN code (goods) or SAC code (services, starting 99) of 4, 6 or 8 digits. Turnover above INR 5 crore needs at least 6 digits.</p>
        <label>Item<select value={item} onChange={(e) => pickItem(e.target.value)}>
          <option value="">Choose an item…</option>{(masters?.items || []).map((i) => <option key={i.id} value={i.id}>{i.name}{i.gst?.hsn ? ` · ${i.gst.hsn}` : ''}</option>)}</select></label>
        {item && <>
          <div className="form-grid">
            <label>HSN or SAC code<input value={itemForm.hsn} inputMode="numeric" maxLength={8} onChange={(e) => setItemForm({ ...itemForm, hsn: e.target.value.replace(/[^0-9]/g, '') })} /></label>
            <label>Unit<select value={itemForm.unit} onChange={(e) => setItemForm({ ...itemForm, unit: e.target.value })}><option value="">Company default</option>{UNITS.map((u) => <option key={u} value={u}>{u}</option>)}</select></label>
            <label>Compensation cess %<input value={itemForm.cess_rate} inputMode="decimal" onChange={(e) => setItemForm({ ...itemForm, cess_rate: e.target.value })} /></label>
          </div>
          <div className="row-actions">
            <label><input type="checkbox" checked={itemForm.is_service} onChange={(e) => setItemForm({ ...itemForm, is_service: e.target.checked })} /> This is a service</label>
            <button disabled={busy} onClick={saveItem}>Save item</button>
          </div>
        </>}
      </div>

      <div className="card">
        <h2>Invoices and credit notes</h2>
        <div className="table-wrap"><table>
          <thead><tr><th>Document</th><th>Date</th><th>Customer</th><th className="num">Total</th><th>IRP</th><th></th></tr></thead>
          <tbody>
            {sources.map((s) => {
              const d = docsBySource.get(s.id);
              return (
                <tr key={s.source_type + s.id}>
                  <td>{s.source_type === 'credit_note' ? `Credit note ${s.number}` : s.number}{s.invoice_number && <div className="small muted">against {s.invoice_number}</div>}</td>
                  <td>{formatDate(s.date)}</td><td>{s.customer || '—'}</td><td className="num">{money(s.amount, s.currency || 'INR')}</td>
                  <td>{s.gst_status ? <span className={`badge ${BADGE[s.gst_status] || 'draft'}`}>{LABEL[s.gst_status] || s.gst_status}</span> : <span className="muted small">Not registered</span>}
                    {s.ewb_no && <div className="small">E-way bill {s.ewb_no}</div>}</td>
                  <td><span className="row-actions">
                    {d && <button className="small ghost" onClick={() => setOpen(open === d.id ? null : d.id)} aria-expanded={open === d.id}>{open === d.id ? 'Hide' : 'Details'}</button>}
                    {form.enabled && !['registered', 'cancelled', 'sending', 'demo'].includes(String(s.gst_status)) && <button className="small" disabled={busy} onClick={() => send(s)}>Get IRN</button>}
                  </span></td>
                </tr>);
            })}
            {!sources.length && <tr><td colSpan={6} className="muted">No issued invoices yet.</td></tr>}
          </tbody>
        </table></div>
        {!form.enabled && <p className="small muted">Switch e-invoicing on and save to register documents.</p>}
        {open && docsBySource.size > 0 && (() => { const d = data.documents.find((x) => x.id === open); return d ? <DocDetail d={d} manager={manager} busy={busy} run={run} reload={load} /> : null; })()}
      </div>
    </div>
  );
}

function DocDetail({ d, manager, busy, run, reload }: { d: Doc; manager: boolean; busy: boolean; run: (fn: () => Promise<void>) => void; reload: () => Promise<void> }) {
  const qr = useMemo(() => { try { return d.signed_qr ? qrSvgPath(d.signed_qr) : null; } catch { return null; } }, [d.signed_qr]);
  const [reason, setReason] = useState('2');
  const [remark, setRemark] = useState('');
  const [t, setT] = useState({ distance: '', mode: '1', vehicle_no: '', vehicle_type: 'R', transporter_gstin: '', transporter_name: '', doc_no: '', doc_date: '' });
  const post = (body: Record<string, unknown>, ok: string) => run(async () => {
    try {
      const r = await api.post('/api/gst/action', { tenant: await currentTenantId(), doc_id: d.id, ...body });
      const errs: Problem[] = body.action === 'ewb' ? r.ewb_errors : r.errors;
      if (errs?.length) toast.error('The IRP refused it', { detail: errs.map((e) => e.plain).join(' ') });
      else toast.success(ok);
      await reload();
    } catch (err: any) { toast.error('Didn’t work', { detail: err.message }); }
  });
  return (
    <div className="card" style={{ marginTop: 12 }}>
      <h3>{d.doc_type === 'CRN' ? 'Credit note' : 'Invoice'} {d.number}{d.environment === 'sandbox' && <span className="small muted"> · sandbox</span>}</h3>
      {d.errors?.length > 0 && <ul className="small">{d.errors.map((e, i) => <li key={i}><b>{e.plain}</b>{e.message && e.message !== e.plain ? <span className="muted"> ({e.code}: {e.message})</span> : null}</li>)}</ul>}
      {d.irn && <div className="small">
        <div>IRN <span className="mono">{d.irn}</span></div>
        <div>Acknowledgement {d.ack_no} · {d.ack_date ? new Date(d.ack_date).toLocaleString() : ''}</div>
        {d.cancelled_at && <div><b>Cancelled</b> {new Date(d.cancelled_at).toLocaleString()}</div>}
        {d.ewb_no && <div>E-way bill <b>{d.ewb_no}</b>{d.ewb_valid_till ? `, valid until ${new Date(d.ewb_valid_till).toLocaleString()}` : ''}</div>}
      </div>}
      {qr && <div style={{ width: 160, marginTop: 8 }}><svg viewBox={`0 0 ${qr.size} ${qr.size}`} role="img" aria-label={`Signed QR code for ${d.number}`} shapeRendering="crispEdges" style={{ background: '#fff' }}><path d={qr.path} fill="#000" /></svg></div>}

      {d.status === 'registered' && !d.ewb_no && d.doc_type === 'INV' && <>
        <h4>Make an e-way bill</h4>
        <p className="small muted">Needed when goods worth more than INR 50,000 move. Valid one day for every 200 km. Give the vehicle number, or the transporter’s GSTIN.</p>
        {d.ewb_errors?.length > 0 && <ul className="small">{d.ewb_errors.map((e, i) => <li key={i}><b>{e.plain}</b></li>)}</ul>}
        <div className="form-grid">
          <label>Distance (km)<input value={t.distance} inputMode="numeric" onChange={(e) => setT({ ...t, distance: e.target.value.replace(/[^0-9]/g, '') })} /></label>
          <label>Transport<select value={t.mode} onChange={(e) => setT({ ...t, mode: e.target.value })}>{TRANS_MODES.map((m) => <option key={m.id} value={m.id}>{m.label}</option>)}</select></label>
          <label>Vehicle number<input value={t.vehicle_no} placeholder="KA01AB1234" onChange={(e) => setT({ ...t, vehicle_no: e.target.value.toUpperCase() })} /></label>
          <label>Vehicle type<select value={t.vehicle_type} onChange={(e) => setT({ ...t, vehicle_type: e.target.value })}><option value="R">Regular</option><option value="O">Over-dimensional cargo</option></select></label>
          <label>Transporter GSTIN or id<input value={t.transporter_gstin} maxLength={15} onChange={(e) => setT({ ...t, transporter_gstin: e.target.value.toUpperCase() })} /></label>
          <label>Transporter name<input value={t.transporter_name} onChange={(e) => setT({ ...t, transporter_name: e.target.value })} /></label>
          <label>Transport document number<input value={t.doc_no} maxLength={15} onChange={(e) => setT({ ...t, doc_no: e.target.value })} /></label>
          <label>Transport document date<input type="date" value={t.doc_date} onChange={(e) => setT({ ...t, doc_date: e.target.value })} /></label>
        </div>
        <div className="row-actions"><button disabled={busy || t.distance === ''} onClick={() => post({ action: 'ewb', transport: { ...t, distance: Number(t.distance) } }, 'E-way bill made')}>Make e-way bill</button></div>
      </>}

      {manager && d.status === 'registered' && <>
        <h4>Cancel the IRN</h4>
        {d.can_cancel ? <>
          <p className="small muted">Allowed within 24 hours of the IRN, and only before an e-way bill is made. The same document number can never be registered again.</p>
          <div className="form-grid">
            <label>Reason<select value={reason} onChange={(e) => setReason(e.target.value)}>
              <option value="1">Duplicate</option><option value="2">Data entry mistake</option><option value="3">Order cancelled</option><option value="4">Other</option></select></label>
            <label>Remark<input value={remark} maxLength={100} onChange={(e) => setRemark(e.target.value)} /></label>
          </div>
          <div className="row-actions"><button className="danger" disabled={busy} onClick={async () => { if ((await confirmDialog(`Cancel the IRN for ${d.number}? This can't be undone.`))) post({ action: 'cancel', reason, remark }, 'IRN cancelled'); }}>Cancel IRN</button></div>
        </> : <p className="small muted">{d.ewb_no ? 'An e-way bill was made from this IRN, so it can only be cancelled after the e-way bill is cancelled.' : 'More than 24 hours have passed, so the IRN can’t be cancelled. Issue a credit note instead.'}</p>}
      </>}
    </div>
  );
}
