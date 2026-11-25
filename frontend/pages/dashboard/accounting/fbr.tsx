import { useCallback, useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { PROVINCES, SCENARIOS } from '@/lib/fbr/di';
import { qrSvgPath } from '@/lib/qr';
import useSubmit from '@/lib/useSubmit';
import kit from '@/styles/accounting.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Pakistan FBR: Digital Invoicing for sales-tax-registered businesses and POS reporting for
// Tier-1 retailers (supabase-migration-1005). Tokens are saved to Vault through /api/fbr/token and
// never come back to the browser.
export default function FbrPage() {
  return <AppShell><Fbr /></AppShell>;
}

type Settings = {
  environment: 'sandbox' | 'production'; di_enabled: boolean; di_auto: boolean; pos_enabled: boolean;
  seller_ntn: string | null; seller_strn: string | null; business_name: string | null; province: string | null; address: string | null;
  default_scenario: string | null; default_hs_code: string | null; default_uom: string | null; default_sale_type: string | null;
  pos_id: string | null; pos_fee: boolean;
};
type Overview = {
  role: string | null; is_demo: boolean; settings: Settings | null;
  tokens: Record<'di_sandbox' | 'di_production' | 'pos_sandbox' | 'pos_production', boolean>;
  counts: Record<string, number>;
  invoices: { id: string; number: string; customer: string | null; amount: number; tax: number | null; currency: string | null; date: string; fbr_status: string | null; fbr_number: string | null }[];
};
type Doc = { id: string; kind: 'di' | 'pos'; environment: string; source_id: string; number: string | null; customer_name: string | null; total: number | null;
  status: string; fbr_number: string | null; errors: { code: string; plain: string; message?: string }[]; attempts: number; updated_at: string };

const EMPTY: Settings = { environment: 'sandbox', di_enabled: false, di_auto: false, pos_enabled: false, seller_ntn: '', seller_strn: '', business_name: '',
  province: '', address: '', default_scenario: '', default_hs_code: '', default_uom: 'Numbers, pieces, units', default_sale_type: '', pos_id: '', pos_fee: false };
const BADGE: Record<string, string> = { accepted: 'paid', valid: 'sent', queued: 'draft', sending: 'sent', failed: 'failed', rejected: 'failed', demo: 'void' };
const LABEL: Record<string, string> = { accepted: 'Accepted', valid: 'Valid (checked only)', queued: 'Waiting', sending: 'Sending', failed: 'Will retry', rejected: 'Rejected', demo: 'Demo' };

function Fbr() {
  const [data, setData] = useState<Overview | null>(null);
  const [docs, setDocs] = useState<Doc[] | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<Settings>(EMPTY);
  const [tokens, setTokens] = useState({ di: '', pos: '' });
  const [kind, setKind] = useState<'' | 'di' | 'pos'>('');
  const [scenario, setScenario] = useState('');
  const [open, setOpen] = useState<string | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Overview>('einvoice', 'fbr_overview');
      setData(d);
      if (d.settings) setForm({ ...EMPTY, ...Object.fromEntries(Object.entries(d.settings).map(([k, v]) => [k, v ?? (typeof (EMPTY as any)[k] === 'string' ? '' : v)])) } as Settings);
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  const loadDocs = useCallback(async () => {
    try { setDocs(await rpc<Doc[]>('einvoice', 'fbr_list', { p_kind: kind || null })); }
    catch (err: any) { toast.error('Could not load the FBR log', { detail: err.message }); }
  }, [kind]);
  useEffect(() => { load(); }, [load]);
  useEffect(() => { loadDocs(); }, [loadDocs]);
  const refresh = () => Promise.all([load(), loadDocs()]);

  const manager = ['owner', 'admin', 'manager'].includes(String(data?.role));
  const env = form.environment;

  const save = () => run(async () => {
    try {
      await rpc('einvoice', 'fbr_save_settings', { p_data: form });
      const tenant = await currentTenantId();
      for (const k of ['di', 'pos'] as const) {
        if (tokens[k].trim()) await api.post('/api/fbr/token', { tenant, environment: env, kind: k, token: tokens[k].trim() });
      }
      setTokens({ di: '', pos: '' });
      toast.success('FBR settings saved');
      await load();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const removeToken = (k: 'di' | 'pos') => run(async () => {
    if (!(await confirmDialog(`Remove the saved ${k === 'di' ? 'Digital Invoicing' : 'POS'} ${env} token?`))) return;
    try { await api.post('/api/fbr/token', { tenant: await currentTenantId(), environment: env, kind: k, token: null }); toast.success('Token removed'); await load(); }
    catch (err: any) { toast.error('Not removed', { detail: err.message }); }
  });

  const send = (k: 'di' | 'pos', id: string, action: 'post' | 'validate' = 'post') => run(async () => {
    try {
      const r = await api.post('/api/fbr/send', { tenant: await currentTenantId(), kind: k, source_id: id, action, scenario: k === 'di' && env === 'sandbox' && scenario ? scenario : null });
      if (r.status === 'accepted') toast.success('FBR accepted it', { detail: `FBR invoice number ${r.fbr_number}` });
      else if (r.status === 'valid') toast.success('FBR says the invoice is valid', { detail: 'Nothing was issued. Press Post to FBR to get the FBR number.' });
      else toast.error(r.status === 'failed' ? 'Not sent yet: it will be tried again' : 'FBR didn’t accept it', { detail: (r.errors || []).map((e: any) => e.plain).join(' ') });
      await refresh();
    } catch (err: any) { toast.error('Not sent', { detail: err.message }); }
  });

  const count = (k: string) => Number(data?.counts[k] || 0);
  const problems = useMemo(() => (docs || []).filter((d) => d.status === 'rejected' || d.status === 'failed'), [docs]);

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="FBR didn’t load" message={error} onRetry={refresh} /> : <SkeletonTable rows={6} columns={5} />}</div>;

  const tokenSaved = (k: 'di' | 'pos') => data.tokens[`${k}_${env}` as keyof Overview['tokens']];
  const set = (k: keyof Settings, v: any) => setForm({ ...form, [k]: v });

  return (
    <div className="stack">
      <AccountingNav />
      <div className="page-head">
        <div>
          <h1>FBR Pakistan</h1>
          <span className="muted">Post sales tax invoices to FBR Digital Invoicing and report till sales through FBR POS integration. FBR gives back an invoice number that goes on the invoice and receipt with a QR code.</span>
        </div>
      </div>

      {data.is_demo && <p className="notice">This is a demo company, so nothing is ever sent to FBR.</p>}

      {(problems.length > 0 || (form.di_enabled && !tokenSaved('di')) || (form.pos_enabled && (!tokenSaved('pos') || !form.pos_id))) && (
        <div className={`card ${kit.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {form.di_enabled && !tokenSaved('di') && <li>Digital Invoicing is on but there is no {env} security token yet. Get it from IRIS (Digital Invoicing) and paste it below.</li>}
            {form.pos_enabled && (!tokenSaved('pos') || !form.pos_id) && <li>POS reporting is on but the POS ID or {env} POS token is missing. Till sales wait until they are saved.</li>}
            {count('di:rejected') + count('pos:rejected') > 0 && <li><b>{count('di:rejected') + count('pos:rejected')}</b> rejected by FBR. Open each one below to see why.</li>}
            {count('di:failed') + count('pos:failed') > 0 && <li><b>{count('di:failed') + count('pos:failed')}</b> waiting to be tried again (FBR couldn’t be reached or a token is missing).</li>}
          </ul>
        </div>
      )}

      <div className="card">
        <h2>Your business with FBR</h2>
        <div className="form-grid">
          <label>Environment<select value={form.environment} disabled={!manager} onChange={(e) => set('environment', e.target.value)}>
            <option value="sandbox">Sandbox (test with FBR)</option><option value="production">Production (live)</option></select></label>
          <label>NTN (7 digits) or CNIC (13 digits)<input value={form.seller_ntn || ''} inputMode="numeric" disabled={!manager} onChange={(e) => set('seller_ntn', e.target.value.replace(/[^0-9]/g, ''))} /></label>
          <label>Sales tax registration number (STRN)<input value={form.seller_strn || ''} disabled={!manager} onChange={(e) => set('seller_strn', e.target.value)} /></label>
          <label>Business name as registered<input value={form.business_name || ''} disabled={!manager} onChange={(e) => set('business_name', e.target.value)} /></label>
          <label>Province<select value={form.province || ''} disabled={!manager} onChange={(e) => set('province', e.target.value)}>
            <option value="">Choose…</option>{PROVINCES.map((p) => <option key={p} value={p}>{p}</option>)}</select></label>
          <label>Business address<input value={form.address || ''} disabled={!manager} onChange={(e) => set('address', e.target.value)} /></label>
        </div>
      </div>

      <div className="card">
        <h2>Digital Invoicing</h2>
        <p className="small muted">For sales-tax-registered businesses. Each sales invoice is posted to FBR, which returns the FBR invoice number for the invoice and its QR code.</p>
        <div className="form-grid">
          <label>Default HS code (when an item has none)<input value={form.default_hs_code || ''} placeholder="0101.2100" disabled={!manager} onChange={(e) => set('default_hs_code', e.target.value)} /></label>
          <label>Default unit of measure<input value={form.default_uom || ''} disabled={!manager} onChange={(e) => set('default_uom', e.target.value)} /></label>
          <label>Default sale type<input value={form.default_sale_type || ''} placeholder="Goods at standard rate (default)" disabled={!manager} onChange={(e) => set('default_sale_type', e.target.value)} /></label>
          <label>Sandbox scenario (testing only)<select value={form.default_scenario || ''} disabled={!manager} onChange={(e) => set('default_scenario', e.target.value)}>
            <option value="">Pick by buyer (SN001 registered, SN002 unregistered)</option>{SCENARIOS.map((x) => <option key={x.id} value={x.id}>{x.id} · {x.label}</option>)}</select></label>
          <label>Security token ({env}){tokenSaved('di') ? <span className="small muted"> · saved</span> : null}
            <input type="password" autoComplete="off" value={tokens.di} placeholder={tokenSaved('di') ? 'Saved. Paste a new one to replace it' : 'Paste the token from IRIS'} disabled={!manager} onChange={(e) => setTokens({ ...tokens, di: e.target.value })} /></label>
        </div>
        <div className="row-actions">
          <label><input type="checkbox" checked={form.di_enabled} disabled={!manager} onChange={(e) => set('di_enabled', e.target.checked)} /> Digital Invoicing on</label>
          <label><input type="checkbox" checked={form.di_auto} disabled={!manager || !form.di_enabled} onChange={(e) => set('di_auto', e.target.checked)} /> Post every new invoice automatically</label>
          {manager && tokenSaved('di') && <button className="small ghost" disabled={busy} onClick={() => removeToken('di')}>Remove token</button>}
        </div>
      </div>

      <div className="card">
        <h2>POS integration (Tier-1 retail)</h2>
        <p className="small muted">Every completed sale on the shop till is reported to FBR and the FBR invoice number and QR code print on the receipt. Sales rung up offline are reported when the connection is back.</p>
        <div className="form-grid">
          <label>POS ID (from IRIS)<input value={form.pos_id || ''} inputMode="numeric" disabled={!manager} onChange={(e) => set('pos_id', e.target.value.replace(/[^0-9]/g, ''))} /></label>
          <label>POS token ({env}){tokenSaved('pos') ? <span className="small muted"> · saved</span> : null}
            <input type="password" autoComplete="off" value={tokens.pos} placeholder={tokenSaved('pos') ? 'Saved. Paste a new one to replace it' : 'Paste the POS token'} disabled={!manager} onChange={(e) => setTokens({ ...tokens, pos: e.target.value })} /></label>
        </div>
        <div className="row-actions">
          <label><input type="checkbox" checked={form.pos_enabled} disabled={!manager} onChange={(e) => set('pos_enabled', e.target.checked)} /> Report till sales to FBR</label>
          <label><input type="checkbox" checked={form.pos_fee} disabled={!manager || !form.pos_enabled} onChange={(e) => set('pos_fee', e.target.checked)} /> Report FBR’s Re 1 POS service fee with each sale</label>
          {manager && tokenSaved('pos') && <button className="small ghost" disabled={busy} onClick={() => removeToken('pos')}>Remove token</button>}
        </div>
        {manager && <div className="row-actions"><button className="primary" disabled={busy} onClick={save}>Save FBR settings</button></div>}
      </div>

      <div className="card">
        <h2>Invoices</h2>
        {env === 'sandbox' && form.di_enabled && (
          <div className="row-actions">
            <label>Scenario for the next send<select value={scenario} onChange={(e) => setScenario(e.target.value)}>
              <option value="">Default</option>{SCENARIOS.map((x) => <option key={x.id} value={x.id}>{x.id} · {x.label}</option>)}</select></label>
          </div>
        )}
        <div className="table-wrap"><table>
          <thead><tr><th>Invoice</th><th>Date</th><th>Customer</th><th className="num">Total</th><th>FBR</th><th></th></tr></thead>
          <tbody>
            {data.invoices.map((i) => (
              <tr key={i.id}>
                <td>{i.number}</td><td>{formatDate(i.date)}</td><td>{i.customer || '—'}</td><td className="num">{money(i.amount, i.currency || 'PKR')}</td>
                <td>{i.fbr_status ? <span className={`badge ${BADGE[i.fbr_status] || 'draft'}`}>{LABEL[i.fbr_status] || i.fbr_status}</span> : <span className="muted small">Not sent</span>}
                  {i.fbr_number && <div className="small mono">{i.fbr_number}</div>}</td>
                <td>{form.di_enabled && i.fbr_status !== 'accepted' && <span className="row-actions">
                  <button className="small ghost" disabled={busy} onClick={() => send('di', i.id, 'validate')}>Check</button>
                  <button className="small" disabled={busy} onClick={() => send('di', i.id)}>Post to FBR</button></span>}</td>
              </tr>))}
            {!data.invoices.length && <tr><td colSpan={6} className="muted">No issued invoices yet.</td></tr>}
          </tbody>
        </table></div>
        {!form.di_enabled && <p className="small muted">Switch Digital Invoicing on and save to post invoices.</p>}
      </div>

      <div className="card">
        <h2>FBR log</h2>
        <div className="row-actions">
          <select aria-label="Show" value={kind} onChange={(e) => setKind(e.target.value as any)}>
            <option value="">Invoices and till sales</option><option value="di">Invoices (Digital Invoicing)</option><option value="pos">Till sales (POS)</option></select>
          <button className="small ghost" onClick={refresh}>Refresh</button>
        </div>
        {!docs ? <SkeletonTable rows={4} columns={5} /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>What</th><th>Number</th><th className="num">Total</th><th>Status</th><th>FBR invoice number</th><th>Updated</th><th></th></tr></thead>
            <tbody>
              {docs.map((d) => (
                <Row key={d.id} d={d} open={open === d.id} onToggle={() => setOpen(open === d.id ? null : d.id)}
                  onSend={d.status !== 'accepted' && d.status !== 'demo' && (d.kind === 'pos' ? form.pos_enabled : form.di_enabled) ? () => send(d.kind, d.source_id) : undefined} busy={busy} />))}
              {!docs.length && <tr><td colSpan={7} className="muted">Nothing sent to FBR yet.</td></tr>}
            </tbody>
          </table></div>
        )}
      </div>
    </div>
  );
}

function Row({ d, open, onToggle, onSend, busy }: { d: Doc; open: boolean; onToggle: () => void; onSend?: () => void; busy: boolean }) {
  const qr = useMemo(() => { try { return d.fbr_number ? qrSvgPath(d.fbr_number) : null; } catch { return null; } }, [d.fbr_number]);
  return (
    <>
      <tr>
        <td>{d.kind === 'pos' ? 'Till sale' : 'Invoice'}{d.environment === 'sandbox' && <span className="small muted"> · sandbox</span>}</td>
        <td>{d.kind === 'pos' ? `#${d.number}` : d.number}{d.customer_name && <div className="small muted">{d.customer_name}</div>}</td>
        <td className="num">{d.total != null ? money(d.total, 'PKR') : '—'}</td>
        <td><span className={`badge ${BADGE[d.status] || 'draft'}`}>{LABEL[d.status] || d.status}</span>{d.attempts > 1 && <div className="small muted">{d.attempts} tries</div>}</td>
        <td className="mono small">{d.fbr_number || '—'}</td>
        <td className="small">{new Date(d.updated_at).toLocaleString()}</td>
        <td><span className="row-actions">
          {(d.errors?.length > 0 || qr) && <button className="small ghost" onClick={onToggle} aria-expanded={open}>{open ? 'Hide' : 'Details'}</button>}
          {onSend && <button className="small" disabled={busy} onClick={onSend}>Send again</button>}</span></td>
      </tr>
      {open && (
        <tr><td colSpan={7}>
          {d.errors?.length > 0 && <ul className="small">{d.errors.map((e, i) => <li key={i}><b>{e.plain}</b>{e.message && e.message !== e.plain ? <span className="muted"> ({e.code}: {e.message})</span> : null}</li>)}</ul>}
          {qr && <div style={{ width: 120 }}><svg viewBox={`0 0 ${qr.size} ${qr.size}`} role="img" aria-label={`QR code for FBR invoice ${d.fbr_number}`} shapeRendering="crispEdges" style={{ background: '#fff' }}><path d={qr.path} fill="#000" /></svg></div>}
        </td></tr>
      )}
    </>
  );
}
