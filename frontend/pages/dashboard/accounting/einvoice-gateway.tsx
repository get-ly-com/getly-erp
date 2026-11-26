import { useCallback, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import Segmented from '@/components/ui/Segmented';
import EInvoiceDownload, { EuSellerForm } from '@/components/EInvoiceDownload';
import kit from '@/styles/accounting.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// E-invoicing gateway (supabase-migration-119, backend accounting-service/einvoice).
// ZATCA direct clearance stays on the E-invoicing page; this sends through a certified network.
export default function EinvoiceGateway() {
  return <AppShell><Gateway /></AppShell>;
}

type Provider = { id: string; name: string; auth: string; countries: string; configured: boolean; env: string[]; missing: string[];
  optional_env: string[]; webhook: { url_path: string; secret_configured: boolean } | null };
type Settings = { provider: string; enabled: boolean; environment: string; seller_country: string | null;
  sender_ids: Record<string, string>; inbound_since: string | null };
type Overview = { role: string; settings: Settings | null; routes: { country: string; provider: string }[];
  counts: Record<string, number>; invoices: { id: string; number: string; customer: string; amount: number; currency: string; date: string }[] };
type Submission = { id: string; invoice_number: string; provider: string; environment: string; buyer_country: string | null; status: string;
  provider_ref: string | null; attempts: number; last_error: string | null; created_at: string; updated_at: string };
type Inbound = { id: string; provider: string; supplier_name: string | null; number: string | null; issue_date: string | null;
  currency: string | null; total: number | null; status: string; capture_id: string | null; capture_status: string | null; received_at: string };

const BADGE: Record<string, string> = { accepted: 'paid', submitted: 'sent', queued: 'draft', rejected: 'failed', cancelled: 'void' };
const ID_FIELDS: [string, string][] = [['peppol_id', 'Peppol participant id (e.g. 0088:5790000435968)'], ['vat', 'VAT number'],
  ['trn', 'TRN (UAE / KSA)'], ['ntn', 'NTN (Pakistan)'], ['gstin', 'GSTIN (India)'], ['street', 'Street'], ['city', 'City'], ['postal_code', 'Postal code']];

function Gateway() {
  const [data, setData] = useState<Overview | null>(null);
  const [providers, setProviders] = useState<Provider[] | null>(null);
  const [subs, setSubs] = useState<Submission[] | null>(null);
  const [inbound, setInbound] = useState<Inbound[] | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<{ provider: string; enabled: boolean; environment: string; seller_country: string; ids: Record<string, string> }>(
    { provider: 'sandbox', enabled: false, environment: 'sandbox', seller_country: '', ids: {} });
  const [route, setRoute] = useState({ country: '', provider: 'peppol_ap' });
  const [invoice, setInvoice] = useState('');
  const [status, setStatus] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Overview>('einvoice', 'gateway_overview');
      setData(d);
      setInvoice((v) => v || d.invoices[0]?.id || '');
      if (d.settings) {
        setForm({ provider: d.settings.provider, enabled: d.settings.enabled, environment: d.settings.environment,
          seller_country: d.settings.seller_country || '', ids: d.settings.sender_ids || {} });
      }
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  const loadLists = useCallback(async () => {
    try {
      const [s, i] = await Promise.all([
        rpc<Submission[]>('einvoice', 'gateway_submissions_list', { p_status: status || null }),
        rpc<Inbound[]>('einvoice', 'gateway_inbound_list')]);
      setSubs(s); setInbound(i);
    } catch (err: any) { toast.error('Could not load the e-invoice log', { detail: err.message }); }
  }, [status]);

  useEffect(() => { load(); api.get('/api/accounting/einvoice/providers').then(setProviders).catch(() => setProviders([])); }, [load]);
  useEffect(() => { loadLists(); }, [loadLists]);
  const refresh = async () => { await Promise.all([load(), loadLists()]); };

  const manager = data?.role === 'owner' || data?.role === 'admin' || data?.role === 'manager';
  const byId = (id: string) => providers?.find((p) => p.id === id);
  const chosen = byId(form.provider);

  const save = () => run(async () => {
    try {
      if (form.enabled && chosen && !chosen.configured) throw new Error(`${chosen.name} is not configured yet. Sign a contract and add its keys first.`);
      await rpc('einvoice', 'gateway_save_settings', { p_provider: form.provider, p_enabled: form.enabled, p_environment: form.environment,
        p_seller_country: form.seller_country || null, p_sender_ids: form.ids });
      toast.success('Gateway settings saved');
      await load();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const saveRoute = (country: string, provider: string | null) => run(async () => {
    try {
      await rpc('einvoice', 'gateway_set_route', { p_country: country, p_provider: provider });
      setRoute({ country: '', provider: route.provider });
      await load();
    } catch (err: any) { toast.error('Route not saved', { detail: err.message }); }
  });
  const sendTo = (path: string, body: Record<string, unknown>, done: string) => run(async () => {
    try {
      const r = await api.post(path, body);
      if (r.status === 'accepted' || r.status === 'submitted') toast.success(done, { detail: `${r.provider}: ${r.status}` });
      else toast.error(`Not accepted (${r.status})`, { detail: r.error || r.validation?.errors?.join('; ') || 'See the log' });
      await refresh();
    } catch (err: any) { toast.error('Not sent', { detail: err.message }); await refresh(); }
  });
  const action = async (id: string, what: 'retry' | 'refresh' | 'cancel') => (what !== 'cancel' || (await confirmDialog('Cancel this e-invoice submission with the provider?'))) && sendTo(`/api/accounting/einvoice/submissions/${id}/${what}`, {},
    what === 'cancel' ? 'Cancelled' : what === 'retry' ? 'Sent again' : 'Status updated');
  const fetchInbound = () => run(async () => {
    try {
      const r = await api.post('/api/accounting/einvoice/inbound/fetch', { provider: form.enabled ? form.provider : 'sandbox' });
      toast.success(`${r.added} new supplier ${r.added === 1 ? 'invoice' : 'invoices'}`, { detail: `${r.received} received from ${r.provider}. New ones are in the bill inbox.` });
      await loadLists();
    } catch (err: any) { toast.error('Nothing was fetched', { detail: err.message }); }
  });

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="E-invoicing didn’t load" message={error} onRetry={refresh} /> : <SkeletonTable rows={6} columns={5} />}</div>;

  const rejected = data.counts.rejected || 0;
  const queued = data.counts.queued || 0;
  const unconfigured = form.enabled && chosen && !chosen.configured;
  const total = Object.values(data.counts).reduce((n, v) => n + Number(v || 0), 0);

  return (
    <div className="stack">
      <AccountingNav />
      <div className="page-head">
        <div>
          <h1>E-invoicing gateway</h1>
          <span className="muted">Send invoices and receive supplier invoices through one certified e-invoicing network, routed by customer country. Off until you choose a provider and its keys are in place.</span>
        </div>
      </div>

      {(rejected > 0 || queued > 0 || unconfigured) && (
        <div className={`card ${kit.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {rejected > 0 && <li><b>{rejected}</b> {rejected === 1 ? 'submission was' : 'submissions were'} rejected. Fix the reason shown and retry. <button type="button" className="link" onClick={() => setStatus('rejected')}>Show rejected</button></li>}
            {queued > 0 && <li><b>{queued}</b> {queued === 1 ? 'submission is' : 'submissions are'} still queued. <button type="button" className="link" onClick={() => setStatus('queued')}>Show queued</button></li>}
            {unconfigured && <li>The gateway is on but {chosen!.name} has no keys yet, so nothing can be sent.</li>}
          </ul>
        </div>
      )}

      <div className="card">
        <h2>Provider</h2>
        {!providers ? <SkeletonTable rows={3} columns={3} /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Provider</th><th>Covers</th><th>Sign-in</th><th>Status</th></tr></thead>
            <tbody>{providers.map((p) => (
              <tr key={p.id}>
                <td><label><input type="radio" name="provider" disabled={!manager} checked={form.provider === p.id}
                  onChange={() => setForm({ ...form, provider: p.id })} /> {p.name}</label></td>
                <td className="small">{p.countries}</td>
                <td className="small">{p.auth}</td>
                <td>{p.configured ? <span className="badge paid">Ready</span>
                  : <><span className="badge draft">Not configured</span>
                    <div className="small muted">Sign a contract and add keys: {p.missing.join(', ')}</div></>}
                  {p.webhook && <div className="small muted">Callbacks: {p.webhook.secret_configured ? 'signed' : 'off (no secret)'}</div>}</td>
              </tr>))}</tbody>
          </table></div>
        )}
        <div className="form-grid">
          <label>Your country<input value={form.seller_country} maxLength={2} disabled={!manager} placeholder="AE"
            onChange={(e) => setForm({ ...form, seller_country: e.target.value.toUpperCase() })} /></label>
          <label>Environment<select value={form.environment} disabled={!manager} onChange={(e) => setForm({ ...form, environment: e.target.value })}>
            <option value="sandbox">Sandbox / test</option><option value="production">Production</option></select></label>
          {ID_FIELDS.map(([k, label]) => (
            <label key={k}>{label}<input value={form.ids[k] || ''} disabled={!manager}
              onChange={(e) => setForm({ ...form, ids: { ...form.ids, [k]: e.target.value } })} /></label>))}
        </div>
        <div className="row-actions">
          <label><input type="checkbox" checked={form.enabled} disabled={!manager}
            onChange={(e) => setForm({ ...form, enabled: e.target.checked })} /> Gateway on</label>
          {manager && <button disabled={busy} onClick={save}>Save</button>}
        </div>
        {form.enabled && chosen && !chosen.configured && <p className="notice">{chosen.name} is not configured — sign a contract and add keys before turning it on.</p>}
      </div>

      <div className="card">
        <h2>Countries</h2>
        <p className="small muted">Invoices go to the provider set for the customer’s country, or else to the provider above.</p>
        <div className="table-wrap"><table>
          <thead><tr><th>Customer country</th><th>Provider</th><th></th></tr></thead>
          <tbody>
            {data.routes.map((r) => (
              <tr key={r.country}><td>{r.country}</td><td>{byId(r.provider)?.name || r.provider}
                {byId(r.provider) && !byId(r.provider)!.configured && <span className="badge draft">Not configured</span>}</td>
                <td>{manager && <button className="small ghost" disabled={busy} onClick={() => saveRoute(r.country, null)}>Remove</button>}</td></tr>))}
            {!data.routes.length && <tr><td colSpan={3} className="muted">No country routes. Everything uses the provider above.</td></tr>}
          </tbody>
        </table></div>
        {manager && <div className="row-actions">
          <input aria-label="Customer country code" value={route.country} maxLength={2} placeholder="DE" onChange={(e) => setRoute({ ...route, country: e.target.value.toUpperCase() })} />
          <select aria-label="Provider for this country" value={route.provider} onChange={(e) => setRoute({ ...route, provider: e.target.value })}>
            {(providers || []).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select>
          <button disabled={busy || route.country.length !== 2} onClick={() => saveRoute(route.country, route.provider)}>Add route</button>
        </div>}
      </div>

      <div className="card">
        <h2>Send</h2>
        {data.invoices.length ? <div className="row-actions">
          <select aria-label="Invoice to send" value={invoice} onChange={(e) => setInvoice(e.target.value)}>
            {data.invoices.map((i) => <option key={i.id} value={i.id}>{i.number} · {i.customer || 'No customer'} · {money(i.amount, i.currency)}</option>)}
          </select>
          {manager && <button disabled={busy || !invoice} onClick={() => sendTo('/api/accounting/einvoice/test', { invoice_id: invoice }, 'Sandbox accepted the invoice')}>Send test (sandbox)</button>}
          {manager && <button className="primary" disabled={busy || !invoice || !data.settings?.enabled}
            onClick={() => sendTo('/api/accounting/einvoice/submissions', { invoice_id: invoice }, 'Invoice sent')}>Send through gateway</button>}
        </div> : <p className="muted">Send an invoice first. Drafts and void invoices aren’t e-invoiced.</p>}
      </div>

      <div className="card">
        <h2>EU e-invoice files (Germany, Belgium, Peppol)</h2>
        <p className="small muted">Download any invoice as XRechnung 3.0.2 (Germany), ZUGFeRD / Factur-X XML (EN 16931 profile) or Peppol BIS Billing 3.0 (Belgium and other Peppol countries). No provider is needed for the file. Germany: every business must be able to receive e-invoices since 1 January 2025 and must send them from 1 January 2027 (turnover over €800,000) or 1 January 2028 (everyone). Belgium: Peppol e-invoices between businesses since 1 January 2026.</p>
        {data.invoices.length ? <div className="row-actions">
          <select aria-label="Invoice for the e-invoice file" value={invoice} onChange={(e) => setInvoice(e.target.value)}>
            {data.invoices.map((i) => <option key={i.id} value={i.id}>{i.number} · {i.customer || 'No customer'} · {money(i.amount, i.currency)}</option>)}
          </select>
          {invoice && <EInvoiceDownload key={invoice} kind="invoice" refId={invoice} className="primary" />}
        </div> : <p className="muted">Send an invoice first. Drafts and void invoices have no e-invoice.</p>}
        <details style={{ marginTop: 12 }}>
          <summary>Your company’s e-invoice details (VAT number, contact, IBAN, Peppol ID)</summary>
          <EuSellerForm manager={manager} />
        </details>
      </div>

      <div className="card">
        <div className="page-head">
          <h2>Submissions</h2>
          <Segmented label="Show submissions" size="sm" value={status} onChange={setStatus}
            options={[{ value: '', label: `All ${total}` }, ...['queued', 'submitted', 'accepted', 'rejected', 'cancelled'].map((s) => ({ value: s, label: `${s.charAt(0).toUpperCase()}${s.slice(1)} ${data.counts[s] || 0}` }))]} />
        </div>
        {subs && <p className="sr-only" role="status" aria-live="polite">{`${subs.length} ${subs.length === 1 ? 'submission' : 'submissions'}`}</p>}
        {!subs ? <SkeletonTable rows={4} columns={6} /> : <div className="table-wrap"><table className={kit.collapse}>
          <thead><tr><th>Invoice</th><th className={kit.lo}>Provider</th><th className={kit.lo}>Country</th><th>Status</th><th>Reference</th><th className={kit.lo}>Updated</th><th></th></tr></thead>
          <tbody>
            {subs.map((s) => (
              <tr key={s.id}>
                <td>{s.invoice_number}</td>
                <td className={kit.lo}>{byId(s.provider)?.name || s.provider}{s.environment !== 'production' && <span className="muted small"> ({s.environment})</span>}</td>
                <td className={kit.lo}>{s.buyer_country || '—'}</td>
                <td><span className={`badge ${BADGE[s.status] || ''}`}>{s.status}</span>
                  {s.last_error && <div className="small muted">{s.last_error}</div>}</td>
                <td className="small">{s.provider_ref || '—'}{s.attempts > 1 && <div className="muted">{s.attempts} tries</div>}</td>
                <td className={`small ${kit.lo}`}>{formatDate(s.updated_at)}</td>
                <td><div className="row-actions">
                  {manager && ['queued', 'rejected'].includes(s.status) && <button className="small" disabled={busy} onClick={() => action(s.id, 'retry')}>Retry</button>}
                  {manager && s.status === 'submitted' && <button className="small" disabled={busy} onClick={() => action(s.id, 'refresh')}>Check status</button>}
                  {manager && ['queued', 'submitted', 'accepted'].includes(s.status) && <button className="small ghost" disabled={busy} onClick={() => action(s.id, 'cancel')}>Cancel</button>}
                </div></td>
              </tr>))}
            {!subs.length && <tr><td colSpan={7} className="muted">{status ? <>No {status} submissions. <button type="button" className="link" onClick={() => setStatus('')}>Show all</button></> : 'Nothing sent yet. Try a sandbox test above.'}</td></tr>}
          </tbody>
        </table></div>}
      </div>

      <div className="card">
        <div className="page-head">
          <h2>Received supplier invoices</h2>
          {manager && <button disabled={busy} onClick={fetchInbound}>Fetch now{form.enabled ? '' : ' (sandbox sample)'}</button>}
        </div>
        {!inbound ? <SkeletonTable rows={3} columns={5} /> : <div className="table-wrap"><table>
          <thead><tr><th>Supplier</th><th>Number</th><th>Date</th><th>Total</th><th>Bill inbox</th></tr></thead>
          <tbody>
            {inbound.map((d) => (
              <tr key={d.id}>
                <td>{d.supplier_name || '—'}<div className="small muted">{byId(d.provider)?.name || d.provider}</div></td>
                <td>{d.number || '—'}</td>
                <td className="small">{d.issue_date ? formatDate(d.issue_date) : '—'}</td>
                <td>{d.total != null ? money(d.total, d.currency || undefined) : '—'}</td>
                <td>{d.capture_id ? <a href="/dashboard/accounting/bill-inbox">{d.capture_status || 'In inbox'}</a> : <span className="muted">{d.status}</span>}</td>
              </tr>))}
            {!inbound.length && <tr><td colSpan={5} className="muted">No supplier e-invoices received yet.</td></tr>}
          </tbody>
        </table></div>}
      </div>
    </div>
  );
}
