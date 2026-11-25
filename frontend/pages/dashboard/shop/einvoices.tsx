import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import ShopNav, { amount } from '@/components/ShopNav';
import { SkeletonTable, SkeletonText } from '@/components/Skeleton';
import Stat from '@/components/ui/Stat';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// E-invoices for shop orders (commerce.shop_einvoice_orders, migration 1521). Every online order already makes an
// invoice in Accounting; this page shows, for each one, the latest record the existing e-invoicing module holds
// (ZATCA, KSeF, FBR, MyInvois, GST IRP, ETA, eTIMS, VERI*FACTU, myDATA, DIAN, UAE, Italy, France, gateway).
// "Send to the tax authority" calls the same per-invoice route the scheme's own page uses, one invoice at a time.
// Nothing is sent from this page in any other way, and no status is made up: no record means "not sent".

type Scheme = { code: string; environment: string; ready: boolean; step: string };
type Order = {
  id: string; number: number; created_at: string; status: string; total: number; currency: string; customer_name: string;
  invoice_id: string | null; invoice_number: string | null; invoice_status: string | null;
  ei_scheme: string | null; ei_status: string | null; ei_state: 'accepted' | 'waiting' | 'problem' | 'cancelled' | 'demo' | 'checked' | 'none';
  ei_environment: string | null; ei_official: string | null; ei_message: string | null; ei_at: string | null; ei_records: number | null;
};
type Report = {
  days: number; country: string | null; country_name: string | null; mandate: string | null; mandate_from: string | null;
  mandate_system: string | null; mandate_format: string | null; mandate_note: string | null; is_demo: boolean;
  eu_seller_saved: boolean; schemes: Scheme[]; orders: Order[];
};

type Send = (tenant: string, invoiceId: string) => Promise<any>;
const post = (path: string, body: Record<string, unknown>) => api.post(path, body);
const direct = (scheme: string): Send => (tenant, invoice_id) => post(`/api/einvoice/${scheme}`, { tenant, action: 'send', invoice_id });
const viaProvider = (scheme: string): Send => (tenant, ref) => post(`/api/einvoice/${scheme}`, { tenant, action: 'send', kind: 'invoice', ref });

// The existing per-invoice send route of each scheme (the same calls its own page makes)
const SCHEMES: Record<string, { name: string; authority: string; href: string; send?: Send }> = {
  zatca: { name: 'ZATCA (Fatoora)', authority: 'ZATCA', href: '/dashboard/accounting/e-invoicing?tab=setup',
    send: (tenant, source_id) => post('/api/einvoice/issue', { tenant, source_type: 'invoice', source_id }) },
  ksef: { name: 'KSeF', authority: 'KSeF', href: '/dashboard/accounting/ksef',
    send: (tenant, source_id) => post('/api/einvoice/ksef', { tenant, action: 'send', source_type: 'invoice', source_id }) },
  fbr: { name: 'FBR Digital Invoicing', authority: 'FBR', href: '/dashboard/accounting/fbr',
    send: (tenant, source_id) => post('/api/fbr/send', { tenant, kind: 'di', source_id, action: 'post', scenario: null }) },
  myinvois: { name: 'MyInvois', authority: 'LHDN', href: '/dashboard/accounting/myinvois',
    send: (tenant, source_id) => post('/api/myinvois/submit', { tenant, source_type: 'invoice', source_id }) },
  gst: { name: 'GST e-invoicing (IRP)', authority: 'the IRP', href: '/dashboard/accounting/gst-einvoice',
    send: (tenant, source_id) => post('/api/gst/send', { tenant, source_type: 'invoice', source_id }) },
  eta: { name: 'Egypt ETA', authority: 'the ETA', href: '/dashboard/accounting/einvoice-eg-ke', send: direct('eta') },
  etims: { name: 'Kenya eTIMS', authority: 'KRA', href: '/dashboard/accounting/einvoice-eg-ke', send: direct('etims') },
  verifactu: { name: 'VERI*FACTU', authority: 'the AEAT', href: '/dashboard/accounting/verifactu', send: direct('verifactu') },
  mydata: { name: 'myDATA', authority: 'AADE', href: '/dashboard/accounting/mydata', send: direct('mydata') },
  dian: { name: 'DIAN', authority: 'DIAN', href: '/dashboard/accounting/dian', send: direct('dian') },
  uae: { name: 'UAE e-invoicing', authority: 'your UAE service provider', href: '/dashboard/accounting/e-invoicing?tab=uae', send: viaProvider('uae') },
  italy: { name: 'Italy SDI', authority: 'SDI (through your intermediary)', href: '/dashboard/accounting/e-invoicing?tab=italy', send: viaProvider('italy') },
  france: { name: 'France e-invoicing', authority: 'your registered platform', href: '/dashboard/accounting/e-invoicing?tab=france', send: viaProvider('france') },
  // The gateway sends through the accounting service from its own page; no per-invoice route here
  gateway: { name: 'E-invoicing gateway', authority: 'your gateway provider', href: '/dashboard/accounting/einvoice-gateway' }
};

const COUNTRY_SCHEMES: Record<string, string[]> = {
  SA: ['zatca'], PL: ['ksef'], PK: ['fbr'], MY: ['myinvois'], IN: ['gst'], EG: ['eta'], KE: ['etims'], ES: ['verifactu'],
  GR: ['mydata'], CO: ['dian'], AE: ['uae'], IT: ['italy'], FR: ['france']
};

// What Get-ly does for the country, in plain words. Dates are the published mandate dates.
const COUNTRY_NOTE: Record<string, string> = {
  BE: 'Belgium requires Peppol e-invoices between businesses from 1 January 2026. Get-ly makes the Peppol BIS file for each invoice (Download e-invoice on the invoice). Sending it over the Peppol network needs an access point, which you turn on in E-invoicing gateway.',
  DE: 'Germany has no tax authority platform: you send XRechnung or ZUGFeRD to your business customer. Issuing them is required from 1 January 2027 for businesses with more than EUR 800,000 turnover, and for everyone from 2028. Use Download e-invoice or Email as XRechnung on the invoice.',
  PL: 'KSeF is mandatory from 1 February 2026 for the largest businesses and from 1 April 2026 for most others. Get-ly sends invoices to KSeF directly with your KSeF token.',
  AE: 'UAE e-invoicing goes through an accredited service provider, in phases from 1 January 2027 for the largest businesses. Nothing is sent until Get-ly’s provider keys are set and your company has a provider account.',
  SA: 'ZATCA Phase 2 applies in waves. Check your wave on the Saudi go-live tab. Get-ly signs and sends invoices to ZATCA directly once onboarding is finished.',
  MX: 'Get-ly has the CFDI 4.0 rules, but stamping through a PAC is not connected in the app yet.',
  TR: 'Get-ly has the e-Fatura rules, but sending is not connected in the app yet.',
  NG: 'Get-ly has the e-invoicing rules for Nigeria, but sending is not connected in the app yet.'
};

const MANDATE: Record<string, string> = {
  live: 'E-invoicing is required', phased: 'E-invoicing is required in phases', planned: 'E-invoicing is planned',
  none: 'No e-invoicing requirement is known', unknown: 'We don’t know the e-invoicing rules for this country yet'
};

const isTest = (env: string | null) => !!env && env !== 'production';
const sendable = (o: Order) => !!o.invoice_id && ['sent', 'partial', 'paid'].includes(o.invoice_status || '') && (['none', 'checked'].includes(o.ei_state) || (o.ei_state === 'problem' && ['rejected', 'invalid'].includes(o.ei_status || '')));

type Filter = 'all' | 'to_send' | 'accepted' | 'waiting' | 'problem' | 'other';

export default function ShopEinvoices() {
  return <AppShell><EinvoicesApp /></AppShell>;
}

function EinvoicesApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [days, setDays] = useState(90);
  const [report, setReport] = useState<Report | null>(null);
  const [error, setError] = useState('');
  const [filter, setFilter] = useState<Filter>('all');
  const [query, setQuery] = useState('');
  const [picked, setPicked] = useState<Set<string>>(new Set());
  const [scheme, setScheme] = useState('');
  const [confirming, setConfirming] = useState(false);
  const [progress, setProgress] = useState<{ done: number; total: number } | null>(null);
  const [results, setResults] = useState<{ number: number; ok: boolean; text: string }[]>([]);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const r = await rpc<Report>('commerce', 'shop_einvoice_orders', { p_days: days });
      setReport(r);
      setError('');
      setPicked(new Set());
    } catch (err: any) { setError(err.message); }
  }, [days]);
  useEffect(() => { load(); }, [load]);

  const schemes = useMemo(() => report?.schemes || [], [report]);
  const ready = useMemo(() => schemes.filter((x) => x.ready), [schemes]);
  const canSendWith = useMemo(() => ready.filter((x) => SCHEMES[x.code]?.send), [ready]);
  useEffect(() => {
    if (!canSendWith.length) setScheme('');
    else if (!canSendWith.some((x) => x.code === scheme)) setScheme(canSendWith[0].code);
  }, [canSendWith, scheme]);

  const orders = report?.orders || [];
  const label = useCallback((o: Order): { text: string; badge: string } => {
    const test = isTest(o.ei_environment) ? ' (test)' : '';
    switch (o.ei_state) {
      case 'accepted': return { text: `Accepted${test}`, badge: 'accepted' };
      case 'waiting': return { text: `Submitted, waiting${test}`, badge: 'waiting' };
      case 'problem': return { text: `${o.ei_status === 'failed' ? 'Failed' : 'Rejected'}${test}`, badge: 'rejected' };
      case 'cancelled': return { text: 'Cancelled', badge: 'cancelled' };
      case 'demo': return { text: 'Demo only, nothing sent', badge: 'info' };
      case 'checked': return { text: 'Checked by FBR, not posted', badge: 'due' };
      default:
        if (!o.invoice_id) return { text: 'No invoice', badge: 'void' };
        if (o.invoice_status === 'void') return { text: 'Invoice void', badge: 'void' };
        if (o.invoice_status === 'draft') return { text: 'Invoice is a draft', badge: 'pending' };
        if (ready.length) return { text: 'Not sent yet', badge: 'due' };
        if (report?.mandate === 'none') return { text: 'Not required', badge: 'info' };
        return { text: 'Not set up', badge: 'due' };
    }
  }, [ready.length, report?.mandate]);

  const shown = useMemo(() => {
    const q = query.trim().toLowerCase();
    return orders.filter((o) => {
      if (q && !(`#${o.number}`.includes(q) || String(o.number).includes(q) || (o.customer_name || '').toLowerCase().includes(q) || (o.invoice_number || '').toLowerCase().includes(q))) return false;
      if (filter === 'to_send') return sendable(o) && ready.length > 0;
      if (filter === 'accepted') return o.ei_state === 'accepted';
      if (filter === 'waiting') return o.ei_state === 'waiting';
      if (filter === 'problem') return o.ei_state === 'problem';
      if (filter === 'other') return o.ei_state === 'none' && !(sendable(o) && ready.length > 0);
      return true;
    });
  }, [orders, filter, query, ready.length]);

  const count = (st: Order['ei_state']) => orders.filter((o) => o.ei_state === st).length;
  const toSend = ready.length ? orders.filter(sendable).length : 0;
  const pickable = shown.filter(sendable);
  const allPicked = pickable.length > 0 && pickable.every((o) => picked.has(o.id));
  const toggle = (id: string) => setPicked((p) => { const n = new Set(p); if (n.has(id)) n.delete(id); else n.add(id); return n; });
  const toggleAll = () => setPicked(allPicked ? new Set() : new Set(pickable.slice(0, 25).map((o) => o.id)));
  const chosen = orders.filter((o) => picked.has(o.id) && sendable(o));
  const target = schemes.find((x) => x.code === scheme);
  const meta = SCHEMES[scheme];

  const sendAll = () => run(async () => {
    if (!meta?.send || !chosen.length) return;
    setConfirming(false);
    const tenant = await currentTenantId();
    const out: { number: number; ok: boolean; text: string }[] = [];
    setProgress({ done: 0, total: chosen.length });
    // One at a time: invoice chains (ZATCA, VERI*FACTU) must be sent in order, and each route locks its own document
    for (const o of chosen) {
      try {
        const r = await meta.send(tenant, o.invoice_id!);
        const st = String(r?.status || r?.submission?.status || r?.document?.status || r?.flow?.status || 'handed over, see the status below');
        const bad = ['rejected', 'invalid', 'failed'].includes(st);
        const why = bad ? (r?.errors?.[0]?.plain || r?.errors?.[0]?.message || r?.error || '') : '';
        out.push({ number: o.number, ok: !bad, text: bad ? `${st}${why ? `: ${why}` : ''}` : st });
      } catch (err: any) {
        out.push({ number: o.number, ok: false, text: err.message });
      }
      setProgress({ done: out.length, total: chosen.length });
    }
    setProgress(null);
    setResults(out);
    const good = out.filter((x) => x.ok).length;
    if (good === out.length) toast.success(`${good} sent to ${meta.authority}`, { detail: 'Statuses below are what came back.' });
    else toast.error(`${out.length - good} of ${out.length} didn’t go through`, { detail: 'See the list below for why.' });
    await load();
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>E-invoices for shop orders</h1>
        <p className="muted">Every online order has an invoice. See whether each one has gone to the tax authority, and send the ones that haven’t.</p>
      </div>
      <Link href="/dashboard/accounting/e-invoicing" className="button">E-invoicing settings</Link>
    </div>
  );

  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="E-invoices didn’t load" message={error} onRetry={load} /></div>;
  if (!report) return <div className="stack"><ShopNav />{head}<SkeletonText lines={3} /><SkeletonTable rows={6} columns={6} /></div>;

  const country = report.country;
  const relevant = Array.from(new Set([...(country ? COUNTRY_SCHEMES[country] || [] : []), ...schemes.map((x) => x.code)]));

  return (
    <div className="stack">
      <ShopNav />
      {head}
      {report.is_demo && <p className="notice">This is a demo company. The e-invoicing routes never send anything to a tax authority for demo companies.</p>}

      <section className="card" aria-labelledby="ei-country">
        <h2 id="ei-country" className={s.title}>Your country’s e-invoicing</h2>
        {country ? (
          <p style={{ marginTop: 0 }}>
            <strong>{report.country_name || country}</strong>: {MANDATE[report.mandate || 'unknown'] || MANDATE.unknown}
            {report.mandate_from ? ` from ${new Date(report.mandate_from).toLocaleDateString(undefined, { dateStyle: 'medium' })}` : ''}
            {report.mandate_system ? ` (${report.mandate_system})` : ''}.
            {report.mandate_note ? <span className="muted"> {report.mandate_note}</span> : null}
          </p>
        ) : (
          <p style={{ marginTop: 0 }}>No country pack is installed for this company, so we can’t say what your country requires. <Link href="/dashboard/countries">Choose your country</Link>.</p>
        )}
        {country && COUNTRY_NOTE[country] && <p className="muted small">{COUNTRY_NOTE[country]}</p>}
        {relevant.length > 0 ? (
          <ul className={s.rows}>
            {relevant.map((code) => {
              const m = SCHEMES[code];
              const set = schemes.find((x) => x.code === code);
              if (!m) return null;
              return (
                <li key={code}>
                  <span>
                    <strong>{m.name}</strong>{' '}
                    <span className="muted small">
                      {!set ? 'Not set up' : set.ready ? `Set up${isTest(set.environment) ? `, test environment (${set.environment}): nothing counts for tax yet` : ', production'}` : 'Started, not finished'}
                      {set?.ready && !m.send ? '. Send from its own page.' : ''}
                    </span>
                  </span>
                  <Link href={m.href} className="small">{set?.ready ? 'Settings' : 'Set up'}</Link>
                </li>
              );
            })}
          </ul>
        ) : (
          <p className="muted small">Nothing is set up for e-invoicing yet.{(country === 'DE' || country === 'BE') && !report.eu_seller_saved ? ' Your company’s e-invoice details aren’t saved yet: add them in E-invoicing gateway.' : ''}</p>
        )}
        <p className="small" style={{ marginBottom: 0 }}><Link href="/dashboard/accounting/e-invoicing">Open e-invoicing settings</Link></p>
      </section>

      <div className="stats">
        <Stat label="Accepted" value={count('accepted')} note={`Online orders, last ${report.days} days`} tone={count('accepted') ? 'good' : undefined} />
        <Stat label="Waiting for an answer" value={count('waiting')} note="Retried automatically" />
        <Stat label="Rejected or failed" value={count('problem')} tone={count('problem') ? 'bad' : undefined} />
        <Stat label="Not sent yet" value={toSend} note={ready.length ? 'Invoices ready to send' : 'Set up e-invoicing first'} tone={toSend ? 'warn' : undefined} />
      </div>

      {results.length > 0 && (
        <section className="card" aria-labelledby="ei-results">
          <h2 id="ei-results" className={s.title}>Last send <button type="button" className="small ghost" onClick={() => setResults([])}>Clear</button></h2>
          <ul className={s.rows}>{results.map((r) => <li key={r.number}><span>Order #{r.number}</span><span className="small" style={{ color: r.ok ? undefined : 'var(--danger)' }}>{r.text}</span></li>)}</ul>
        </section>
      )}

      <section className="card">
        <div className={s.filterBar}>
          {([['all', `All (${orders.length})`], ['to_send', `Not sent (${toSend})`], ['accepted', 'Accepted'], ['waiting', 'Waiting'], ['problem', 'Rejected or failed'], ['other', 'Not set up or not required']] as [Filter, string][]).map(([k, l]) => (
            <button key={k} type="button" className={`small ${filter === k ? 'primary' : ''}`} aria-pressed={filter === k} onClick={() => setFilter(k)}>{l}</button>
          ))}
          <label className="small">Period{' '}
            <select value={days} onChange={(e) => setDays(Number(e.target.value))}>
              <option value={30}>30 days</option><option value={90}>90 days</option><option value={365}>12 months</option>
            </select>
          </label>
          <input type="search" aria-label="Search orders" placeholder="Order, customer or invoice" value={query} onChange={(e) => setQuery(e.target.value)} />
        </div>

        {canEdit && canSendWith.length > 0 && (
          <div className={s.bulkBar} role="region" aria-label="Send to the tax authority">
            <span className="small">{chosen.length} selected{chosen.length >= 25 ? ' (25 at a time)' : ''}</span>
            {canSendWith.length > 1 && (
              <label className="small">Send with{' '}
                <select value={scheme} onChange={(e) => setScheme(e.target.value)}>
                  {canSendWith.map((x) => <option key={x.code} value={x.code}>{SCHEMES[x.code].name}</option>)}
                </select>
              </label>
            )}
            <button type="button" className="primary small" disabled={busy || !chosen.length || chosen.length > 25} onClick={() => setConfirming(true)}>
              {progress ? `Sending ${progress.done} of ${progress.total}…` : 'Send to the tax authority'}
            </button>
          </div>
        )}
        {canEdit && ready.length > 0 && canSendWith.length === 0 && (
          <p className="muted small">Your e-invoicing is set up through the E-invoicing gateway, which sends from its own page. <Link href="/dashboard/accounting/einvoice-gateway">Open it</Link>.</p>
        )}

        {orders.length === 0 ? (
          <EmptyState icon="inbox" title="No online orders in this period" line="When shoppers order online, each order’s invoice shows here with its e-invoice status." />
        ) : shown.length === 0 ? (
          <EmptyState compact icon="check" title="Nothing matches" line="Try another filter or search." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  {canEdit && canSendWith.length > 0 && <th className={s.checkCol}><input type="checkbox" aria-label="Select every order that can be sent" checked={allPicked} disabled={!pickable.length} onChange={toggleAll} /></th>}
                  <th>Order</th><th>Customer</th><th>Invoice</th><th className="num">Total</th><th>E-invoice</th>
                </tr>
              </thead>
              <tbody>
                {shown.map((o) => {
                  const l = label(o);
                  const can = sendable(o);
                  return (
                    <tr key={o.id}>
                      {canEdit && canSendWith.length > 0 && (
                        <td className={s.checkCol}>
                          {can && <input type="checkbox" aria-label={`Select order ${o.number}`} checked={picked.has(o.id)} onChange={() => toggle(o.id)} />}
                        </td>
                      )}
                      <td><Link href={`/dashboard/shop/orders?id=${o.id}`}>#{o.number}</Link><div className="muted small">{new Date(o.created_at).toLocaleDateString()}</div></td>
                      <td className="wrap">{o.customer_name}</td>
                      <td>{o.invoice_id ? <Link href={`/dashboard/accounting/invoice/${o.invoice_id}`}>{o.invoice_number || 'Invoice'}</Link> : <span className="muted">None</span>}
                        {o.invoice_status && <div className="muted small">{o.invoice_status}</div>}</td>
                      <td className="num">{amount(o.total, o.currency)}</td>
                      <td className="wrap">
                        <span className={`badge ${l.badge}`}>{l.text}</span>
                        {o.ei_scheme && <div className="muted small">{SCHEMES[o.ei_scheme]?.name || o.ei_scheme}{o.ei_official ? ` · ${o.ei_official}` : ''}{o.ei_at ? ` · ${new Date(o.ei_at).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })}` : ''}</div>}
                        {o.ei_state === 'problem' && o.ei_message && <div className="small" style={{ color: 'var(--danger)' }}>{o.ei_message}</div>}
                        {o.ei_scheme && SCHEMES[o.ei_scheme] && o.ei_state !== 'accepted' && <div className="small"><Link href={SCHEMES[o.ei_scheme].href}>Open {SCHEMES[o.ei_scheme].name}</Link></div>}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
            {orders.length >= 500 && <p className="muted small">Showing the newest 500 orders.</p>}
          </div>
        )}
      </section>

      {confirming && meta && target && (
        <Modal title="Send to the tax authority" onClose={() => setConfirming(false)}>
          <p style={{ marginTop: 0 }}>Send {chosen.length} invoice{chosen.length === 1 ? '' : 's'} to {meta.authority} with {meta.name}?</p>
          <p className="muted small">
            Each one goes through the same route as the {meta.name} page, one after the other. What comes back is shown as it is.
            {isTest(target.environment) ? ` You’re connected to the ${target.environment} environment, so nothing counts for tax.` : ' This is production: accepted invoices are final and can only be corrected with a credit note.'}
          </p>
          <ul className="small">{chosen.slice(0, 10).map((o) => <li key={o.id}>#{o.number} · {o.invoice_number} · {amount(o.total, o.currency)}</li>)}{chosen.length > 10 && <li>and {chosen.length - 10} more</li>}</ul>
          <div className="form-actions">
            <button type="button" className="primary" disabled={busy} onClick={sendAll}>Send {chosen.length}</button>
            <button type="button" onClick={() => setConfirming(false)}>Cancel</button>
          </div>
        </Modal>
      )}
    </div>
  );
}
