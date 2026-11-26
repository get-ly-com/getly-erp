import { useCallback, useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { CLASSIFICATIONS, MSIC_HINTS, STATES, TAX_TYPES, UNITS } from '@/lib/myinvois/codes';
import { qrSvgPath } from '@/lib/qr';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Malaysia LHDN MyInvois, connected directly (supabase-migration-1020, pages/api/myinvois/*).
// Invoices and credit notes go to LHDN as UBL 2.1 e-invoices; LHDN answers with a UUID, a long ID
// and a validation link that is printed on the invoice as a QR code. Sales to the public are rolled
// into one consolidated e-invoice a month. Credentials are saved in Vault and never come back here.
export default function MyInvoisPage() {
  return <AppShell><MyInvois /></AppShell>;
}

type Problem = { code: string; plain: string; message?: string; target?: string };
type Doc = {
  id: string; environment: string; doc_type: string; source_type: string; source_id: string; period_start: string | null; period_end: string | null;
  number: string | null; customer_name: string | null; currency: string | null; total: number | null; tax: number | null; status: string; version: string | null;
  submission_uid: string | null; uuid: string | null; long_id: string | null; validation_link: string | null; errors: Problem[];
  attempts: number; next_attempt_at: string | null; submitted_at: string | null; validated_at: string | null; cancelled_at: string | null;
  cancel_reason: string | null; cancel_until: string | null; created_at: string;
};
type Pending = { source_type: 'invoice' | 'credit_note'; source_id: string; number: string; customer: string | null; amount: number; tax: number | null;
  currency: string | null; date: string; buyer_tin: string | null; original_validated?: boolean };
type Settings = Record<string, any>;
type Overview = {
  role: string | null; is_demo: boolean; company: string; settings: Settings | null;
  credentials: Record<'sandbox' | 'production', { client: boolean; certificate: boolean }>;
  counts: Record<string, number>; documents: Doc[]; pending: Pending[];
  tax_rates: { id: string; name: string; rate: number; is_active: boolean; tax_type: string | null; exemption_reason: string | null }[];
  customers: { id: string; name: string; tax_number: string | null; address: string | null; email: string | null; phone: string | null; buyer: Record<string, any> | null }[];
  items: { id: string; name: string; sku: string | null; unit: string | null; classification: string | null; unit_code: string | null; tariff_code: string | null }[];
};
type Tab = 'invoices' | 'consolidated' | 'setup' | 'codes';

const TYPE_NAME: Record<string, string> = { '01': 'Invoice', '02': 'Credit note', '03': 'Debit note', '04': 'Refund note' };
const STATUS: Record<string, { label: string; badge: string }> = {
  queued: { label: 'Waiting to send', badge: 'draft' }, sending: { label: 'Sending', badge: 'sent' },
  submitted: { label: 'With LHDN, being checked', badge: 'sent' }, valid: { label: 'Valid', badge: 'paid' },
  invalid: { label: 'Invalid', badge: 'failed' }, rejected: { label: 'Not sent: needs fixing', badge: 'failed' },
  failed: { label: 'Will try again', badge: 'overdue' }, cancelled: { label: 'Cancelled', badge: 'void' }, demo: { label: 'Demo (not sent)', badge: 'draft' }
};
const when = (v: string | null | undefined) => (v ? new Date(v).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : '');
const lastMonth = () => { const d = new Date(); d.setDate(1); d.setMonth(d.getMonth() - 1); return d.toISOString().slice(0, 7); };

function MyInvois() {
  const account = useAccount();
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab | null>(null);
  const [open, setOpen] = useState<Doc | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Overview>('einvoice', 'my_overview');
      setData(d);
      setError('');
      setTab((t) => t || (d.settings?.tin ? 'invoices' : 'setup'));
      setOpen((o) => (o ? d.documents.find((x) => x.id === o.id) || null : null));
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const manager = data?.role === 'owner' || data?.role === 'admin' || data?.role === 'manager';
  const canEdit = account?.canEdit !== false;

  const head = (
    <div className="page-head">
      <div>
        <h1>MyInvois (Malaysia)</h1>
        <span className="muted">Send e-invoices straight to LHDN. Each one comes back with a UUID and a validation link that is printed on the invoice as a QR code. Sales to the public go into one consolidated e-invoice each month.</span>
      </div>
    </div>
  );
  if (error) return <div className="stack"><AccountingNav />{head}<div className="card"><EmptyState icon="error" title="MyInvois didn’t load" line={error} action={{ label: 'Try again', onClick: load }} /></div></div>;
  if (!data || !tab) return <div className="stack"><AccountingNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={5} columns={6} /></div>;

  const s = data.settings;
  const env = (s?.environment || 'sandbox') as 'sandbox' | 'production';
  const creds = data.credentials[env];

  const submit = (source_type: string, source_id: string) => run(async () => {
    try {
      const tenant = await currentTenantId();
      const r = await api.post('/api/myinvois/submit', { tenant, source_type, source_id });
      if (r.status === 'valid') toast.success('Validated by LHDN', { detail: `UUID ${r.uuid}` });
      else if (r.status === 'submitted') toast.success('Sent to LHDN', { detail: 'LHDN is checking it. The status updates by itself in a few seconds.' });
      else if (r.status === 'demo') toast.info('Demo company', { detail: 'Nothing is ever sent to LHDN from the demo company.' });
      else if (r.status === 'failed') toast.info('Waiting to send', { detail: r.errors?.[0]?.plain || 'It will be tried again automatically.' });
      else toast.error(r.status === 'invalid' ? 'LHDN found problems' : 'Not sent', { detail: r.errors?.[0]?.plain || 'Open it to see why' });
      await load();
    } catch (err: any) { toast.error('Not sent', { detail: err.message }); await load(); }
  });

  const attention = (data.counts.invalid || 0) + (data.counts.rejected || 0);
  return (
    <div className="stack">
      <AccountingNav />
      {head}
      {data.is_demo && <p className="notice">This is the demo company, so nothing is ever sent to LHDN.</p>}
      {env === 'sandbox' && !data.is_demo && <p className="notice">You’re connected to the LHDN sandbox (pre-production). Nothing here counts for tax until you switch to production on the Setup tab.</p>}
      {s && s.enabled && !creds.client && !data.is_demo && <p className="notice">Add your MyInvois client ID and client secret on the Setup tab. Invoices wait until they are saved.</p>}
      {attention > 0 && <p className="notice"><b>{attention}</b> {attention === 1 ? 'e-invoice needs' : 'e-invoices need'} fixing. Open {attention === 1 ? 'it' : 'them'} below to see what LHDN said.</p>}

      <div className="stats">
        <div className="stat"><span className="muted small">Valid</span><strong>{data.counts.valid || 0}</strong></div>
        <div className="stat"><span className="muted small">Being checked</span><strong>{(data.counts.submitted || 0) + (data.counts.sending || 0)}</strong></div>
        <div className="stat"><span className="muted small">Waiting</span><strong>{(data.counts.queued || 0) + (data.counts.failed || 0)}</strong></div>
        <div className="stat"><span className="muted small">Not yet sent</span><strong>{data.pending.length}</strong></div>
      </div>

      <div className="tabs" role="tablist">
        {([['invoices', 'E-invoices'], ['consolidated', 'Monthly consolidated'], ['setup', 'Setup'], ['codes', 'Tax types, buyers and items']] as [Tab, string][]).map(([id, label]) => (
          <button key={id} role="tab" aria-selected={tab === id} className={`${tab === id ? 'active' : ''} always`} onClick={() => setTab(id)}>{label}</button>
        ))}
      </div>

      {tab === 'invoices' && <InvoicesTab data={data} busy={busy} canSend={canEdit && !!s?.enabled} onSubmit={submit} onOpen={setOpen} goSetup={() => setTab('setup')} />}
      {tab === 'consolidated' && <ConsolidatedTab data={data} canEdit={canEdit && !!s?.enabled} onSubmit={submit} onOpen={setOpen} reload={load} />}
      {tab === 'setup' && <SetupTab data={data} manager={manager} reload={load} />}
      {tab === 'codes' && <CodesTab data={data} canEdit={canEdit} reload={load} />}

      <DocDrawer doc={open} canEdit={canEdit} isDemo={data.is_demo} onClose={() => setOpen(null)} onSubmit={submit} reload={load} />
    </div>
  );
}

// ---------- E-invoices ----------

function InvoicesTab({ data, busy, canSend, onSubmit, onOpen, goSetup }: { data: Overview; busy: boolean; canSend: boolean;
  onSubmit: (t: string, id: string) => void; onOpen: (d: Doc) => void; goSetup: () => void }) {
  const [filter, setFilter] = useState<'all' | 'b2b' | 'b2c'>('b2b');
  const pending = data.pending.filter((p) => filter === 'all' || (filter === 'b2b' ? !!p.buyer_tin || p.source_type === 'credit_note' : !p.buyer_tin));
  const b2c = data.pending.filter((p) => !p.buyer_tin && p.source_type === 'invoice').length;
  return (
    <>
      <div className="card">
        <div className="page-head">
          <h2>Not sent yet</h2>
          <div className="row-actions">
            {(['b2b', 'b2c', 'all'] as const).map((f) => (
              <button key={f} className={`small ${filter === f ? '' : 'ghost'}`} onClick={() => setFilter(f)}>
                {f === 'b2b' ? 'Buyers with a TIN' : f === 'b2c' ? `Sales to the public (${b2c})` : 'All'}</button>))}
          </div>
        </div>
        {!data.settings?.enabled && <p className="muted">MyInvois is switched off. <button type="button" className="link" onClick={goSetup}>Set it up</button> to start sending.</p>}
        {filter === 'b2c' && <p className="small muted">Buyers without a TIN can go into the monthly consolidated e-invoice instead. Send one on its own if the buyer asks for an e-invoice: add their TIN under Tax types, buyers and items first.</p>}
        <div className="table-wrap"><table>
          <thead><tr><th>Number</th><th>Type</th><th>Customer</th><th>Date</th><th className="num">Amount</th><th>Buyer TIN</th><th></th></tr></thead>
          <tbody>
            {pending.map((p) => (
              <tr key={p.source_id}>
                <td>{p.number}</td>
                <td>{p.source_type === 'credit_note' ? 'Credit note' : 'Invoice'}</td>
                <td>{p.customer || '—'}</td>
                <td className="small">{formatDate(p.date)}</td>
                <td className="num">{money(p.amount, p.currency || 'MYR')}</td>
                <td className="small">{p.buyer_tin || <span className="muted">None (general public)</span>}</td>
                <td>{canSend && <button className="small" disabled={busy || (p.source_type === 'credit_note' && !p.original_validated)}
                  title={p.source_type === 'credit_note' && !p.original_validated ? 'The original invoice needs a valid e-invoice first' : undefined}
                  onClick={() => onSubmit(p.source_type, p.source_id)}>Send to LHDN</button>}</td>
              </tr>))}
            {!pending.length && <tr><td colSpan={7} className="muted">Nothing waiting here.</td></tr>}
          </tbody>
        </table></div>
      </div>

      <div className="card">
        <h2>Sent to LHDN</h2>
        <div className="table-wrap"><table>
          <thead><tr><th>Number</th><th>Type</th><th>Customer</th><th className="num">Total</th><th>Status</th><th>UUID</th><th>Updated</th></tr></thead>
          <tbody>
            {data.documents.map((d) => {
              const st = STATUS[d.status] || { label: d.status, badge: '' };
              return (
                <tr key={d.id} className="clickable" tabIndex={0} onClick={() => onOpen(d)} onKeyDown={(e) => { if (e.key === 'Enter') onOpen(d); }}>
                  <td>{d.number}</td>
                  <td>{d.source_type === 'consolidated' ? 'Consolidated' : TYPE_NAME[d.doc_type]}</td>
                  <td>{d.customer_name || '—'}</td>
                  <td className="num">{d.total != null ? money(d.total, d.currency || 'MYR') : '—'}</td>
                  <td><span className={`badge ${st.badge}`}>{st.label}</span>{d.errors?.[0] && d.status !== 'valid' && <div className="small muted">{d.errors[0].plain}</div>}</td>
                  <td className="small">{d.uuid || '—'}</td>
                  <td className="small">{when(d.validated_at || d.submitted_at || d.created_at)}</td>
                </tr>);
            })}
            {!data.documents.length && <tr><td colSpan={7} className="muted">Nothing sent yet.</td></tr>}
          </tbody>
        </table></div>
      </div>
    </>
  );
}

// ---------- Monthly consolidated ----------

type Preview = { period_start: string; period_end: string; due_by: string; existing: Doc | null;
  sales: { source_type: string; source_id: string; number: string; date: string; currency: string; total: number; tax: number }[] };

function ConsolidatedTab({ data, canEdit, onSubmit, onOpen, reload }: { data: Overview; canEdit: boolean; onSubmit: (t: string, id: string) => void; onOpen: (d: Doc) => void; reload: () => Promise<void> }) {
  const [month, setMonth] = useState(lastMonth());
  const [preview, setPreview] = useState<Preview | null>(null);
  const { busy, run } = useSubmit();
  const look = useCallback(async () => {
    try { setPreview(await rpc<Preview>('einvoice', 'my_consolidation_preview', { p_month: `${month}-01` })); }
    catch (err: any) { toast.error('Couldn’t load the month', { detail: err.message }); }
  }, [month]);
  useEffect(() => { look(); }, [look]);
  const make = () => run(async () => {
    try {
      const d = await rpc<Doc>('einvoice', 'my_consolidate', { p_month: `${month}-01` });
      toast.success('Consolidated e-invoice made', { detail: `${d.number}: sending it to LHDN now` });
      if (d.status !== 'demo') onSubmit('document', d.id);
      await Promise.all([reload(), look()]);
    } catch (err: any) { toast.error('Not made', { detail: err.message }); }
  });
  const total = preview?.sales.reduce((n, x) => n + Number(x.total || 0), 0) || 0;
  const tax = preview?.sales.reduce((n, x) => n + Number(x.tax || 0), 0) || 0;
  const consolidated = data.documents.filter((d) => d.source_type === 'consolidated');
  return (
    <>
      <div className="card">
        <h2>Sales to the public</h2>
        <p className="small muted">When a buyer doesn’t ask for an e-invoice, LHDN lets you report those sales together in one consolidated e-invoice for the month, sent within 7 days after the month ends. Each sale is one line. Some sales can’t be consolidated (for example cars, domestic flights, and payments to agents or dealers): send those one by one.</p>
        <div className="row-actions">
          <label>Month <input type="month" value={month} max={new Date().toISOString().slice(0, 7)} onChange={(e) => setMonth(e.target.value)} /></label>
        </div>
        {!preview ? <SkeletonTable rows={3} columns={4} /> : preview.existing ? (
          <p>This month already has consolidated e-invoice <button type="button" className="link" onClick={() => onOpen(preview.existing!)}>{preview.existing.number}</button> ({STATUS[preview.existing.status]?.label || preview.existing.status}).</p>
        ) : (
          <>
            <p><b>{preview.sales.length}</b> {preview.sales.length === 1 ? 'sale' : 'sales'} waiting, {money(total, preview.sales[0]?.currency || 'MYR')} including {money(tax, preview.sales[0]?.currency || 'MYR')} tax. Send by <b>{formatDate(preview.due_by)}</b>.</p>
            {preview.sales.length > 0 && <div className="table-wrap"><table>
              <thead><tr><th>Sale</th><th>Kind</th><th>Date</th><th className="num">Total</th><th className="num">Tax</th></tr></thead>
              <tbody>{preview.sales.slice(0, 50).map((x) => (
                <tr key={x.source_id}><td>{x.number}</td><td>{x.source_type === 'order' ? 'Till sale' : 'Invoice'}</td><td className="small">{formatDate(x.date)}</td>
                  <td className="num">{money(x.total, x.currency)}</td><td className="num">{money(x.tax, x.currency)}</td></tr>))}
                {preview.sales.length > 50 && <tr><td colSpan={5} className="muted">and {preview.sales.length - 50} more</td></tr>}</tbody>
            </table></div>}
            {canEdit && <button className="primary" disabled={busy || !preview.sales.length} onClick={make}>Make and send the consolidated e-invoice</button>}
          </>
        )}
      </div>
      <div className="card">
        <h2>Earlier consolidated e-invoices</h2>
        <div className="table-wrap"><table>
          <thead><tr><th>Number</th><th>Month</th><th className="num">Total</th><th>Status</th></tr></thead>
          <tbody>{consolidated.map((d) => (
            <tr key={d.id} className="clickable" onClick={() => onOpen(d)}><td>{d.number}</td><td>{d.period_start?.slice(0, 7)}</td>
              <td className="num">{d.total != null ? money(d.total, d.currency || 'MYR') : '—'}</td><td><span className={`badge ${STATUS[d.status]?.badge || ''}`}>{STATUS[d.status]?.label || d.status}</span></td></tr>))}
            {!consolidated.length && <tr><td colSpan={4} className="muted">None yet.</td></tr>}</tbody>
        </table></div>
      </div>
    </>
  );
}

// ---------- Document drawer ----------

function DocDrawer({ doc, canEdit, isDemo, onClose, onSubmit, reload }: { doc: Doc | null; canEdit: boolean; isDemo: boolean; onClose: () => void;
  onSubmit: (t: string, id: string) => void; reload: () => Promise<void> }) {
  const { busy, run } = useSubmit();
  const [reason, setReason] = useState('');
  useEffect(() => { setReason(''); }, [doc?.id]);
  const qr = useMemo(() => { try { return doc?.validation_link ? qrSvgPath(doc.validation_link) : null; } catch { return null; } }, [doc?.validation_link]);
  if (!doc) return null;
  const st = STATUS[doc.status] || { label: doc.status, badge: '' };
  const canCancel = doc.status === 'valid' && doc.cancel_until && new Date(doc.cancel_until) > new Date();
  const check = () => run(async () => {
    try {
      const tenant = await currentTenantId();
      const r = await api.post('/api/myinvois/status', { tenant, document_id: doc.id });
      toast.info(STATUS[r.status]?.label || r.status);
      await reload();
    } catch (err: any) { toast.error('Couldn’t check', { detail: err.message }); }
  });
  const cancel = () => run(async () => {
    if (!(await confirmDialog('Cancel this e-invoice with LHDN? This can’t be undone. You’d then issue a new one if needed.'))) return;
    try {
      const tenant = await currentTenantId();
      await api.post('/api/myinvois/cancel', { tenant, document_id: doc.id, reason });
      toast.success('Cancelled with LHDN');
      await reload();
    } catch (err: any) { toast.error('Not cancelled', { detail: err.message }); }
  });
  return (
    <Drawer open onClose={onClose} title={`${doc.source_type === 'consolidated' ? 'Consolidated e-invoice' : TYPE_NAME[doc.doc_type]} ${doc.number || ''}`}>
      <div className="stack">
        <p><span className={`badge ${st.badge}`}>{st.label}</span> {doc.environment === 'sandbox' && <span className="muted small">LHDN sandbox</span>}</p>
        <dl className="facts">
          <dt>Customer</dt><dd>{doc.customer_name || '—'}</dd>
          <dt>Total</dt><dd>{doc.total != null ? money(doc.total, doc.currency || 'MYR') : '—'} {doc.tax ? <span className="muted small">(tax {money(doc.tax, doc.currency || 'MYR')})</span> : null}</dd>
          {doc.period_start && <><dt>Month</dt><dd>{formatDate(doc.period_start)} to {formatDate(doc.period_end)}</dd></>}
          {doc.version && <><dt>Format</dt><dd>UBL 2.1 JSON, version {doc.version}{doc.version === '1.1' ? ' (digitally signed)' : ' (not signed)'}</dd></>}
          {doc.submission_uid && <><dt>Submission</dt><dd className="small">{doc.submission_uid}</dd></>}
          {doc.uuid && <><dt>UUID</dt><dd className="small">{doc.uuid}</dd></>}
          {doc.long_id && <><dt>Long ID</dt><dd className="small">{doc.long_id}</dd></>}
          {doc.validated_at && <><dt>Validated</dt><dd>{when(doc.validated_at)}</dd></>}
          {doc.cancelled_at && <><dt>Cancelled</dt><dd>{when(doc.cancelled_at)}{doc.cancel_reason ? `: ${doc.cancel_reason}` : ''}</dd></>}
          {doc.attempts > 1 && doc.status !== 'valid' && <><dt>Tries</dt><dd>{doc.attempts}{doc.next_attempt_at && doc.status === 'failed' ? `, next ${when(doc.next_attempt_at)}` : ''}</dd></>}
        </dl>
        {qr && doc.validation_link && (
          <div>
            <svg viewBox={`0 0 ${qr.size} ${qr.size}`} width={140} height={140} role="img" aria-label="MyInvois validation QR code" shapeRendering="crispEdges"><path d={qr.path} fill="#000" /></svg>
            <div className="small"><a href={doc.validation_link} target="_blank" rel="noreferrer">Open on the LHDN portal</a></div>
          </div>
        )}
        {doc.errors?.length > 0 && doc.status !== 'valid' && (
          <div><h3>What LHDN said</h3><ul>{doc.errors.map((e, i) => <li key={i}>{e.plain}{e.message && e.message !== e.plain && <div className="small muted">{e.code}: {e.message}</div>}</li>)}</ul></div>
        )}
        <div className="row-actions">
          {canEdit && !isDemo && ['queued', 'failed', 'rejected', 'invalid'].includes(doc.status) && <button disabled={busy} onClick={() => onSubmit('document', doc.id)}>{doc.status === 'queued' ? 'Send now' : 'Send again'}</button>}
          {!isDemo && ['submitted', 'valid'].includes(doc.status) && doc.submission_uid && <button className="ghost" disabled={busy} onClick={check}>Check with LHDN</button>}
        </div>
        {canEdit && canCancel && (
          <div className="card">
            <h3>Cancel</h3>
            <p className="small muted">You can cancel until {when(doc.cancel_until)} (72 hours after LHDN validated it). After that, issue a credit note instead.</p>
            <label>Reason<input value={reason} maxLength={300} onChange={(e) => setReason(e.target.value)} placeholder="Wrong buyer details" /></label>
            <button className="danger" disabled={busy || reason.trim().length < 3} onClick={cancel}>Cancel with LHDN</button>
          </div>
        )}
        {doc.status === 'valid' && !canCancel && doc.source_type !== 'consolidated' && <p className="small muted">The 72-hour cancel window has passed. To change it, issue a credit note and send that.</p>}
      </div>
    </Drawer>
  );
}

// ---------- Setup ----------

const FIELDS: { key: string; label: string; hint?: string; wide?: boolean }[] = [
  { key: 'supplier_name', label: 'Registered business name', wide: true },
  { key: 'tin', label: 'TIN', hint: 'For example C25845632020' },
  { key: 'id_value', label: 'Registration number', hint: 'Your new 12-digit SSM number, or NRIC / passport for individuals' },
  { key: 'sst_number', label: 'SST registration number', hint: 'NA if not registered' },
  { key: 'ttx_number', label: 'Tourism tax number', hint: 'NA if not registered' },
  { key: 'msic_code', label: 'MSIC code', hint: '5 digits from your SSM / LHDN profile' },
  { key: 'business_activity', label: 'Business activity description', wide: true },
  { key: 'address1', label: 'Address line 1', wide: true }, { key: 'address2', label: 'Address line 2' }, { key: 'address3', label: 'Address line 3' },
  { key: 'postcode', label: 'Postcode' }, { key: 'city', label: 'City' },
  { key: 'phone', label: 'Phone', hint: 'For example +60123456789' }, { key: 'email', label: 'Email' },
  { key: 'intermediary_tin', label: 'Intermediary TIN (optional)', hint: 'Only if you send on behalf of this company as its intermediary' }
];

function SetupTab({ data, manager, reload }: { data: Overview; manager: boolean; reload: () => Promise<void> }) {
  const [form, setForm] = useState<Settings>(() => ({ environment: 'sandbox', enabled: false, auto_submit: false, id_type: 'BRN', country_code: 'MYS',
    default_classification: '022', default_tax_type: '06', default_unit: 'C62', supplier_name: data.company, ...(data.settings || {}) }));
  const { busy, run } = useSubmit();
  const env = (form.environment || 'sandbox') as 'sandbox' | 'production';
  const [secret, setSecret] = useState({ client_id: '', client_secret: '', cert: '', key: '' });
  const set = (k: string, v: unknown) => setForm((f) => ({ ...f, [k]: v }));
  const save = () => run(async () => {
    try { await rpc('einvoice', 'my_save_settings', { p_data: form }); toast.success('Saved'); await reload(); }
    catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const saveSecret = (kinds: (keyof typeof secret)[], remove = false) => run(async () => {
    try {
      const tenant = await currentTenantId();
      for (const kind of kinds) await api.post('/api/myinvois/credentials', { tenant, environment: env, kind, value: remove ? null : secret[kind] });
      setSecret((x) => ({ ...x, ...Object.fromEntries(kinds.map((k) => [k, ''])) }));
      toast.success(remove ? 'Removed' : 'Saved in the vault', { detail: remove ? undefined : 'It is never shown again, here or anywhere else.' });
      await reload();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const test = () => run(async () => {
    try {
      const tenant = await currentTenantId();
      const r = await api.post('/api/myinvois/test', { tenant });
      if (r.ok) toast.success('Connected to LHDN', { detail: r.message });
      else toast.error('LHDN said no', { detail: r.message });
    } catch (err: any) { toast.error('Couldn’t connect', { detail: err.message }); }
  });
  const c = data.credentials[env];
  const dis = !manager;
  return (
    <>
      <div className="card">
        <h2>Your company as LHDN knows it</h2>
        {!manager && <p className="muted small">Only owners, admins and managers can change these.</p>}
        <div className="form-grid">
          <label>Environment<select value={env} disabled={dis} onChange={(e) => set('environment', e.target.value)}>
            <option value="sandbox">Sandbox (pre-production, for testing)</option><option value="production">Production (counts for tax)</option></select></label>
          <label>Registration type<select value={form.id_type} disabled={dis} onChange={(e) => set('id_type', e.target.value)}>
            <option value="BRN">Business registration (BRN)</option><option value="NRIC">MyKad / MyTentera (NRIC)</option><option value="PASSPORT">Passport</option><option value="ARMY">Army number</option></select></label>
          {FIELDS.map((f) => (
            <label key={f.key} className={f.wide ? 'wide' : undefined}>{f.label}
              <input value={form[f.key] || ''} disabled={dis} list={f.key === 'msic_code' ? 'msic-hints' : undefined} onChange={(e) => set(f.key, e.target.value)} />
              {f.hint && <span className="small muted">{f.hint}</span>}</label>))}
          <datalist id="msic-hints">{MSIC_HINTS.map(([code, name]) => <option key={code} value={code}>{name}</option>)}</datalist>
          <label>State<select value={form.state_code || ''} disabled={dis} onChange={(e) => set('state_code', e.target.value)}>
            <option value="">Choose</option>{STATES.map(([code, name]) => <option key={code} value={code}>{name}</option>)}</select></label>
          <label>Usual classification<select value={form.default_classification} disabled={dis} onChange={(e) => set('default_classification', e.target.value)}>
            {CLASSIFICATIONS.map(([code, name]) => <option key={code} value={code}>{code} {name}</option>)}</select>
            <span className="small muted">Used for lines whose item has no classification of its own</span></label>
          <label>Usual tax type<select value={form.default_tax_type} disabled={dis} onChange={(e) => set('default_tax_type', e.target.value)}>
            {TAX_TYPES.map(([code, name]) => <option key={code} value={code}>{name}</option>)}</select>
            <span className="small muted">Used when a line’s tax rate has no tax type set</span></label>
          <label>Usual unit<select value={form.default_unit} disabled={dis} onChange={(e) => set('default_unit', e.target.value)}>
            {UNITS.map(([code, name]) => <option key={code} value={code}>{name}</option>)}</select></label>
        </div>
        <div className="row-actions">
          <label><input type="checkbox" checked={!!form.enabled} disabled={dis} onChange={(e) => set('enabled', e.target.checked)} /> MyInvois on</label>
          <label><input type="checkbox" checked={!!form.auto_submit} disabled={dis} onChange={(e) => set('auto_submit', e.target.checked)} /> Send each invoice to a buyer with a TIN as soon as it is issued</label>
          {manager && <button className="primary" disabled={busy} onClick={save}>Save</button>}
        </div>
      </div>

      <div className="card">
        <h2>MyInvois login ({env === 'sandbox' ? 'sandbox' : 'production'})</h2>
        <p className="small muted">In the MyInvois portal ({env === 'sandbox' ? 'preprod.myinvois.hasil.gov.my' : 'myinvois.hasil.gov.my'}), go to your taxpayer profile, register an ERP system, and copy the client ID and client secret here. Sandbox and production have different ones. They are saved in the vault and never shown again.</p>
        <p>{c.client ? <span className="badge paid">Client ID and secret saved</span> : <span className="badge draft">Not saved yet</span>}</p>
        {manager && <div className="form-grid">
          <label>Client ID<input value={secret.client_id} autoComplete="off" onChange={(e) => setSecret({ ...secret, client_id: e.target.value })} /></label>
          <label>Client secret<input type="password" value={secret.client_secret} autoComplete="new-password" onChange={(e) => setSecret({ ...secret, client_secret: e.target.value })} /></label>
        </div>}
        {manager && <div className="row-actions">
          <button disabled={busy || secret.client_id.trim().length < 8 || secret.client_secret.trim().length < 8} onClick={() => saveSecret(['client_id', 'client_secret'])}>Save login</button>
          {c.client && <button className="ghost" disabled={busy} onClick={test}>Test the connection</button>}
          {c.client && <button className="ghost danger" disabled={busy} onClick={async () => (await confirmDialog('Remove the saved client ID and secret?')) && saveSecret(['client_id', 'client_secret'], true)}>Remove</button>}
        </div>}
      </div>

      <div className="card">
        <h2>Digital certificate (for signed e-invoices)</h2>
        <p className="small muted">LHDN asks for e-invoices to be digitally signed (version 1.1) with a certificate from a Malaysian certificate authority, issued to your company. Paste the certificate and its private key as PEM text (the blocks that start with -----BEGIN). Without them, e-invoices go as version 1.0, unsigned, which only works where LHDN still accepts it.</p>
        <p>{c.certificate ? <span className="badge paid">Certificate saved: e-invoices are signed</span> : <span className="badge draft">No certificate: e-invoices go unsigned (1.0)</span>}</p>
        {manager && <div className="form-grid">
          <label className="wide">Certificate (PEM)<textarea rows={4} value={secret.cert} spellCheck={false} onChange={(e) => setSecret({ ...secret, cert: e.target.value })} placeholder="-----BEGIN CERTIFICATE-----" /></label>
          <label className="wide">Private key (PEM)<textarea rows={4} value={secret.key} spellCheck={false} autoComplete="off" onChange={(e) => setSecret({ ...secret, key: e.target.value })} placeholder="-----BEGIN PRIVATE KEY-----" /></label>
        </div>}
        {manager && <div className="row-actions">
          <button disabled={busy || !secret.cert.includes('BEGIN CERTIFICATE') || !/BEGIN (RSA |ENCRYPTED )?PRIVATE KEY/.test(secret.key)} onClick={() => saveSecret(['cert', 'key'])}>Save certificate</button>
          {c.certificate && <button className="ghost danger" disabled={busy} onClick={async () => (await confirmDialog('Remove the certificate? E-invoices will then go unsigned.')) && saveSecret(['cert', 'key'], true)}>Remove</button>}
        </div>}
      </div>
    </>
  );
}

// ---------- Codes ----------

function CodesTab({ data, canEdit, reload }: { data: Overview; canEdit: boolean; reload: () => Promise<void> }) {
  const { busy, run } = useSubmit();
  const [buyer, setBuyer] = useState<string | null>(null);
  const [bform, setBform] = useState<Record<string, string>>({});
  const openBuyer = (id: string) => {
    const c = data.customers.find((x) => x.id === id);
    setBuyer(id);
    setBform({ tin: c?.buyer?.tin || '', id_type: c?.buyer?.id_type || 'BRN', id_value: c?.buyer?.id_value || '', sst_number: c?.buyer?.sst_number || '',
      address1: c?.buyer?.address1 || c?.address || '', postcode: c?.buyer?.postcode || '', city: c?.buyer?.city || '', state_code: c?.buyer?.state_code || '',
      country_code: c?.buyer?.country_code || 'MYS', phone: c?.buyer?.phone || c?.phone || '', email: c?.buyer?.email || c?.email || '' });
  };
  const saveBuyer = () => run(async () => {
    try { await rpc('einvoice', 'my_save_buyer', { p_customer: buyer, p_data: bform }); toast.success('Buyer saved'); setBuyer(null); await reload(); }
    catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const saveRate = (id: string, type: string, reason?: string | null) => run(async () => {
    try {
      let why = reason ?? null;
      if (type === 'E' && !why) { why = window.prompt('Why is it exempt? LHDN asks for the reason (for example: Exempted under Sales Tax (Persons Exempted) Order)') || null; if (!why) return; }
      await rpc('einvoice', 'my_save_tax_rate', { p_rate: id, p_tax_type: type || null, p_reason: why });
      await reload();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const saveItem = (id: string, patch: Record<string, string>) => run(async () => {
    const it = data.items.find((x) => x.id === id);
    try { await rpc('einvoice', 'my_save_item', { p_item: id, p_data: { classification: it?.classification || '', unit_code: it?.unit_code || '', tariff_code: it?.tariff_code || '', ...patch } }); await reload(); }
    catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  return (
    <>
      <div className="card">
        <h2>Tax rates</h2>
        <p className="small muted">Tell LHDN which tax each of your rates is. Rates left blank use the usual tax type from Setup.</p>
        <div className="table-wrap"><table>
          <thead><tr><th>Rate</th><th className="num">%</th><th>LHDN tax type</th></tr></thead>
          <tbody>{data.tax_rates.map((r) => (
            <tr key={r.id}><td>{r.name}{!r.is_active && <span className="muted small"> (not in use)</span>}</td><td className="num">{Number(r.rate)}</td>
              <td><select value={r.tax_type || ''} disabled={!canEdit || busy} aria-label={`LHDN tax type for ${r.name}`} onChange={(e) => saveRate(r.id, e.target.value)}>
                <option value="">Use the usual one</option>{TAX_TYPES.map(([code, name]) => <option key={code} value={code}>{name}</option>)}</select>
                {r.tax_type === 'E' && r.exemption_reason && <div className="small muted">{r.exemption_reason}</div>}</td></tr>))}
            {!data.tax_rates.length && <tr><td colSpan={3} className="muted">No tax rates yet.</td></tr>}</tbody>
        </table></div>
      </div>

      <div className="card">
        <h2>Buyers</h2>
        <p className="small muted">Buyers with a TIN get their own e-invoice. Buyers without one go into the monthly consolidated e-invoice, unless they ask for their own.</p>
        <div className="table-wrap"><table>
          <thead><tr><th>Customer</th><th>TIN</th><th>Registration</th><th></th></tr></thead>
          <tbody>{data.customers.map((c) => (
            <tr key={c.id}><td>{c.name}</td><td className="small">{c.buyer?.tin || <span className="muted">{c.tax_number || 'None'}</span>}</td>
              <td className="small">{c.buyer?.id_value ? `${c.buyer.id_type} ${c.buyer.id_value}` : '—'}</td>
              <td>{canEdit && <button className="small ghost" onClick={() => openBuyer(c.id)}>Edit</button>}</td></tr>))}
            {!data.customers.length && <tr><td colSpan={4} className="muted">No customers yet.</td></tr>}</tbody>
        </table></div>
      </div>

      <div className="card">
        <h2>Items</h2>
        <p className="small muted">The LHDN classification for each item. Items left blank use the usual classification from Setup.</p>
        <div className="table-wrap"><table>
          <thead><tr><th>Item</th><th>Classification</th><th>Unit</th><th>Tariff code (goods)</th></tr></thead>
          <tbody>{data.items.map((i) => (
            <tr key={i.id}><td>{i.name}{i.sku && <span className="muted small"> {i.sku}</span>}</td>
              <td><select value={i.classification || ''} disabled={!canEdit || busy} aria-label={`Classification for ${i.name}`} onChange={(e) => saveItem(i.id, { classification: e.target.value })}>
                <option value="">Use the usual one</option>{CLASSIFICATIONS.map(([code, name]) => <option key={code} value={code}>{code} {name}</option>)}</select></td>
              <td><select value={i.unit_code || ''} disabled={!canEdit || busy} aria-label={`Unit for ${i.name}`} onChange={(e) => saveItem(i.id, { unit_code: e.target.value })}>
                <option value="">Use the usual one</option>{UNITS.map(([code, name]) => <option key={code} value={code}>{name}</option>)}</select></td>
              <td><input defaultValue={i.tariff_code || ''} disabled={!canEdit} aria-label={`Tariff code for ${i.name}`} placeholder="9800.00.0010" onBlur={(e) => e.target.value !== (i.tariff_code || '') && saveItem(i.id, { tariff_code: e.target.value })} /></td></tr>))}
            {!data.items.length && <tr><td colSpan={4} className="muted">No stock items yet.</td></tr>}</tbody>
        </table></div>
      </div>

      {buyer && <Drawer open onClose={() => setBuyer(null)} title={`MyInvois details: ${data.customers.find((c) => c.id === buyer)?.name || ''}`}>
        <div className="form-grid">
          <label>TIN<input value={bform.tin} onChange={(e) => setBform({ ...bform, tin: e.target.value })} placeholder="C25845632020" /></label>
          <label>Registration type<select value={bform.id_type} onChange={(e) => setBform({ ...bform, id_type: e.target.value })}>
            <option value="BRN">Business registration (BRN)</option><option value="NRIC">NRIC</option><option value="PASSPORT">Passport</option><option value="ARMY">Army number</option></select></label>
          <label>Registration number<input value={bform.id_value} onChange={(e) => setBform({ ...bform, id_value: e.target.value })} /></label>
          <label>SST number<input value={bform.sst_number} onChange={(e) => setBform({ ...bform, sst_number: e.target.value })} placeholder="NA" /></label>
          <label className="wide">Address<input value={bform.address1} onChange={(e) => setBform({ ...bform, address1: e.target.value })} /></label>
          <label>Postcode<input value={bform.postcode} onChange={(e) => setBform({ ...bform, postcode: e.target.value })} /></label>
          <label>City<input value={bform.city} onChange={(e) => setBform({ ...bform, city: e.target.value })} /></label>
          <label>State<select value={bform.state_code} onChange={(e) => setBform({ ...bform, state_code: e.target.value })}>
            <option value="">Choose</option>{STATES.map(([code, name]) => <option key={code} value={code}>{name}</option>)}</select></label>
          <label>Country code<input value={bform.country_code} maxLength={3} onChange={(e) => setBform({ ...bform, country_code: e.target.value.toUpperCase() })} /></label>
          <label>Phone<input value={bform.phone} onChange={(e) => setBform({ ...bform, phone: e.target.value })} /></label>
          <label>Email<input value={bform.email} onChange={(e) => setBform({ ...bform, email: e.target.value })} /></label>
        </div>
        <div className="row-actions"><button className="primary" disabled={busy} onClick={saveBuyer}>Save</button></div>
      </Drawer>}
    </>
  );
}
