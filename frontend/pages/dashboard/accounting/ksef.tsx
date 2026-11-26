import { useCallback, useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import kit from '@/styles/accounting.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Poland: KSeF (Krajowy System e-Faktur). Invoices go straight from Get-ly to the Ministry of
// Finance's KSeF 2.0 as FA(3) XML and come back with a KSeF number and the UPO receipt.
// Database: supabase-migration-995 (einvoice.ksef_*). Server: /api/einvoice/ksef and /api/einvoice/ksef-queue.
export default function KsefPage() {
  return <AppShell><Ksef /></AppShell>;
}

type Env = 'test' | 'demo' | 'production';
type Settings = { environment: Env; nip: string; seller_name: string; address_l1: string; address_l2: string | null; email: string | null;
  phone: string | null; bank_account: string | null; token_hint: Record<string, { last4: string; kind: string; connected_at: string }>;
  last_checked_at: string | null; last_error: string | null };
type Doc = { id: string; environment: Env; source_type: 'invoice' | 'credit_note'; source_id: string; kind: 'VAT' | 'KOR'; number: string;
  customer_name: string | null; issue_date: string | null; currency: string | null; total: number | null; status: string; ksef_number: string | null;
  acquired_at: string | null; has_upo: boolean; message: string | null; attempts: number; next_attempt_at: string | null; created_at: string };
type Candidate = { source_type: 'invoice' | 'credit_note'; source_id: string; number: string; date: string; customer: string | null; total: number; currency: string | null; ksef_status: string | null };
type Overview = { role: string; is_demo: boolean; base_currency: string; settings: Settings | null; connected: boolean;
  counts: Record<string, number>; documents: Doc[]; candidates: Candidate[] };

const ENV_LABEL: Record<Env, string> = { test: 'Test', demo: 'Demo (pre-production)', production: 'Production' };
const STATUS: Record<string, [string, string]> = {
  accepted: ['paid', 'In KSeF'], processing: ['sent', 'KSeF is checking'], sending: ['sent', 'Sending'], queued: ['draft', 'Waiting to send'],
  failed: ['overdue', 'Not sent yet'], rejected: ['failed', 'Rejected']
};
const blank = { environment: 'test' as Env, nip: '', seller_name: '', address_l1: '', address_l2: '', email: '', phone: '', bank_account: '' };

function download(name: string, text: string) {
  const url = URL.createObjectURL(new Blob([text], { type: 'application/xml' }));
  const a = document.createElement('a');
  a.href = url; a.download = name; a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

function Ksef() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState(blank);
  const [token, setToken] = useState('');
  const [show, setShow] = useState<'waiting' | 'all'>('waiting');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Overview>('einvoice', 'ksef_overview');
      setData(d);
      if (d.settings) {
        const s = d.settings;
        setForm({ environment: s.environment, nip: s.nip, seller_name: s.seller_name, address_l1: s.address_l1, address_l2: s.address_l2 || '',
          email: s.email || '', phone: s.phone || '', bank_account: s.bank_account || '' });
      }
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const manager = data?.role === 'owner' || data?.role === 'admin' || data?.role === 'manager';
  const canSend = !!data && data.role !== 'viewer';
  const s = data?.settings || null;
  const env = s?.environment || 'test';
  const hint = s?.token_hint?.[env];
  const dirty = !!s && (form.environment !== s.environment || form.nip !== s.nip || form.seller_name !== s.seller_name
    || form.address_l1 !== s.address_l1 || form.address_l2 !== (s.address_l2 || '') || form.email !== (s.email || '')
    || form.phone !== (s.phone || '') || form.bank_account !== (s.bank_account || ''));

  const post = async (body: Record<string, unknown>) => api.post('/api/einvoice/ksef', { tenant: await currentTenantId(), ...body });

  const save = () => run(async () => {
    try {
      await rpc('einvoice', 'ksef_save_settings', { p_data: form });
      toast.success('KSeF details saved');
      await load();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const connect = (action: 'connect' | 'test_token') => run(async () => {
    try {
      await post(action === 'connect' ? { action, token } : { action });
      setToken('');
      toast.success(action === 'test_token' ? 'Connected to the KSeF test environment with a new test token' : 'KSeF accepted the token. Connected.');
      await load();
    } catch (err: any) { toast.error('Not connected', { detail: err.message }); }
  });
  const check = () => run(async () => {
    try {
      const r = await post({ action: 'check' });
      if (r.ok) toast.success('KSeF sign-in works'); else toast.error('KSeF sign-in failed', { detail: r.message });
      await load();
    } catch (err: any) { toast.error('Couldn’t check', { detail: err.message }); }
  });
  const disconnect = () => run(async () => {
    if (!(await confirmDialog(`Disconnect KSeF ${ENV_LABEL[env].toLowerCase()}? The saved token is deleted. Invoices already in KSeF stay there.`))) return;
    try {
      await rpc('einvoice', 'ksef_disconnect', { p_env: env });
      toast.success('Disconnected');
      await load();
    } catch (err: any) { toast.error('Not disconnected', { detail: err.message }); }
  });
  const send = (c: Candidate) => run(async () => {
    try {
      const r = await post({ action: 'send', source_type: c.source_type, source_id: c.source_id });
      if (r.status === 'accepted') toast.success(`${c.number} is in KSeF`, { detail: `KSeF number ${r.ksef_number}` });
      else if (r.status === 'rejected') toast.error(`KSeF rejected ${c.number}`, { detail: r.message });
      else toast.success(r.message || 'Sent');
      await load();
    } catch (err: any) { toast.error(`${c.number} wasn’t sent`, { detail: err.message }); await load(); }
  });
  const refresh = (d: Doc) => run(async () => {
    try {
      const r = await post({ action: 'refresh', document_id: d.id });
      if (r.status === 'accepted') toast.success(`${d.number} is in KSeF`, { detail: r.ksef_number ? `KSeF number ${r.ksef_number}` : r.message });
      else if (r.status === 'rejected') toast.error(`KSeF rejected ${d.number}`, { detail: r.message });
      else toast.success(r.message || 'Updated');
      await load();
    } catch (err: any) { toast.error('Not updated', { detail: err.message }); await load(); }
  });
  const fetchFile = (d: Doc, which: 'xml' | 'upo') => run(async () => {
    try {
      const full = await rpc<{ xml: string; upo_xml: string | null }>('einvoice', 'ksef_document', { p_id: d.id });
      const safe = d.number.replace(/[^\w.-]+/g, '_');
      if (which === 'xml') download(`${safe}_FA3.xml`, full.xml);
      else if (full.upo_xml) download(`${safe}_UPO.xml`, full.upo_xml);
    } catch (err: any) { toast.error('Couldn’t download', { detail: err.message }); }
  });

  const candidates = useMemo(() => (data?.candidates || []).filter((c) => show === 'all' || !c.ksef_status || c.ksef_status === 'rejected'), [data, show]);

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="KSeF didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={6} columns={5} />}</div>;

  const rejected = data.counts.rejected || 0;
  const failed = data.counts.failed || 0;

  return (
    <div className="stack">
      <AccountingNav />
      <div className="page-head">
        <div>
          <h1>KSeF (Poland)</h1>
          <span className="muted">Send invoices and credit notes straight to Poland’s national e-invoice system (KSeF 2.0). Each one comes back with its KSeF number and an official receipt (UPO). No provider in between.</span>
        </div>
      </div>

      <div className="card" role="note" aria-label="Who must use KSeF">
        <h2>Who must use KSeF</h2>
        <ul className="small">
          <li><b>Since 1 February 2026:</b> companies whose 2024 sales were over PLN 200 million (including VAT). Every company receives invoices through KSeF from this date.</li>
          <li><b>Since 1 April 2026:</b> all other VAT-registered businesses.</li>
          <li><b>Until 31 December 2026:</b> a business whose invoices total no more than PLN 10,000 a month (with VAT) may still issue them outside KSeF. From <b>1 January 2027</b> everyone uses KSeF.</li>
        </ul>
        <p className="small muted">Source: Ministry of Finance, ksef.podatki.gov.pl. An invoice counts as issued on the day KSeF accepts it.</p>
      </div>

      {(rejected > 0 || failed > 0 || (s && !data.connected) || s?.last_error) && (
        <div className={`card ${kit.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {s && !data.connected && <li>KSeF isn’t connected for the {ENV_LABEL[env].toLowerCase()} environment yet, so nothing can be sent.</li>}
            {s?.last_error && data.connected && <li>The last sign-in to KSeF failed: {s.last_error}</li>}
            {rejected > 0 && <li><b>{rejected}</b> {rejected === 1 ? 'document was' : 'documents were'} rejected by KSeF. Fix the reason shown, then send again.</li>}
            {failed > 0 && <li><b>{failed}</b> {failed === 1 ? 'document hasn’t' : 'documents haven’t'} gone through yet. They are retried automatically.</li>}
          </ul>
        </div>
      )}

      <div className="card">
        <h2>Company and connection</h2>
        <p className="small muted">These details go on every invoice as the seller (Podmiot1). The NIP must be the one the KSeF token belongs to.</p>
        <div className="form-grid">
          <label>Environment
            <select value={form.environment} disabled={!manager} onChange={(e) => setForm({ ...form, environment: e.target.value as Env })}>
              <option value="test">Test (for trying it out)</option>
              <option value="demo" disabled={data.is_demo}>Demo (pre-production)</option>
              <option value="production" disabled={data.is_demo}>Production (real invoices)</option>
            </select></label>
          <label>NIP<input value={form.nip} disabled={!manager} inputMode="numeric" maxLength={13} placeholder="10 digits"
            onChange={(e) => setForm({ ...form, nip: e.target.value })} /></label>
          <label>Legal name<input value={form.seller_name} disabled={!manager} maxLength={512} onChange={(e) => setForm({ ...form, seller_name: e.target.value })} /></label>
          <label>Street and number<input value={form.address_l1} disabled={!manager} maxLength={512} placeholder="ul. Kwiatowa 1 m. 2"
            onChange={(e) => setForm({ ...form, address_l1: e.target.value })} /></label>
          <label>Postcode and city<input value={form.address_l2} disabled={!manager} maxLength={512} placeholder="00-001 Warszawa"
            onChange={(e) => setForm({ ...form, address_l2: e.target.value })} /></label>
          <label>Email (optional)<input type="email" value={form.email} disabled={!manager} onChange={(e) => setForm({ ...form, email: e.target.value })} /></label>
          <label>Phone (optional)<input value={form.phone} disabled={!manager} maxLength={16} onChange={(e) => setForm({ ...form, phone: e.target.value })} /></label>
          <label>Bank account for payment (optional)<input value={form.bank_account} disabled={!manager} placeholder="PL61 1090 1014 0000 0712 1981 2874"
            onChange={(e) => setForm({ ...form, bank_account: e.target.value })} /></label>
        </div>
        {form.environment === 'production' && (!s || s.environment !== 'production') && <p className="notice">Production sends real invoices with legal effect. Use it only for the company’s own real NIP and a token made in the KSeF taxpayer app.</p>}
        {manager && <div className="row-actions"><button disabled={busy || (!!s && !dirty)} onClick={save}>{s ? 'Save changes' : 'Save'}</button>
          {s && form.nip !== s.nip && <span className="small muted">Changing the NIP disconnects KSeF: a token works for one NIP only.</span>}</div>}

        {s && (
          <>
            <h3>Connection ({ENV_LABEL[env]})</h3>
            {data.connected ? (
              <p>
                <span className="badge paid">Connected</span>{' '}
                <span className="small muted">
                  {hint?.kind === 'test' ? 'Test token' : 'Token'} ending …{hint?.last4}{hint?.connected_at ? `, added ${formatDate(hint.connected_at)}` : ''}
                  {s.last_checked_at ? `. Last sign-in ${formatDate(s.last_checked_at)}${s.last_error ? ' (failed)' : ' (worked)'}` : ''}.
                </span>
              </p>
            ) : <p><span className="badge draft">Not connected</span></p>}
            {manager && (
              <>
                {env === 'test' && (
                  <div className="row-actions">
                    <button disabled={busy || dirty} onClick={() => connect('test_token')}>{data.connected ? 'Make a new test token' : 'Connect with a test token'}</button>
                    <span className="small muted">KSeF’s test environment lets us create a token for NIP {s.nip} in one step. Test invoices have no legal effect.</span>
                  </div>
                )}
                <div className="row-actions">
                  <input aria-label="KSeF token" type="password" autoComplete="off" value={token} placeholder="Paste a KSeF token"
                    onChange={(e) => setToken(e.target.value)} style={{ minWidth: 260 }} />
                  <button disabled={busy || dirty || token.trim().length < 20} onClick={() => connect('connect')}>Connect</button>
                  {data.connected && <button className="ghost" disabled={busy} onClick={check}>Check connection</button>}
                  {data.connected && <button className="ghost" disabled={busy} onClick={disconnect}>Disconnect</button>}
                </div>
                <p className="small muted">
                  {env === 'test' ? 'Or paste a token from the KSeF test taxpayer app. ' : `Create the token in the KSeF ${env === 'demo' ? 'demo' : ''} taxpayer app (Aplikacja Podatnika KSeF) with the “Wystawianie faktur” (InvoiceWrite) and “Przeglądanie faktur” (InvoiceRead) permissions, then paste it here. `}
                  The token is checked with KSeF and kept encrypted on the server. It is never shown again.
                </p>
                {dirty && <p className="small muted">Save your changes before connecting.</p>}
              </>
            )}
          </>
        )}
      </div>

      {s && (
        <div className="card">
          <div className="row-actions" style={{ justifyContent: 'space-between' }}>
            <h2>Send to KSeF</h2>
            <select aria-label="Which documents" value={show} onChange={(e) => setShow(e.target.value as 'waiting' | 'all')}>
              <option value="waiting">Not in KSeF yet</option><option value="all">All from the last 6 months</option>
            </select>
          </div>
          <p className="small muted">Sent invoices and credit notes from the last 6 months. Credit notes go as corrections (KOR) of their invoice. Line VAT rates come from each line’s tax rate (23%, 8%, 5%, 0%, exempt or not taxed).</p>
          {candidates.length ? (
            <div className="table-wrap"><table className={kit.collapse}>
              <thead><tr><th>Number</th><th className={kit.lo}>Date</th><th>Customer</th><th>Total</th><th>KSeF</th><th></th></tr></thead>
              <tbody>{candidates.map((c) => {
                const st = c.ksef_status ? STATUS[c.ksef_status] : null;
                const sendable = !c.ksef_status || c.ksef_status === 'rejected';
                return (
                  <tr key={`${c.source_type}-${c.source_id}`}>
                    <td>{c.number}{c.source_type === 'credit_note' && <span className="muted small"> (credit note)</span>}</td>
                    <td className={kit.lo}>{formatDate(c.date)}</td>
                    <td>{c.customer || '—'}</td>
                    <td>{money(c.total, c.currency || data.base_currency)}</td>
                    <td>{st ? <span className={`badge ${st[0]}`}>{st[1]}</span> : <span className="muted small">Not sent</span>}</td>
                    <td>{canSend && sendable && <button className="small" disabled={busy || !data.connected} onClick={() => send(c)}>{c.ksef_status === 'rejected' ? 'Send again' : 'Send'}</button>}</td>
                  </tr>);
              })}</tbody>
            </table></div>
          ) : <p className="muted">{show === 'waiting' ? 'Everything from the last 6 months is already in KSeF (or nothing has been invoiced yet).' : 'No sent invoices or credit notes in the last 6 months.'}</p>}
        </div>
      )}

      {s && (
        <div className="card">
          <h2>Sent to KSeF</h2>
          {data.documents.length ? (
            <div className="table-wrap"><table className={kit.collapse}>
              <thead><tr><th>Number</th><th>Status</th><th>KSeF number</th><th className={kit.lo}>Total</th><th className={kit.lo}>Sent</th><th></th></tr></thead>
              <tbody>{data.documents.map((d) => {
                const st = STATUS[d.status] || ['draft', d.status];
                return (
                  <tr key={d.id}>
                    <td>{d.number}<div className="small muted">{d.kind === 'KOR' ? 'Correction' : 'Invoice'}{d.customer_name ? ` · ${d.customer_name}` : ''}{d.environment !== 'production' ? ` · ${ENV_LABEL[d.environment]}` : ''}</div></td>
                    <td><span className={`badge ${st[0]}`}>{st[1]}</span>
                      {d.message && d.status !== 'accepted' && <div className="small">{d.message}</div>}
                      {d.status === 'failed' && d.next_attempt_at && <div className="small muted">Next try {formatDate(d.next_attempt_at)}</div>}</td>
                    <td className="small">{d.ksef_number || '—'}{d.status === 'accepted' && !d.has_upo && <div className="muted">UPO on its way</div>}</td>
                    <td className={kit.lo}>{d.total !== null ? money(d.total, d.currency || data.base_currency) : '—'}</td>
                    <td className={kit.lo}>{formatDate(d.acquired_at || d.created_at)}</td>
                    <td className="row-actions">
                      {canSend && ['failed', 'processing'].includes(d.status) && <button className="small" disabled={busy} onClick={() => refresh(d)}>{d.status === 'failed' ? 'Retry now' : 'Check status'}</button>}
                      {canSend && d.status === 'accepted' && !d.has_upo && <button className="small ghost" disabled={busy} onClick={() => refresh(d)}>Get UPO</button>}
                      <button className="small ghost" disabled={busy} onClick={() => fetchFile(d, 'xml')}>FA(3) XML</button>
                      {d.has_upo && <button className="small ghost" disabled={busy} onClick={() => fetchFile(d, 'upo')}>UPO</button>}
                    </td>
                  </tr>);
              })}</tbody>
            </table></div>
          ) : <p className="muted">Nothing sent to KSeF yet.</p>}
        </div>
      )}
    </div>
  );
}
