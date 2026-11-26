import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { Amount, DrawerActions, DrawerHero, DrawerSection, Facts, FilterPills, PageHead, rowOpener } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import FieldError from '@/components/FieldError';
import { celebrate } from '@/components/Celebrate';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { CATEGORIES, categoryName, docStatus, DocStatus, ENVIRONMENTS, EXEMPTIONS, ID_SCHEMES, KIND } from '@/lib/einvoice';
import { qrSvgPath } from '@/lib/qr';
import useSubmit from '@/lib/useSubmit';
import UaeEinvoicing from '@/components/UaeEinvoicing';
import ItalyEinvoicing from '@/components/ItalyEinvoicing';
import FranceEinvoicing from '@/components/FranceEinvoicing';
import ZatcaGoLive from '@/components/ZatcaGoLive';
import { linesForBooks, readZatcaXml, ZatcaDoc } from '@/lib/zatcaRead';
import kit from '@/styles/accounting.module.css';
import e from '@/styles/einvoice.module.css';

export default function EInvoicing() {
  return <AppShell><EInvoicingApp /></AppShell>;
}

type Message = { code: string; category?: string; message: string; plain: string };
type Doc = {
  id: string; environment: string; source_type: string; source_id: string; doc_kind: string; flow: 'clearance' | 'reporting';
  number: string; billing_reference: string | null; customer_name: string | null; icv: number; uuid: string; issue_at: string;
  report_by: string | null; currency: string | null; total_excl: number | null; vat_total: number | null; total_incl: number | null;
  status: DocStatus; zatca_status: string | null; http_status: number | null; warnings: Message[]; errors: Message[];
  attempts: number; next_attempt_at: string | null; submitted_at: string | null; created_at: string; has_xml: boolean; has_cleared: boolean;
};
type Pending = { source_type: 'invoice' | 'credit_note'; source_id: string; number: string; doc_date: string; customer: string; customer_id: string | null; amount: number; currency: string; b2b: boolean };
type Profile = Record<string, any> & { environment: string; status: 'not_started' | 'compliance' | 'checks_passed' | 'active'; has_key: boolean; compliance_checks: any[] | null };
type Rate = { id: string; name: string; rate: number; is_active: boolean; category: string | null; exemption_code: string | null; exemption_reason: string | null };
type Customer = { id: string; name: string; address: string | null; buyer: Record<string, any> | null };
type Scheme = { code: string; country_name: string; name: string; authority: string; status: 'live' | 'planned'; note: string };
type Data = {
  company: string; is_demo: boolean; server_ready: boolean; base_currency: string; schemes: Scheme[]; profile: Profile | null;
  stats: Record<string, number>; documents: Doc[]; pending: Pending[]; rates: Rate[]; customers: Customer[];
  events: { id: string; step: string; ok: boolean; message: string; created_at: string }[];
};

type Tab = 'golive' | 'invoices' | 'imported' | 'setup' | 'details' | 'countries' | 'uae' | 'italy' | 'france';
const when = (v: string | null | undefined) => (v ? new Date(v).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : '');

function EInvoicingApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab | null>(null);
  const [open, setOpen] = useState<string | null>(null);
  const [imported, setImported] = useState<Imported[]>([]);

  const load = useCallback(async () => {
    try {
      const [next, recorded] = await Promise.all([
        rpc<Data>('einvoice', 'overview'),
        rpc<Imported[]>('einvoice', 'imports_list').catch(() => [] as Imported[])
      ]);
      // Documents recorded from InvoiceQ were already cleared there, so they never wait to be sent
      const done = new Set(recorded.map((d) => d.invoice_id).filter(Boolean));
      next.pending = next.pending.filter((x) => !(x.source_type === 'invoice' && done.has(x.source_id)));
      setImported(recorded);
      setData(next);
      setError('');
      setTab((t) => t || (next.profile?.status === 'active' ? 'invoices' : 'setup'));
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    const q = router.query.tab;
    if (q === 'golive' || q === 'invoices' || q === 'imported' || q === 'setup' || q === 'details' || q === 'countries' || q === 'uae' || q === 'italy' || q === 'france') setTab(q);
  }, [router.query.tab]);

  const head = <PageHead title="E-invoicing" line="Send invoices to the tax authority the way the law asks: signed, numbered in an unbroken chain, with a QR code. Saudi Arabia (ZATCA) works today; more countries are on the way." />;

  if (error) return <div className="stack"><AccountingNav />{head}<div className="card"><EmptyState icon="error" title="E-invoicing didn’t load" line={error} action={{ label: 'Try again', onClick: load }} /></div></div>;
  if (!data || !tab) return <div className="stack"><AccountingNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={5} columns={6} /></div>;

  const p = data.profile;
  const env = ENVIRONMENTS.find((x) => x.id === p?.environment);
  return (
    <div className="stack">
      <AccountingNav />
      {head}
      {data.is_demo && <p className="notice">This is the demo company, so nothing is ever sent to ZATCA. Documents are signed with a demo certificate so you can see the XML and QR code. The VAT number is a test one.</p>}
      {!data.server_ready && !data.is_demo && <FieldError block>E-invoicing isn’t switched on for this server yet. An administrator needs to add the server key (see the setup notes).</FieldError>}
      {p && p.environment !== 'production' && !data.is_demo && <p className="notice">You’re connected to ZATCA’s {env?.label.toLowerCase()}. Nothing here counts for tax until you switch to production.</p>}

      <div className="tabs" role="tablist">
        {([['invoices', 'Invoices'], ['golive', 'Saudi go-live'], ['imported', 'From InvoiceQ'], ['setup', 'Setup'], ['details', 'Tax rates and customers'], ['uae', 'UAE'], ['italy', 'Italy'], ['france', 'France'], ['countries', 'Countries']] as [Tab, string][]).map(([id, label]) => (
          <button key={id} role="tab" aria-selected={tab === id} className={`${tab === id ? 'active' : ''} always`} onClick={() => setTab(id)}>{label}</button>
        ))}
      </div>

      {tab === 'invoices' && <InvoicesTab data={data} canEdit={canEdit} onOpen={setOpen} reload={load} goSetup={() => setTab('setup')} />}
      {tab === 'imported' && <ImportTab imported={imported} canEdit={canEdit} reload={load} />}
      {tab === 'setup' && <SetupTab data={data} canEdit={canEdit && account?.isManager !== false} reload={load} />}
      {tab === 'details' && <DetailsTab data={data} canEdit={canEdit} reload={load} />}
      {tab === 'countries' && <CountriesTab schemes={data.schemes} />}
      {tab === 'golive' && <ZatcaGoLive isManager={canEdit && account?.isManager !== false} goTab={setTab} />}
      {tab === 'uae' && <UaeEinvoicing canEdit={canEdit} isManager={canEdit && account?.isManager !== false} />}
      {tab === 'italy' && <ItalyEinvoicing canEdit={canEdit} isManager={canEdit && account?.isManager !== false} />}
      {tab === 'france' && <FranceEinvoicing canEdit={canEdit} isManager={canEdit && account?.isManager !== false} />}

      <DocumentDrawer id={open} isDemo={data.is_demo} canEdit={canEdit} onClose={() => setOpen(null)} reload={load} />
    </div>
  );
}

// ---------- Invoices ----------

type Filter = 'all' | 'attention' | 'waiting' | 'done';

function InvoicesTab({ data, canEdit, onOpen, reload, goSetup }: { data: Data; canEdit: boolean; onOpen: (id: string) => void; reload: () => void; goSetup: () => void }) {
  const [filter, setFilter] = useState<Filter>('all');
  const [busy, setBusy] = useState<string | null>(null);
  const [issuing, setIssuing] = useState<Pending | null>(null);
  const active = data.profile?.status === 'active';
  const docs = data.documents.filter((d) => d.environment === data.profile?.environment || !data.profile);
  const attention = (d: Doc) => d.status === 'rejected' || (d.status === 'failed' && !d.next_attempt_at);
  const waiting = (d: Doc) => ['queued', 'submitting', 'signing'].includes(d.status) || (d.status === 'failed' && !!d.next_attempt_at);
  const shown = docs.filter((d) => filter === 'all' || (filter === 'attention' ? attention(d) : filter === 'waiting' ? waiting(d) : ['cleared', 'reported', 'demo'].includes(d.status)));
  const st = data.stats || {};

  const issue = async (row: Pending, flow?: 'clearance' | 'reporting') => {
    setBusy(row.source_id);
    try {
      const tenant = await currentTenantId();
      const r = await api.post('/api/einvoice/issue', { tenant, source_type: row.source_type, source_id: row.source_id, flow });
      if (r.status === 'cleared' || r.status === 'reported') toast.success(r.status === 'cleared' ? 'Cleared by ZATCA' : 'Reported to ZATCA', { detail: `${row.number} is number ${r.icv} in your invoice chain` });
      else if (r.status === 'demo') toast.success('Signed', { detail: `${row.number} was signed with the demo certificate. Nothing was sent.` });
      else if (r.status === 'rejected') toast.error('ZATCA rejected it', { detail: r.errors?.[0]?.plain || 'Open it to see why' });
      else toast.info('Waiting to send', { detail: 'ZATCA didn’t answer. It will be tried again automatically.' });
      setIssuing(null);
      await reload();
    } catch (err: any) {
      toast.error('Not issued', { detail: err.message });
    } finally { setBusy(null); }
  };

  const needCount = docs.filter(attention).length;

  return (
    <>
      {(needCount > 0 || (st.late || 0) > 0 || (active && data.pending.length > 0)) && (
        <div className={`card ${kit.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {needCount > 0 && <li>{needCount} e-invoice{needCount === 1 ? '' : 's'} rejected or failed and need fixing <button type="button" className="small ghost" onClick={() => setFilter('attention')}>Show them</button></li>}
            {(st.late || 0) > 0 && <li>{st.late} past the 24-hour reporting limit</li>}
            {active && data.pending.length > 0 && <li>{data.pending.length} invoice{data.pending.length === 1 ? '' : 's'} and credit notes not e-invoiced yet</li>}
          </ul>
        </div>
      )}
      <div className="stats">
        <div className="card"><div className="stat-label">Accepted by ZATCA</div><div className="stat-value">{(st.cleared || 0) + (st.reported || 0)}</div><span className="muted">{st.cleared || 0} cleared, {st.reported || 0} reported</span></div>
        <div className="card"><div className="stat-label">Waiting to send</div><div className="stat-value">{(st.waiting || 0) + docs.filter((d) => d.status === 'failed' && d.next_attempt_at).length}</div><span className="muted">{st.late ? `${st.late} past the 24-hour limit` : 'Sent again automatically'}</span></div>
        <div className="card"><div className="stat-label">Need your attention</div><div className="stat-value">{docs.filter(attention).length}</div><span className="muted">{st.rejected || 0} rejected</span></div>
        <div className="card"><div className="stat-label">Not e-invoiced yet</div><div className="stat-value">{data.pending.length}</div><span className="muted">{data.profile ? `Since ${formatDate(data.profile.start_date)}` : 'Finish setup first'}</span></div>
      </div>

      <section className="card">
        <h3 className={e.title}>Ready to e-invoice <span className="muted small">Sent invoices and credit notes dated from your start date. Customers with a VAT number or ID go as standard (B2B, cleared first); the rest as simplified (B2C, reported).</span></h3>
        {!active ? (
          <EmptyState compact icon="settings" title="Finish setup to start" line="Connect your company to ZATCA, and every invoice from your start date shows here, ready to send." action={{ label: 'Open setup', onClick: goSetup }} />
        ) : data.pending.length === 0 ? (
          <EmptyState compact tone="done" icon="check" title="All caught up" line="Every invoice and credit note since your start date has been e-invoiced." />
        ) : (
          <div className="table-wrap">
            <table className={kit.collapse}>
              <thead><tr><th>Document</th><th className={kit.lo}>Date</th><th>Customer</th><th className={kit.lo}>Goes as</th><th className="num">Amount</th><th /></tr></thead>
              <tbody>
                {data.pending.slice(0, 50).map((row) => (
                  <tr key={row.source_id}>
                    <td><strong>{row.number}</strong><div className="muted small">{row.source_type === 'invoice' ? 'Invoice' : 'Credit note'}</div></td>
                    <td className={kit.lo}>{formatDate(row.doc_date)}</td>
                    <td className="wrap">{row.customer}</td>
                    <td className={kit.lo}>{row.b2b ? 'Standard (B2B)' : 'Simplified (B2C)'}</td>
                    <td className="num"><Amount value={row.amount} currency={row.currency} /></td>
                    <td><div className="row-actions">{canEdit && <button className="small" disabled={!!busy} onClick={() => setIssuing(row)}>{busy === row.source_id ? 'Sending…' : 'Issue'}</button>}</div></td>
                  </tr>
                ))}
              </tbody>
            </table>
            {data.pending.length > 50 && <p className="muted small">Showing the newest 50 of {data.pending.length}.</p>}
          </div>
        )}
      </section>

      <section className="card">
        <div className="report-filters">
          <FilterPills<Filter> label="Show" value={filter} onChange={setFilter} options={[
            { id: 'all', label: 'All', count: docs.length },
            { id: 'attention', label: 'Needs attention', count: docs.filter(attention).length },
            { id: 'waiting', label: 'Waiting', count: docs.filter(waiting).length },
            { id: 'done', label: 'Done', count: docs.filter((d) => ['cleared', 'reported', 'demo'].includes(d.status)).length }
          ]} />
        </div>
        {shown.length === 0 ? (
          <EmptyState compact icon={docs.length ? 'search' : 'invoice'} title={docs.length ? 'Nothing here' : 'No e-invoices yet'} line={docs.length ? 'Try another filter.' : 'Issue one from the list above and it shows here with ZATCA’s answer.'} action={docs.length ? { label: 'Clear filters', onClick: () => setFilter('all') } : undefined} />
        ) : (
          <div className="table-wrap">
            <table className={kit.collapse}>
              <thead><tr><th className={kit.lo}>Number</th><th>Document</th><th>Customer</th><th className={kit.lo}>Type</th><th className={kit.lo}>Issued</th><th className="num">Total</th><th className="num">VAT</th><th>Status</th></tr></thead>
              <tbody>
                {shown.map((d) => {
                  const s = docStatus(d);
                  return (
                    <tr key={d.id} {...rowOpener(() => onOpen(d.id))}>
                      <td className={`num ${kit.lo}`}>{d.icv}</td>
                      <td><strong>{d.number}</strong><div className="muted small">{KIND[d.doc_kind]}{d.billing_reference ? ` for ${d.billing_reference}` : ''}</div></td>
                      <td className="wrap">{d.customer_name || 'Walk-in customer'}</td>
                      <td className={kit.lo}>{d.flow === 'clearance' ? 'Standard' : 'Simplified'}</td>
                      <td className={kit.lo}>{formatDate(d.issue_at)}</td>
                      <td className="num"><Amount value={d.total_incl} currency={d.currency || undefined} /></td>
                      <td className="num"><Amount value={d.vat_total} currency={d.currency || undefined} /></td>
                      <td>
                        <span className={`badge ${s.badge}`}>{s.label}</span>
                        {d.errors?.[0] && d.status !== 'cleared' && d.status !== 'reported' && <div className="muted small">{d.errors[0].plain}</div>}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </section>

      {issuing && (
        <Modal title={`Issue ${issuing.number}`} onClose={() => setIssuing(null)}>
          <p>This signs {issuing.source_type === 'invoice' ? 'the invoice' : 'the credit note'} as the next number in your invoice chain and sends it to ZATCA{data.is_demo ? ' (in the demo it is only signed)' : ''}. Once signed it can’t be changed, only corrected with a credit note.</p>
          <div className="form-actions">
            <button className="primary" disabled={!!busy} onClick={() => issue(issuing)}>{issuing.b2b ? 'Send for clearance (B2B)' : 'Report it (B2C)'}</button>
            {data.profile?.invoice_types === '1100' && (
              <button disabled={!!busy} onClick={() => issue(issuing, issuing.b2b ? 'reporting' : 'clearance')}>{issuing.b2b ? 'Send as simplified instead' : 'Send as standard instead'}</button>
            )}
            <button type="button" onClick={() => setIssuing(null)}>Cancel</button>
          </div>
        </Modal>
      )}
    </>
  );
}

function DocumentDrawer({ id, isDemo, canEdit, onClose, reload }: { id: string | null; isDemo: boolean; canEdit: boolean; onClose: () => void; reload: () => void }) {
  const [doc, setDoc] = useState<any | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    setDoc(null);
    setError('');
    if (id) rpc('einvoice', 'document_detail', { p_id: id }).then(setDoc).catch((err) => setError(err.message));
  }, [id]);
  const qr = useMemo(() => { try { return doc?.qr ? qrSvgPath(doc.qr) : null; } catch { return null; } }, [doc?.qr]);

  const download = (text: string, name: string) => {
    const url = URL.createObjectURL(new Blob([text], { type: 'application/xml;charset=utf-8' }));
    const a = document.createElement('a');
    a.href = url; a.download = name;
    document.body.appendChild(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  };
  const send = async () => {
    setBusy(true);
    try {
      const tenant = await currentTenantId();
      if (doc.status === 'failed' && !doc.next_attempt_at) await rpc('einvoice', 'retry_document', { p_doc: doc.id });
      const r = await api.post('/api/einvoice/send', { tenant, document_id: doc.id });
      if (r.status === 'cleared' || r.status === 'reported') { toast.success('Accepted by ZATCA'); celebrate(); }
      else if (r.status === 'rejected') toast.error('ZATCA rejected it', { detail: r.errors?.[0]?.plain });
      else toast.info('Still waiting', { detail: 'ZATCA didn’t answer. It will be tried again automatically.' });
      onClose();
      reload();
    } catch (err: any) { toast.error('Not sent', { detail: err.message }); } finally { setBusy(false); }
  };
  const reissue = async () => {
    setBusy(true);
    try {
      const tenant = await currentTenantId();
      const r = await api.post('/api/einvoice/issue', { tenant, source_type: doc.source_type, source_id: doc.source_id });
      toast.success('Issued again', { detail: `Status: ${r.status}` });
      onClose();
      reload();
    } catch (err: any) { toast.error('Not issued', { detail: err.message }); } finally { setBusy(false); }
  };

  const s = doc ? docStatus(doc) : null;
  const sendable = doc && !isDemo && (doc.status === 'queued' || doc.status === 'failed');
  return (
    <Drawer open={!!id} title={doc?.number || 'E-invoice'} subtitle={doc ? `${KIND[doc.doc_kind]}, ${doc.flow === 'clearance' ? 'standard (B2B)' : 'simplified (B2C)'}` : undefined} onClose={onClose}
      footer={doc && (
        <DrawerActions>
          {doc.signed_xml && <button onClick={() => download(doc.signed_xml, `${doc.number}-signed.xml`)}>Download XML</button>}
          {doc.cleared_xml && <button onClick={() => download(doc.cleared_xml, `${doc.number}-cleared.xml`)}>Download cleared XML</button>}
          {canEdit && sendable && <button className="primary" disabled={busy} onClick={send}>{busy ? 'Sending…' : 'Send now'}</button>}
          {canEdit && doc.status === 'rejected' && <button className="primary" disabled={busy} onClick={reissue}>Issue again</button>}
        </DrawerActions>
      )}>
      {error && <ErrorNotice message={error} />}
      {!doc && !error && <SkeletonTable rows={4} columns={2} />}
      {doc && s && (
        <>
          <DrawerHero label={doc.customer_name || 'Walk-in customer'} value={<Amount value={doc.total_incl} currency={doc.currency} strong />} line={`VAT ${Number(doc.vat_total || 0).toFixed(2)} ${doc.currency || ''}`} pill={<span className={`badge ${s.badge}`}>{s.label}</span>} />
          {doc.errors?.length > 0 && doc.status !== 'cleared' && doc.status !== 'reported' && (
            <DrawerSection title={doc.status === 'rejected' ? 'Why ZATCA rejected it' : 'What went wrong'}><Messages list={doc.errors} kind="error" /></DrawerSection>
          )}
          {doc.warnings?.length > 0 && <DrawerSection title="Warnings from ZATCA"><Messages list={doc.warnings} kind="warning" /></DrawerSection>}
          {doc.status === 'rejected' && <p className="muted small">Fix the details it mentions (on the invoice, the customer or the tax rate), then issue it again. It gets a new number in the chain; the rejected one stays here for your records.</p>}
          <DrawerSection title="Details">
            <Facts items={[
              ['Invoice counter (ICV)', doc.icv],
              ['UUID', <span key="u" className={e.mono}>{doc.uuid}</span>],
              ['Issued', when(doc.issue_at)],
              ['Report by', doc.flow === 'reporting' && !['reported', 'demo'].includes(doc.status) ? when(doc.report_by) : ''],
              ['Corrects', doc.billing_reference],
              ['Environment', ENVIRONMENTS.find((x) => x.id === doc.environment)?.label],
              ['ZATCA status', doc.zatca_status],
              ['Sent', when(doc.submitted_at)],
              ['Tries', doc.attempts || ''],
              ['Next try', doc.status === 'failed' ? when(doc.next_attempt_at) : ''],
              ['Invoice hash', <span key="h" className={e.mono}>{doc.invoice_hash}</span>],
              ['Previous hash', <span key="p" className={e.mono}>{doc.previous_hash}</span>]
            ]} />
          </DrawerSection>
          {qr && (
            <DrawerSection title="QR code">
              <div className={e.qr}>
                <svg viewBox={`0 0 ${qr.size} ${qr.size}`} role="img" aria-label={`QR code for ${doc.number}`} shapeRendering="crispEdges"><path d={qr.path} fill="var(--text)" /></svg>
              </div>
              <p className="muted small">Print this on the invoice. It holds the seller, VAT number, time, totals, the invoice hash and the signature, as ZATCA requires.</p>
            </DrawerSection>
          )}
          <DrawerSection title="History">
            <ul className={e.checks}>
              {(doc.events || []).map((ev: any, i: number) => (
                <li key={i}><span className={`badge ${ev.ok ? 'approved' : 'failed'}`}>{ev.ok ? 'Done' : 'Problem'}</span> {ev.message} <span className="muted small">{when(ev.created_at)}</span></li>
              ))}
            </ul>
          </DrawerSection>
        </>
      )}
    </Drawer>
  );
}

function Messages({ list, kind }: { list: Message[]; kind: 'error' | 'warning' }) {
  return (
    <ul className={e.messages}>
      {list.map((m, i) => (
        <li key={i} className={`${e.message} ${kind === 'error' ? e.error : e.warning}`}>
          <strong>{m.plain}</strong>
          <code>{m.code}{m.message ? `: ${m.message}` : ''}</code>
        </li>
      ))}
    </ul>
  );
}

// ---------- Setup ----------

const FIELDS: [string, string, { ar?: boolean; hint?: string; pattern?: string; required?: boolean }?][] = [
  ['seller_name', 'Legal name (English)', { required: true }],
  ['seller_name_ar', 'Legal name (Arabic)', { ar: true, hint: 'Used on the e-invoice when given' }],
  ['vat_number', 'VAT number', { required: true, pattern: '3[0-9]{13}3', hint: '15 digits, starting and ending with 3' }],
  ['seller_id', 'Registration number', { hint: 'Usually your 10-digit commercial registration (CR)' }],
  ['street', 'Street (English)', { required: true }],
  ['street_ar', 'Street (Arabic)', { ar: true }],
  ['building', 'Building number', { required: true, pattern: '[0-9]{4}', hint: '4 digits' }],
  ['plot', 'Additional number', { hint: 'Optional, from the national address' }],
  ['district', 'District (English)', { required: true }],
  ['district_ar', 'District (Arabic)', { ar: true }],
  ['city', 'City (English)', { required: true }],
  ['city_ar', 'City (Arabic)', { ar: true }],
  ['postal_code', 'Postal code', { required: true, pattern: '[0-9]{5}', hint: '5 digits' }],
  ['region', 'Region', {}],
  ['branch_name', 'Branch name', { hint: 'Goes on the certificate' }],
  ['industry', 'Industry', { hint: 'For example Retail or Wholesale trade' }],
  ['location', 'Branch location', { hint: 'Short national address, like RRRD2929' }]
];

function SetupTab({ data, canEdit, reload }: { data: Data; canEdit: boolean; reload: () => void }) {
  const p = data.profile;
  const [editing, setEditing] = useState(!p);
  const [otp, setOtp] = useState(p?.environment === 'developer' || !p ? '123345' : '');
  const [running, setRunning] = useState<string | null>(null);
  const [checks, setChecks] = useState<any[] | null>(p?.compliance_checks || null);
  useEffect(() => { setChecks(p?.compliance_checks || null); }, [p?.compliance_checks]);
  useEffect(() => { setOtp(p?.environment === 'developer' ? '123345' : ''); }, [p?.environment]);

  const step = async (name: 'compliance' | 'checks' | 'production') => {
    setRunning(name);
    try {
      const tenant = await currentTenantId();
      const r = await api.post('/api/einvoice/onboard', { tenant, step: name, otp });
      if (r.demo) toast.success('Demo certificate ready', { detail: 'You can issue demo e-invoices now. Nothing goes to ZATCA.' });
      else if (name === 'compliance') toast.success('Compliance certificate issued', { detail: 'Next, run the compliance checks.' });
      else if (name === 'checks') {
        setChecks(r.results);
        if (r.status === 'checks_passed') toast.success('All checks passed', { detail: 'One step to go.' });
        else toast.error('Some checks failed', { detail: 'See the list below.' });
      } else { toast.success('Connected to ZATCA', { detail: 'You can issue e-invoices now.' }); celebrate(); }
      await reload();
    } catch (err: any) { toast.error('That step didn’t work', { detail: err.message }); } finally { setRunning(null); }
  };

  const status = p?.status || 'not_started';
  const order = ['details', 'compliance', 'checks', 'production'];
  const at = !p ? 0 : status === 'not_started' ? 1 : status === 'compliance' ? 2 : status === 'checks_passed' ? 3 : 4;
  const cls = (i: number) => `${e.step} ${i < at ? e.done : i === at ? e.current : ''}`;
  const env = ENVIRONMENTS.find((x) => x.id === p?.environment);

  return (
    <div className="stack">
      <ol className={e.steps}>
        <li className={cls(0)}>
          <span className={e.dot}>{at > 0 ? '✓' : 1}</span>
          <div className={e.stepBody}>
            <h3>Your company as registered with ZATCA</h3>
            {p && !editing ? (
              <>
                <p>{p.seller_name}{p.seller_name_ar ? ` · ${p.seller_name_ar}` : ''}, VAT {p.vat_number}{p.seller_id ? `, CR ${p.seller_id}` : ''}</p>
                <p className="muted small">{p.building} {p.street}, {p.district}, {p.city} {p.postal_code} · {env?.label} · e-invoicing from {formatDate(p.start_date)}</p>
                {canEdit && <div><button className="small" onClick={() => setEditing(true)}>Change</button></div>}
              </>
            ) : canEdit ? (
              <ProfileForm profile={p} onDone={() => { setEditing(false); reload(); }} onCancel={p ? () => setEditing(false) : undefined} />
            ) : <p className="muted">An owner or manager sets this up.</p>}
          </div>
        </li>

        {data.is_demo ? (
          <li className={cls(1)}>
            <span className={e.dot}>{status === 'active' ? '✓' : 2}</span>
            <div className={e.stepBody}>
              <h3>Demo certificate</h3>
              <p className="muted">The demo company skips ZATCA. This makes a key and a certificate marked “not issued by ZATCA” so you can try signing.</p>
              {canEdit && p && <div><button className="primary" disabled={!!running} onClick={() => step('compliance')}>{status === 'active' ? 'Make a new demo certificate' : 'Set up demo certificate'}</button></div>}
            </div>
          </li>
        ) : (
          <>
            <li className={cls(1)}>
              <span className={e.dot}>{at > 1 ? '✓' : 2}</span>
              <div className={e.stepBody}>
                <h3>Connect this app to Fatoora</h3>
                <p className="muted">{env?.line} We make a private key here (it never leaves our servers) and send ZATCA a certificate request for it.</p>
                {canEdit && p && (
                  <form className={e.row} onSubmit={(ev) => { ev.preventDefault(); step('compliance'); }}>
                    <label>One-time password<input className={e.otp} inputMode="numeric" pattern="[0-9]{6}" maxLength={6} required value={otp} onChange={(ev) => setOtp(ev.target.value.replace(/\D/g, ''))} /></label>
                    <button className={at === 1 ? 'primary' : ''} disabled={!!running || !data.server_ready}>{running === 'compliance' ? 'Asking ZATCA…' : at > 1 ? 'Start again with a new key' : 'Get compliance certificate'}</button>
                  </form>
                )}
                {at > 1 && <p className="muted small">Restarting makes a new key and a new invoice chain for this environment.</p>}
              </div>
            </li>
            <li className={cls(2)}>
              <span className={e.dot}>{at > 2 ? '✓' : 3}</span>
              <div className={e.stepBody}>
                <h3>Compliance checks</h3>
                <p className="muted">ZATCA checks a sample invoice, credit note and debit note for each kind you issue{p?.invoice_types === '1100' ? ' (standard and simplified, six in all)' : ''}.</p>
                {canEdit && at >= 2 && <div><button className={at === 2 ? 'primary' : ''} disabled={!!running} onClick={() => step('checks')}>{running === 'checks' ? 'Checking…' : checks ? 'Run the checks again' : 'Run compliance checks'}</button></div>}
                {checks && checks.length > 0 && (
                  <ul className={e.checks}>
                    {checks.map((c: any) => (
                      <li key={c.label}>
                        <span className={`badge ${c.ok ? 'approved' : 'failed'}`}>{c.ok ? 'Passed' : 'Failed'}</span> {c.label}
                        {c.warnings?.length > 0 && <span className="muted small">{c.warnings.length} warning{c.warnings.length === 1 ? '' : 's'}</span>}
                        {!c.ok && c.errors?.[0] && <span className="muted small">{c.errors[0].plain} ({c.errors[0].code})</span>}
                      </li>
                    ))}
                  </ul>
                )}
              </div>
            </li>
            <li className={cls(3)}>
              <span className={e.dot}>{at > 3 ? '✓' : 4}</span>
              <div className={e.stepBody}>
                <h3>Production certificate</h3>
                <p className="muted">{at > 3 ? `Connected${p?.cert_expires_at ? `. The certificate is valid until ${formatDate(p.cert_expires_at)}.` : '.'}` : 'With the checks passed, ZATCA issues the certificate used for every real invoice.'}</p>
                {canEdit && at === 3 && <div><button className="primary" disabled={!!running} onClick={() => step('production')}>{running === 'production' ? 'Asking ZATCA…' : 'Get production certificate'}</button></div>}
              </div>
            </li>
          </>
        )}
      </ol>

      {data.events.length > 0 && (
        <section className="card">
          <h3 className={e.title}>Setup history</h3>
          <ul className={e.checks}>
            {data.events.slice(0, 12).map((ev) => (
              <li key={ev.id}><span className={`badge ${ev.ok ? 'approved' : 'failed'}`}>{ev.ok ? 'Done' : 'Problem'}</span> {ev.message} <span className="muted small">{when(ev.created_at)}</span></li>
            ))}
          </ul>
        </section>
      )}

      <section className="card">
        <h3 className={e.title}>What you need from ZATCA</h3>
        <ul className="muted small">
          <li>For the simulation or production environment: access to the Fatoora portal (fatoora.zatca.gov.sa) for your VAT number, to get a one-time password. It lasts an hour.</li>
          <li>Your VAT number, CR number and national address exactly as ZATCA holds them.</li>
          <li>The developer sandbox needs none of this, so you can try everything first.</li>
        </ul>
      </section>
    </div>
  );
}

function ProfileForm({ profile, onDone, onCancel }: { profile: Profile | null; onDone: () => void; onCancel?: () => void }) {
  const [form, setForm] = useState<Record<string, string>>(() => {
    const base: Record<string, string> = { environment: 'developer', invoice_types: '1100', seller_id_scheme: 'CRN', start_date: new Date().toISOString().slice(0, 10) };
    for (const [k] of FIELDS) base[k] = '';
    if (profile) for (const k of Object.keys(base)) if (profile[k] !== null && profile[k] !== undefined) base[k] = String(profile[k]);
    return base;
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm((f) => ({ ...f, [k]: v }));
  const resets = profile && profile.status !== 'not_started' && (profile.environment !== form.environment || profile.vat_number !== form.vat_number || profile.invoice_types !== form.invoice_types);

  const submit = (ev: FormEvent) => {
    ev.preventDefault();
    run(async () => {
      try {
        await rpc('einvoice', 'save_profile', { p_data: form });
        toast.success('Saved', { detail: resets ? 'Onboarding starts again for the new details.' : 'Your ZATCA details are up to date.' });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <form onSubmit={submit}>
      <fieldset className={`form-grid ${e.fields}`} disabled={busy}>
        <label>Environment
          <select value={form.environment} onChange={(ev) => set('environment', ev.target.value)}>
            {ENVIRONMENTS.map((x) => <option key={x.id} value={x.id}>{x.label}</option>)}
          </select>
        </label>
        <label>Invoices you issue
          <select value={form.invoice_types} onChange={(ev) => set('invoice_types', ev.target.value)}>
            <option value="1100">Standard (B2B) and simplified (B2C)</option>
            <option value="1000">Standard (B2B) only</option>
            <option value="0100">Simplified (B2C) only</option>
          </select>
        </label>
        <label>E-invoice documents dated from<input type="date" required value={form.start_date} onChange={(ev) => set('start_date', ev.target.value)} /></label>
        <label>Registration type
          <select value={form.seller_id_scheme} onChange={(ev) => set('seller_id_scheme', ev.target.value)}>
            {ID_SCHEMES.filter((s) => ['CRN', 'MOM', 'MLS', '700', 'SAG', 'OTH'].includes(s.id)).map((s) => <option key={s.id} value={s.id}>{s.label}</option>)}
          </select>
        </label>
        <p className={e.legend}>Company and address</p>
        {FIELDS.map(([k, label, o]) => (
          <label key={k}>{label}
            <input className={o?.ar ? e.rtl : undefined} dir={o?.ar ? 'rtl' : undefined} lang={o?.ar ? 'ar' : undefined} required={o?.required} pattern={o?.pattern}
              maxLength={200} value={form[k]} onChange={(ev) => set(k, ev.target.value)} />
            {o?.hint && <span className="muted small">{o.hint}</span>}
          </label>
        ))}
      </fieldset>
      {resets && <p className="notice">Changing the environment, VAT number or invoice types starts onboarding again, with a new key and invoice chain.</p>}
      {form.environment === 'production' && <p className="notice">Production is live: every document you issue is reported to ZATCA for tax.</p>}
      {error && <ErrorNotice message={error} />}
      <div className="form-actions">
        <button className="primary" disabled={busy}>Save</button>
        {onCancel && <button type="button" onClick={onCancel}>Cancel</button>}
      </div>
    </form>
  );
}

// ---------- Tax rates and customers ----------

function DetailsTab({ data, canEdit, reload }: { data: Data; canEdit: boolean; reload: () => void }) {
  const [buyer, setBuyer] = useState<Customer | null>(null);
  return (
    <div className="stack">
      <section className="card">
        <h3 className={e.title}>How each tax rate is reported <span className="muted small">E-invoices and VAT returns use this. Zero-rated and exempt rates need ZATCA’s reason code.</span></h3>
        {data.rates.length === 0 ? (
          <EmptyState compact icon="invoice" title="No tax rates yet" line="Add your 15% VAT rate (and any 0% rates) first." action={{ label: 'Open tax rates', href: '/dashboard/accounting/taxes' }} />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Rate</th><th className="num">%</th><th>Reported as</th><th>Reason code</th><th /></tr></thead>
              <tbody>{data.rates.map((r) => <RateRow key={r.id} rate={r} canEdit={canEdit} onSaved={reload} />)}</tbody>
            </table>
          </div>
        )}
        <p className="muted small">Lines without a tax rate are reported as set on the <Link href="/dashboard/accounting/tax-returns">tax returns page</Link>.</p>
      </section>

      <section className="card">
        <h3 className={e.title}>Customer tax details <span className="muted small">Standard (B2B) invoices need the buyer’s VAT number or another ID, and a full address.</span></h3>
        {data.customers.length === 0 ? (
          <EmptyState compact icon="contact" title="No customers yet" line="Add customers in Accounting, then their tax details here." action={{ label: 'Open customers', href: '/dashboard/accounting/customers' }} />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Customer</th><th>VAT number or ID</th><th>Address</th><th>Invoices go as</th><th /></tr></thead>
              <tbody>
                {data.customers.map((c) => (
                  <tr key={c.id}>
                    <td className="wrap">{c.name}</td>
                    <td>{c.buyer?.vat_number || (c.buyer?.other_id ? `${c.buyer.other_id} (${c.buyer.other_id_scheme})` : <span className="muted">None</span>)}</td>
                    <td className="wrap">{c.buyer?.street ? `${c.buyer.building || ''} ${c.buyer.street}, ${c.buyer.city || ''} ${c.buyer.postal_code || ''}, ${c.buyer.country}` : <span className="muted">{c.address || 'None'}</span>}</td>
                    <td>{c.buyer?.vat_number || c.buyer?.other_id ? 'Standard (B2B)' : 'Simplified (B2C)'}</td>
                    <td>{canEdit && <button className="small" onClick={() => setBuyer(c)}>Edit</button>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
      {buyer && <BuyerForm customer={buyer} onClose={() => setBuyer(null)} onSaved={reload} />}
    </div>
  );
}

function RateRow({ rate, canEdit, onSaved }: { rate: Rate; canEdit: boolean; onSaved: () => void }) {
  const fallback = Number(rate.rate) > 0 ? 'S' : 'Z';
  const [cat, setCat] = useState(rate.category || '');
  const [code, setCode] = useState(rate.exemption_code || '');
  const [reason, setReason] = useState(rate.exemption_reason || '');
  const { busy, run } = useSubmit();
  const effective = cat || fallback;
  const zero = Number(rate.rate) === 0;
  const codes = EXEMPTIONS.filter((x) => x.categories.includes(effective));
  const dirty = cat !== (rate.category || '') || code !== (rate.exemption_code || '') || reason !== (rate.exemption_reason || '');
  const save = () => run(async () => {
    try {
      await rpc('einvoice', 'save_tax_category', { p_rate: rate.id, p_data: { category: cat || null, exemption_code: code || null, exemption_reason: reason || EXEMPTIONS.find((x) => x.code === code)?.text || null } });
      toast.success('Saved', { detail: `${rate.name} is reported as ${categoryName(cat || fallback).toLowerCase()}` });
      onSaved();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  return (
    <tr>
      <td className="wrap">{rate.name}{!rate.is_active && <span className="muted small"> (inactive)</span>}</td>
      <td className="num">{Number(rate.rate)}%</td>
      <td>
        <select disabled={!canEdit} value={cat} onChange={(ev) => { setCat(ev.target.value); setCode(''); }}>
          <option value="">Automatic ({categoryName(fallback).toLowerCase()})</option>
          {CATEGORIES.filter((c) => (zero ? c.zero : !c.zero)).map((c) => <option key={c.id} value={c.id}>{c.label}</option>)}
        </select>
      </td>
      <td>
        {effective !== 'S' && effective !== 'IMP' && effective !== 'RCM' ? (
          <div className={e.inline}>
            <select disabled={!canEdit} value={code} onChange={(ev) => setCode(ev.target.value)} aria-label="Reason code">
              <option value="">Choose a reason</option>
              {codes.map((x) => <option key={x.code} value={x.code}>{x.code}: {x.text}</option>)}
            </select>
            {code === 'VATEX-SA-OOS' && <input disabled={!canEdit} placeholder="Why it isn’t subject to VAT" maxLength={200} value={reason} onChange={(ev) => setReason(ev.target.value)} />}
          </div>
        ) : <span className="muted small">Not needed</span>}
      </td>
      <td>{canEdit && dirty && <button className="small primary" disabled={busy} onClick={save}>Save</button>}</td>
    </tr>
  );
}

function BuyerForm({ customer, onClose, onSaved }: { customer: Customer; onClose: () => void; onSaved: () => void }) {
  const b = customer.buyer || {};
  const [form, setForm] = useState<Record<string, string>>({
    vat_number: b.vat_number || '', other_id: b.other_id || '', other_id_scheme: b.other_id_scheme || '', name_ar: b.name_ar || '',
    street: b.street || '', building: b.building || '', district: b.district || '', city: b.city || '', postal_code: b.postal_code || '', country: b.country || 'SA'
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm((f) => ({ ...f, [k]: v }));
  const submit = (ev: FormEvent) => {
    ev.preventDefault();
    run(async () => {
      try {
        await rpc('einvoice', 'save_buyer', { p_customer: customer.id, p_data: form });
        toast.success('Saved', { detail: `${customer.name}’s tax details are ready for e-invoices` });
        onSaved();
        onClose();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Tax details for ${customer.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Country<input required maxLength={2} value={form.country} onChange={(ev) => set('country', ev.target.value.toUpperCase())} /><span className="muted small">Two letters, like SA or AE</span></label>
          <label>VAT number<input maxLength={20} value={form.vat_number} onChange={(ev) => set('vat_number', ev.target.value)} /></label>
          <label>Or another ID<input maxLength={50} value={form.other_id} onChange={(ev) => set('other_id', ev.target.value)} /></label>
          <label>Kind of ID
            <select value={form.other_id_scheme} onChange={(ev) => set('other_id_scheme', ev.target.value)}>
              <option value="">Choose</option>
              {ID_SCHEMES.map((s) => <option key={s.id} value={s.id}>{s.label}</option>)}
            </select>
          </label>
          <label>Name in Arabic<input dir="rtl" lang="ar" className={e.rtl} maxLength={200} value={form.name_ar} onChange={(ev) => set('name_ar', ev.target.value)} /></label>
          <label>Street<input maxLength={200} value={form.street} onChange={(ev) => set('street', ev.target.value)} /></label>
          <label>Building number<input maxLength={10} value={form.building} onChange={(ev) => set('building', ev.target.value)} /></label>
          <label>District<input maxLength={200} value={form.district} onChange={(ev) => set('district', ev.target.value)} /></label>
          <label>City<input maxLength={200} value={form.city} onChange={(ev) => set('city', ev.target.value)} /></label>
          <label>Postal code<input maxLength={10} value={form.postal_code} onChange={(ev) => set('postal_code', ev.target.value)} /></label>
        </div>
        <p className="muted small">With a VAT number or ID, this customer’s invoices go as standard (B2B) and ZATCA clears them before they count. Leave both empty for simplified (B2C) invoices.</p>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// ---------- Countries ----------

function CountriesTab({ schemes }: { schemes: Scheme[] }) {
  return (
    <section className="card">
      <h3 className={e.title}>Countries <span className="muted small">Each country has its own rules and connection. Planned ones aren’t available yet; we’ll add them one at a time, built to each authority’s published standard.</span></h3>
      <div className={e.planned}>
        {schemes.map((s) => (
          <article key={s.code} className={s.status === 'live' ? e.live : undefined}>
            <span className={`badge ${s.status === 'live' ? 'active' : 'inactive'}`}>{s.status === 'live' ? 'Available' : 'Planned'}</span>
            <h4>{s.country_name}: {s.name}</h4>
            <p className="muted small">{s.authority}</p>
            <p className="small">{s.note}</p>
          </article>
        ))}
      </div>
    </section>
  );
}

// ---------- From InvoiceQ ----------

type Imported = { id: string; kind: string; flow: string | null; number: string; issue_date: string; buyer_name: string | null; total: number; vat: number; invoice_id: string | null; uuid: string };
type Staged = { file: string; xml: string; doc: ZatcaDoc | null; error?: string; check?: any; result?: any };

function ImportTab({ imported, canEdit, reload }: { imported: Imported[]; canEdit: boolean; reload: () => void }) {
  const [staged, setStaged] = useState<Staged[]>([]);
  const { busy, run } = useSubmit();

  const payload = (doc: ZatcaDoc) => ({ ...doc, lines: linesForBooks(doc) });

  const choose = (files: FileList | null) => run(async () => {
    if (!files?.length) return;
    const read: Staged[] = [];
    for (const f of Array.from(files).slice(0, 200)) {
      const xml = await f.text();
      try { read.push({ file: f.name, xml, doc: readZatcaXml(xml, 'invoiceq') }); }
      catch (err: any) { read.push({ file: f.name, xml, doc: null, error: err.message }); }
    }
    // Invoices before the credit notes that refer to them
    read.sort((a, b) => (a.doc?.kind === 'credit' ? 1 : 0) - (b.doc?.kind === 'credit' ? 1 : 0) || (a.doc?.issue_date || '').localeCompare(b.doc?.issue_date || ''));
    for (const s of read) {
      if (!s.doc) continue;
      try { s.check = await rpc('einvoice', 'import_zatca', { p_doc: payload(s.doc), p_xml: s.xml, p_dry: true }); }
      catch (err: any) { s.check = { status: 'failed', message: err.message }; }
    }
    setStaged(read);
  });

  const ready = staged.filter((s) => s.doc && ['ready'].includes(s.check?.status));
  // A credit note whose invoice is in this same batch shows "import the original first" in the preview
  const waiting = staged.filter((s) => s.doc?.kind === 'credit' && s.check?.status === 'failed' && /original invoice/.test(s.check?.message || '')
    && staged.some((o) => o.doc?.kind !== 'credit' && o.doc?.number === s.doc?.billing_reference && o.check?.status === 'ready'));

  const record = () => run(async () => {
    let done = 0; let failed = 0;
    for (const s of [...ready, ...waiting]) {
      try {
        s.result = await rpc('einvoice', 'import_zatca', { p_doc: payload(s.doc!), p_xml: s.xml, p_dry: false });
        if (s.result.status === 'recorded') done++; else failed++;
      } catch (err: any) { s.result = { status: 'failed', message: err.message }; failed++; }
    }
    setStaged([...staged]);
    if (done) toast.success(`${done} ${done === 1 ? 'document' : 'documents'} recorded in the books`, { detail: 'Each one is posted to sales, VAT and receivables, and can’t be sent to ZATCA twice.' });
    if (failed) toast.error(`${failed} not recorded`, { detail: 'See the reason next to each file.' });
    reload();
  });

  const statusOf = (s: Staged) => {
    const r = s.result || s.check;
    if (s.error) return <><span className="badge failed">Can’t read</span><span className="muted small" style={{ display: 'block' }}>{s.error}</span></>;
    if (!r) return null;
    if (r.status === 'recorded') return <span className="badge paid">Recorded</span>;
    if (r.status === 'ready') return <><span className="badge approved">Ready</span>{r.new_customer && <span className="muted small" style={{ display: 'block' }}>Adds customer {r.customer}</span>}{r.against && <span className="muted small" style={{ display: 'block' }}>Against {r.against}</span>}</>;
    if (r.status === 'duplicate') return <span className="badge inactive">Already recorded</span>;
    if (waiting.includes(s)) return <><span className="badge pending">After its invoice</span><span className="muted small" style={{ display: 'block' }}>Recorded right after {s.doc?.billing_reference}</span></>;
    return <><span className="badge failed">Won’t record</span><span className="muted small" style={{ display: 'block' }}>{r.message}</span></>;
  };

  return (
    <div className="stack">
      <div className="card">
        <h3 style={{ marginTop: 0 }}>Record invoices issued in InvoiceQ</h3>
        <p className="muted" style={{ marginTop: 0 }}>
          In InvoiceQ, download the cleared ZATCA XML of your invoices, credit notes and debit notes, then choose the files here.
          Get-ly checks each one, shows what it will post, and records it in your books with its own number. Nothing is sent to ZATCA again.
        </p>
        {canEdit && (
          <label className="button primary" style={{ display: 'inline-flex', cursor: 'pointer' }}>
            Choose XML files
            <input type="file" accept=".xml,text/xml,application/xml" multiple hidden disabled={busy} onChange={(ev) => { choose(ev.target.files); ev.target.value = ''; }} />
          </label>
        )}
      </div>

      {staged.length > 0 && (
        <div className="card table-wrap" aria-live="polite">
          <h2>Check before recording <span className="muted small">{ready.length + waiting.length} of {staged.length} ready</span></h2>
          <table>
            <thead><tr><th>Document</th><th>Buyer</th><th>Date</th><th className="num">VAT</th><th className="num">Total</th><th>Result</th></tr></thead>
            <tbody>
              {staged.map((s, i) => (
                <tr key={i}>
                  <td>{s.doc ? <><strong>{s.doc.number}</strong> <span className="muted small">{KIND_LABEL[s.doc.kind]}{s.doc.flow ? ` · ${s.doc.flow === 'standard' ? 'B2B' : 'B2C'}` : ''}</span></> : s.file}</td>
                  <td className="wrap">{s.doc?.buyer_name || (s.doc?.flow === 'simplified' ? 'Cash customer' : '')}{s.doc?.buyer_vat && <span className="muted small" style={{ display: 'block' }}>VAT {s.doc.buyer_vat}</span>}</td>
                  <td>{s.doc?.issue_date ? formatDate(s.doc.issue_date) : ''}</td>
                  <td className="num">{s.doc && <Amount value={s.doc.vat_total} />}</td>
                  <td className="num">{s.doc && <Amount value={s.doc.total_incl} />}</td>
                  <td>{statusOf(s)}</td>
                </tr>
              ))}
            </tbody>
          </table>
          {canEdit && (
            <div className="form-actions">
              <button className="primary" disabled={busy || ready.length + waiting.length === 0 || staged.every((s) => s.result)} onClick={record}>
                Record {ready.length + waiting.length} in the books
              </button>
              <button className="ghost" disabled={busy} onClick={() => setStaged([])}>Clear</button>
            </div>
          )}
        </div>
      )}

      <div className="card table-wrap">
        <h2>Recorded from InvoiceQ</h2>
        {imported.length === 0 ? <EmptyState compact icon="invoice" title="Nothing recorded yet" line="Choose your InvoiceQ XML files above to bring them into your books." /> : (
          <table>
            <thead><tr><th>Document</th><th>Buyer</th><th>Date</th><th className="num">VAT</th><th className="num">Total</th><th /></tr></thead>
            <tbody>
              {imported.map((d) => (
                <tr key={d.id}>
                  <td><strong>{d.number}</strong> <span className="muted small">{KIND_LABEL[d.kind] || d.kind}</span></td>
                  <td className="wrap">{d.buyer_name}</td>
                  <td>{formatDate(d.issue_date)}</td>
                  <td className="num"><Amount value={d.vat} /></td>
                  <td className="num"><Amount value={d.total} /></td>
                  <td>{d.invoice_id && <Link className="small" href={`/dashboard/accounting/invoice/${d.invoice_id}`}>Open invoice</Link>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}

const KIND_LABEL: Record<string, string> = { invoice: 'Invoice', credit: 'Credit note', debit: 'Debit note' };
