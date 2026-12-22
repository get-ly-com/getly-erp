import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useRef, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import OnboardingCustomerView, { CustomerOnboarding } from '@/components/OnboardingCustomerView';
import Skeleton, { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { dayText, moneyText } from '@/lib/marketing';
import p from '@/styles/portal.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';
import { PortalSecureInfo, SecureLines, SecurePage, SecureTicketModal } from '@/components/portal/PortalSecure';
import { okToLeave, Unsaved } from '@/components/SecureCompose';
import PortalSheets, { PortalSheet } from '@/components/portal/PortalSheets';
import PortalLogo from '@/components/portal/PortalLogo';
import { PortalLook, customerTabs, lookStyle, portalLinks } from '@/lib/portalLook';
import { Feedback, HelpArticles, Questions } from '@/components/portal/PortalHelp';
import SupplierDeliveries from '@/components/portal/SupplierDeliveries';

// The portal itself. Everything comes from /api/portal/*, which reads the httpOnly session
// cookie; the database only ever returns this person's own records.

type Me = {
  kind: 'customer' | 'supplier'; name: string; email: string; preview: boolean; key: string; company: string; welcome: string | null;
  address: string | null; has_account: boolean; currency: string; owed: number | null; overdue: number | null; unpaid_bills: number | null; open_orders: number | null;
};
type Invoice = { id: string; number: string; date: string; due: string | null; amount: number; paid: number; balance: number; currency: string; status: string; overdue: boolean; pay_url: string | null };

class SignedOut extends Error {}

async function get<T>(what: string, params: Record<string, string> = {}): Promise<T> {
  const query = new URLSearchParams({ what, ...params }).toString();
  const response = await fetch(`/api/portal/data?${query}`, { cache: 'no-store' });
  const result = await response.json().catch(() => null);
  if (response.status === 401) throw new SignedOut(result?.error || 'Please sign in again');
  if (!response.ok) throw new Error(result?.error || 'Something went wrong. Please try again.');
  return result as T;
}

async function post(body: Record<string, unknown>) {
  const response = await fetch('/api/portal/action', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
  const result = await response.json().catch(() => null);
  if (!response.ok) throw new Error(result?.error || 'Something went wrong. Please try again.');
  return result;
}

const LOOK_WAIT = 2000;
const SUPPLIER_TABS = ['Overview', 'Orders', 'Deliveries', 'Requests for quotes', 'Bills', 'Payments', 'Your details'] as const;

const invoiceBadge = (i: Invoice) => (i.status === 'paid' ? ['paid', 'Paid'] : i.overdue ? ['overdue', 'Overdue'] : i.status === 'partial' ? ['partial', 'Part paid'] : ['sent', 'Open']);

export default function PortalHome() {
  const router = useRouter();
  const [me, setMe] = useState<Me | null>(null);
  const [signedOut, setSignedOut] = useState(false);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<string>('Overview');
  const [look, setLook] = useState<PortalLook | null>(null);
  const [onboarding, setOnboarding] = useState<CustomerOnboarding[]>([]);

  const load = useCallback(async () => {
    try {
      // Asked together, so the page is drawn once in the company's look; without one it keeps the standard look.
      // A slow look never holds the portal up: it is put on when it arrives
      const dressed = get<PortalLook>('look').then(setLook, () => undefined);
      const [response] = await Promise.all([fetch('/api/portal/session', { cache: 'no-store' }), Promise.race([dressed, new Promise((done) => setTimeout(done, LOOK_WAIT))])]);
      const result = await response.json().catch(() => null);
      if (response.status === 401) { setSignedOut(true); return; }
      if (!response.ok) throw new Error(result?.error || 'Something went wrong. Please try again.');
      setMe(result);
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  // The Spreadsheets tab only shows while the company shares one with this customer
  const [sheets, setSheets] = useState<PortalSheet[]>([]);
  useEffect(() => { if (me?.kind === 'customer') get<PortalSheet[]>('sheets').then(setSheets, () => setSheets([])); }, [me?.kind]);
  // The Onboarding tab only shows while the customer has an onboarding plan
  useEffect(() => { if (me?.kind === 'customer') get<CustomerOnboarding[]>('onboarding').then(setOnboarding, () => setOnboarding([])); }, [me?.kind]);

  // Secure messages show only when the company has switched them on
  const [secure, setSecure] = useState<PortalSecureInfo | null>(null);
  const loadSecure = useCallback(() => { get<PortalSecureInfo>('secure').then(setSecure, () => setSecure(null)); }, []);
  // Leaving the tab with an unsent message or an uncopied link asks first
  const unsaved = useRef<Unsaved>('');
  const openTab = async (next: string) => { if (await okToLeave(unsaved.current)) setTab(next); };
  // Counted for the company's report; a failure is nothing the customer needs to know about
  useEffect(() => { if (me?.kind === 'customer' && !me.preview) post({ action: 'visit' }).catch(() => undefined); }, [me?.kind, me?.preview]);
  const personKind = me?.kind;
  useEffect(() => { if (personKind) loadSecure(); }, [personKind, loadSecure]);

  const onError = (err: any) => {
    if (err instanceof SignedOut) setSignedOut(true);
    else toast.error('That didn’t load', { detail: err.message });
  };

  const signOut = async () => {
    await fetch('/api/portal/session', { method: 'DELETE' }).catch(() => null);
    router.replace(me ? `/portal?c=${me.key}` : '/portal');
  };

  if (signedOut) {
    let key = '';
    try { key = window.localStorage.getItem('getly-portal-key') || ''; } catch { key = ''; }
    return (
      <div className={p.shell}>
        <Head><title>Signed out</title><meta name="robots" content="noindex" /></Head>
        <div className={p.body}><div className="card"><EmptyState icon="info" title="You’re signed out" line="Sign-ins last a week. Ask for a new link to carry on."
          action={key ? { label: 'Sign in', href: `/portal?c=${key}` } : undefined} /></div></div>
      </div>
    );
  }

  if (error) return <div className={p.shell}><div className={p.body}><div className="card"><EmptyState icon="error" title="The portal didn’t load" line={error} action={{ label: 'Try again', onClick: load }} /></div></div></div>;

  const chosenTabs = customerTabs(look?.menu);
  const baseTabs: readonly string[] = me?.kind === 'supplier' ? SUPPLIER_TABS : onboarding.length ? ['Overview', 'Onboarding', ...chosenTabs.slice(1)] : chosenTabs;
  const links = portalLinks(look);
  const tabs = [...baseTabs, ...(sheets.length ? ['Spreadsheets'] : []), ...(secure?.page ? ['Secure message'] : [])];

  return (
    <div className={`${p.shell} ${look?.big_buttons ? p.bigButtons : ''}`} style={lookStyle(look)}>
      <Head><title>{me ? `${me.company} portal` : 'Portal'}</title><meta name="robots" content="noindex" /></Head>
      {me?.preview && <div className={p.preview}><Icon name="info" size={16} /> You’re previewing the portal as {me.name}. Nothing you do here is saved or sent.</div>}
      <header className={p.bar}>
        <PortalLogo url={look?.logo_url} company={me?.company || ''} />
        <div className={p.grow}>
          <strong>{me?.company || <Skeleton width={140} height={14} />}</strong>
          <span>{me ? `${me.name} · ${me.email}` : ''}</span>
        </div>
        {me && <button className="small" onClick={signOut}>{me.preview ? 'End preview' : 'Sign out'}</button>}
      </header>
      <main className={p.body}>
        {!me ? <><Skeleton height={28} width="40%" /><Skeleton height={120} radius={12} /><SkeletonTable rows={4} columns={4} /></> : (
          <>
            <div className={p.hello}>
              <h1>Hello {me.name.split(' ')[0]}</h1>
              <p>{look?.welcome || me.welcome || (me.kind === 'supplier' ? `Your orders, bills and payments with ${me.company}.` : `Your invoices, statement and payments with ${me.company}.`)}</p>
            </div>
            <div className={p.tabs} role="tablist">
              {tabs.map((t) => <button key={t} role="tab" aria-selected={tab === t} onClick={() => openTab(t)}>{t}</button>)}
            </div>
            {links.length > 0 && (
              <nav className={p.links} aria-label={`Links from ${me.company}`}>
                {links.map((l) => (
                  <a key={l.id} href={l.url} {...(l.new_tab ? { target: '_blank' } : {})} rel="noopener noreferrer">
                    <Icon name={l.icon} size={15} />{l.name}{l.new_tab && <span className="sr-only"> (opens a new tab)</span>}
                  </a>
                ))}
              </nav>
            )}
            {tab === 'Secure message' && secure ? <SecurePage info={secure} company={me.company} post={post} onSent={loadSecure} onUnsaved={(what) => { unsaved.current = what; }} />
              : tab === 'Spreadsheets' && sheets.length ? <PortalSheets sheets={sheets} open={(id) => get('sheet', { id })} onError={onError} />
              : me.kind === 'customer' && tab === 'Onboarding'
              ? <div className="stack">{onboarding.map((plan, i) => <OnboardingCustomerView key={i} plan={plan} />)}</div>
              : me.kind === 'customer' ? <Customer me={me} tab={tab} setTab={setTab} articles={chosenTabs.includes('Help')} secure={secure} onSecure={loadSecure} onError={onError} /> : <Supplier me={me} tab={tab} onError={onError} />}
          </>
        )}
      </main>
    </div>
  );
}

function InvoiceTable({ rows, compact }: { rows: Invoice[]; compact?: boolean }) {
  return (
    <div className="table-wrap"><table>
      <thead><tr><th>Invoice</th>{!compact && <th>Date</th>}<th>Due</th><th>Status</th><th className="num">Amount</th><th className="num">Left to pay</th><th /></tr></thead>
      <tbody>{rows.map((i) => {
        const [badge, label] = invoiceBadge(i);
        return (
          <tr key={i.id}>
            <td><Link href={`/portal/invoice/${i.id}`}><strong>{i.number}</strong></Link></td>
            {!compact && <td>{dayText(i.date)}</td>}
            <td>{dayText(i.due)}</td>
            <td><span className={`badge ${badge}`}>{label}</span></td>
            <td className="num">{moneyText(i.amount, i.currency)}</td>
            <td className="num">{i.balance > 0 ? moneyText(i.balance, i.currency) : '-'}</td>
            <td className="row-actions">
              <Link className="button small ghost" href={`/portal/invoice/${i.id}`}>View</Link>
              {i.pay_url && <a className="button small primary always" href={i.pay_url}>Pay</a>}
            </td>
          </tr>
        );
      })}</tbody>
    </table></div>
  );
}

function Customer({ me, tab, setTab, articles, secure, onSecure, onError }: { me: Me; tab: string; setTab: (t: string) => void; articles: boolean; secure: PortalSecureInfo | null; onSecure: () => void; onError: (e: any) => void }) {
  const [invoices, setInvoices] = useState<Invoice[] | null>(null);
  useEffect(() => { get<Invoice[]>('invoices').then(setInvoices, onError); }, []);

  if (tab === 'Questions') return <Questions help={articles} company={me.company} get={get} post={post} onError={onError} />;
  if (tab === 'Feedback') return <Feedback company={me.company} get={get} post={post} onError={onError} />;

  if (!me.has_account && tab !== 'Help') {
    return <div className="card"><EmptyState icon="invoice" title="No account to show yet" line={`${me.company} hasn’t linked an account to your sign-in. You can still ask for help.`}
      action={{ label: 'Ask for help', onClick: () => setTab('Help') }} /></div>;
  }

  if (tab === 'Overview') {
    const open = (invoices || []).filter((i) => i.balance > 0);
    return (
      <>
        <div className="stats">
          <div className="card"><div className="stat-label">You owe</div><div className="stat-value">{moneyText(me.owed, me.currency)}</div><span className="muted">{open.length} open {open.length === 1 ? 'invoice' : 'invoices'}</span></div>
          <div className="card"><div className="stat-label">Overdue</div><div className="stat-value">{me.overdue || 0}</div><span className="muted">{me.overdue ? 'Past the due date' : 'Nothing overdue. Thank you.'}</span></div>
        </div>
        <section className="card">
          <h3 style={{ marginTop: 0 }}>To pay</h3>
          {!invoices ? <SkeletonTable rows={3} columns={5} /> : open.length === 0
            ? <EmptyState compact tone="done" icon="inbox" title="All paid up" line="There’s nothing to pay right now." />
            : <InvoiceTable rows={open} compact />}
        </section>
      </>
    );
  }
  if (tab === 'Invoices') {
    return <section className="card">{!invoices ? <SkeletonTable rows={5} columns={6} /> : invoices.length === 0 ? <EmptyState compact icon="invoice" title="No invoices yet" /> : <InvoiceTable rows={invoices} />}</section>;
  }
  if (tab === 'Quotes') return <Quotes me={me} onError={onError} />;
  if (tab === 'Orders') return <CustomerOrders onError={onError} />;
  if (tab === 'Bookings') return <Bookings onError={onError} />;
  if (tab === 'Statement') return <Statement onError={onError} />;
  if (tab === 'Payments') return <Payments onError={onError} />;
  return (
    <>
      {articles && <HelpArticles company={me.company} get={get} post={post} onError={onError} />}
      <Help me={me} secure={secure} onSecure={onSecure} onError={onError} />
    </>
  );
}

const nice = (s: string | null) => (s ? s.charAt(0).toUpperCase() + s.slice(1).replace(/_/g, ' ') : '-');
const whenText = (iso: string | null) => (iso ? new Date(iso).toLocaleString([], { day: 'numeric', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' }) : 'Not scheduled yet');

// Orders this customer placed: shop and online orders (with delivery progress) and sales orders
function CustomerOrders({ onError }: { onError: (e: any) => void }) {
  const [rows, setRows] = useState<any[] | null>(null);
  useEffect(() => { get<any[]>('orders').then(setRows, onError); }, []);
  const progress = (o: any) => {
    if (o.delivered_at) return ['paid', `Delivered ${dayText(o.delivered_at)}`];
    if (o.shipped_at) return ['scheduled', `Shipped ${dayText(o.shipped_at)}`];
    if (o.status === 'cancelled') return ['overdue', 'Cancelled'];
    return ['pending', nice(o.status)];
  };
  return (
    <section className="card">
      {!rows ? <SkeletonTable rows={4} columns={5} /> : rows.length === 0 ? <EmptyState compact icon="item" title="No orders yet" /> : (
        <div className="table-wrap"><table>
          <thead><tr><th>Order</th><th>Date</th><th>Status</th><th>Tracking</th><th className="num">Total</th></tr></thead>
          <tbody>{rows.map((o) => {
            const [badge, text] = progress(o);
            return (
              <tr key={o.kind + o.number}>
                <td className="wrap"><strong>{o.kind === 'sales' ? `SO-${o.number}` : `#${o.number}`}</strong>
                  {(o.lines || []).length > 0 && <div className="muted small">{o.lines.map((l: any) => [l.quantity && `${l.quantity} ×`, l.name].filter(Boolean).join(' ')).slice(0, 3).join(', ')}</div>}</td>
                <td>{dayText(o.date)}</td>
                <td><span className={`badge ${badge}`}>{text}</span></td>
                <td className="small">{o.tracking || o.awb || '-'}</td>
                <td className="num">{moneyText(o.total, o.currency)}</td>
              </tr>
            );
          })}</tbody>
        </table></div>
      )}
    </section>
  );
}

// Appointments and service visits: upcoming first
function Bookings({ onError }: { onError: (e: any) => void }) {
  const [rows, setRows] = useState<any[] | null>(null);
  useEffect(() => { get<any[]>('bookings').then(setRows, onError); }, []);
  const badgeFor = (s: string) => (s === 'cancelled' ? 'overdue' : ['completed', 'done', 'attended'].includes(s) ? 'paid' : 'scheduled');
  return (
    <section className="card">
      {!rows ? <SkeletonTable rows={4} columns={4} /> : rows.length === 0 ? <EmptyState compact icon="clock" title="No bookings yet" /> : (
        <div className="table-wrap"><table>
          <thead><tr><th>What</th><th>When</th><th>Where</th><th>Status</th></tr></thead>
          <tbody>{rows.map((b, i) => (
            <tr key={i}>
              <td className="wrap"><strong>{b.title}</strong><div className="muted small">{b.kind === 'visit' ? 'Service visit' : 'Appointment'}</div></td>
              <td>{whenText(b.starts_at)}</td>
              <td className="wrap small">{b.place ? nice(b.place) : '-'}</td>
              <td><span className={`badge ${badgeFor(b.status)}`}>{nice(b.status)}</span>
                {/^[0-9a-f]{64}$/.test(b.manage || '') && <div><a href={`/book/cancel/${b.manage}`}>{new Date(b.starts_at) > new Date() ? 'Change or cancel' : 'Leave a review'}</a></div>}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
    </section>
  );
}

// Quotes sent to this customer: accept or decline the open ones
function Quotes({ me, onError }: { me: Me; onError: (e: any) => void }) {
  const [rows, setRows] = useState<any[] | null>(null);
  const [busy, setBusy] = useState('');
  const load = () => get<any[]>('quotes').then(setRows, onError);
  useEffect(() => { load(); }, []);
  const decide = async (q: any, accept: boolean) => {
    const note = accept ? '' : (window.prompt('Anything you’d like us to know? (optional)') ?? null);
    if (note === null) return;
    if (accept && !(await confirmDialog(`Accept quote ${q.number} for ${moneyText(q.total, q.currency)}?`))) return;
    setBusy(q.id);
    try {
      await post({ action: 'quote', id: q.id, accept, note });
      await load();
    } catch (err) { onError(err); } finally { setBusy(''); }
  };
  const label: Record<string, [string, string]> = {
    sent: ['pending', 'Waiting for your answer'], accepted: ['paid', 'Accepted'], declined: ['overdue', 'Declined'], expired: ['partial', 'Expired']
  };
  return (
    <section className="card">
      {!rows ? <SkeletonTable rows={4} columns={5} /> : rows.length === 0 ? <EmptyState compact icon="quote" title="No quotes yet" line={`Quotes from ${me.company} will show here.`} /> : (
        <div className="table-wrap"><table>
          <thead><tr><th>Quote</th><th>Date</th><th>Valid until</th><th>Status</th><th className="num">Total</th><th /></tr></thead>
          <tbody>{rows.map((q) => {
            const [badge, text] = label[q.status] || ['pending', q.status];
            return (
              <tr key={q.id}>
                <td className="wrap"><strong>{q.number}</strong>{(q.lines || []).length > 0 && <div className="muted small">{q.lines.map((l: any) => l.description || l.name).filter(Boolean).slice(0, 3).join(', ')}</div>}</td>
                <td>{dayText(q.date)}</td><td>{dayText(q.valid_until)}</td>
                <td><span className={`badge ${badge}`}>{text}</span></td>
                <td className="num">{moneyText(q.total, q.currency)}</td>
                <td className="row-actions">{q.status === 'sent' && !me.preview && (<>
                  <button className="small ghost" disabled={busy === q.id} onClick={() => decide(q, false)}>Decline</button>
                  <button className="small primary always" disabled={busy === q.id} onClick={() => decide(q, true)}>Accept</button>
                </>)}</td>
              </tr>
            );
          })}</tbody>
        </table></div>
      )}
    </section>
  );
}

function Statement({ onError }: { onError: (e: any) => void }) {
  const [data, setData] = useState<any>(null);
  useEffect(() => { get('statement').then(setData, onError); }, []);
  if (!data) return <section className="card"><SkeletonTable rows={6} columns={5} /></section>;
  const cur = data.currency;
  return (
    <section className="card">
      <div style={{ display: 'flex', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap', alignItems: 'baseline' }}>
        <h3 style={{ margin: 0 }}>Statement, {dayText(data.from)} to {dayText(data.to)}</h3>
        <button className="small" onClick={() => window.print()}><Icon name="docs" size={14} /> Print or save as PDF</button>
      </div>
      <div className="stats" style={{ margin: 'var(--s-3) 0' }}>
        <div className="card"><div className="stat-label">Opening balance</div><div className="stat-value">{moneyText(data.opening, cur)}</div></div>
        <div className="card"><div className="stat-label">Invoiced</div><div className="stat-value">{moneyText(data.invoiced, cur)}</div></div>
        <div className="card"><div className="stat-label">Paid</div><div className="stat-value">{moneyText(data.received, cur)}</div></div>
        <div className="card"><div className="stat-label">Balance now</div><div className="stat-value">{moneyText(data.closing, cur)}</div></div>
      </div>
      {data.lines.length === 0 ? <p className="muted">Nothing in this period.</p> : (
        <div className="table-wrap"><table>
          <thead><tr><th>Date</th><th>Details</th><th className="num">Charged</th><th className="num">Paid or credited</th><th className="num">Balance</th></tr></thead>
          <tbody>{data.lines.map((l: any, i: number) => (
            <tr key={i}><td>{dayText(l.date)}</td><td className="wrap"><strong>{l.reference}</strong> <span className="muted">{l.description}</span></td>
              <td className="num">{l.charge ? moneyText(l.charge, cur) : ''}</td><td className="num">{l.credit ? moneyText(l.credit, cur) : ''}</td><td className="num">{moneyText(l.balance, cur)}</td></tr>
          ))}</tbody>
        </table></div>
      )}
    </section>
  );
}

function Payments({ onError }: { onError: (e: any) => void }) {
  const [rows, setRows] = useState<any[] | null>(null);
  useEffect(() => { get<any[]>('payments').then(setRows, onError); }, []);
  return (
    <section className="card">
      {!rows ? <SkeletonTable rows={4} columns={4} /> : rows.length === 0 ? <EmptyState compact icon="money" title="No payments yet" /> : (
        <div className="table-wrap"><table>
          <thead><tr><th>Date</th><th>For</th><th>Reference</th><th className="num">Amount</th></tr></thead>
          <tbody>{rows.map((r, i) => <tr key={i}><td>{dayText(r.date)}</td><td>{r.number}{r.vendor_ref ? <span className="muted"> · your ref {r.vendor_ref}</span> : null}</td><td>{r.reference || '-'}</td><td className="num">{moneyText(r.amount, r.currency)}</td></tr>)}</tbody>
        </table></div>
      )}
    </section>
  );
}

const TICKET: Record<string, [string, string]> = {
  new: ['new', 'Received'], in_progress: ['pending', 'Being looked at'], waiting: ['waiting', 'Waiting for you'], solved: ['solved', 'Solved'], closed: ['closed', 'Closed']
};

function Help({ me, secure, onSecure, onError }: { me: Me; secure: PortalSecureInfo | null; onSecure: () => void; onError: (e: any) => void }) {
  const [rows, setRows] = useState<any[] | null>(null);
  const [subject, setSubject] = useState('');
  const [sending, setSending] = useState<any>(null);
  const [description, setDescription] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const load = () => get<any[]>('tickets').then(setRows, onError);
  useEffect(() => { load(); }, []);
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true);
    setError('');
    try {
      const result = await post({ action: 'ticket', subject, description });
      toast.success('Request sent', { detail: `Number ${result.number}. ${me.company} will reply by email.` });
      setSubject('');
      setDescription('');
      load();
    } catch (err: any) { setError(err.message); } finally { setBusy(false); }
  };
  return (
    <div style={{ display: 'grid', gap: 'var(--s-4)', gridTemplateColumns: 'repeat(auto-fit, minmax(300px, 1fr))', alignItems: 'start' }}>
      <section className="card">
        <h3 style={{ marginTop: 0 }}>Ask {me.company}</h3>
        <form onSubmit={submit} className={p.fields}>
          <label>Subject<input required maxLength={200} value={subject} onChange={(e) => setSubject(e.target.value)} placeholder="e.g. a question about invoice INV-1042" /></label>
          <label>Details<textarea rows={5} maxLength={4000} value={description} onChange={(e) => setDescription(e.target.value)} /></label>
          {error && <p className="error">{error}</p>}
          <div className="form-actions"><button className="primary" disabled={busy}>Send request</button></div>
        </form>
      </section>
      <section className="card">
        <h3 style={{ marginTop: 0 }}>Your requests</h3>
        {!rows ? <SkeletonTable rows={3} columns={3} /> : rows.length === 0 ? <p className="muted" style={{ margin: 0 }}>None yet.</p> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Request</th><th>Status</th><th>Sent</th></tr></thead>
            <tbody>{rows.map((t) => {
              const [badge, label] = TICKET[t.status] || ['draft', t.status];
              return <tr key={t.number}><td className="wrap"><strong>#{t.number}</strong> {t.subject}<SecureLines log={(secure?.log || []).filter((l) => l.ticket === t.number)} />
                {secure?.tickets && t.status !== 'closed' && <div style={{ marginTop: 6 }}><button type="button" className="small" onClick={() => setSending(t)}>Send secure message</button></div>}</td><td><span className={`badge ${badge}`}>{label}</span></td><td>{dayText(t.created_at)}</td></tr>;
            })}</tbody>
          </table></div>
        )}
      </section>
      {secure && sending && <SecureTicketModal info={secure} ticket={sending} post={post} onClose={() => { setSending(null); onSecure(); }} />}
    </div>
  );
}

function Supplier({ me, tab, onError }: { me: Me; tab: string; onError: (e: any) => void }) {
  const [data, setData] = useState<any>(null);
  const load = () => get('supplier').then(setData, onError);
  useEffect(() => { load(); }, []);
  if (tab === 'Payments') return <Payments onError={onError} />;
  if (tab === 'Requests for quotes') return <Rfqs onError={onError} />;
  if (tab === 'Deliveries') return <SupplierDeliveries preview={!!me.preview} get={get} post={post} onError={onError} />;
  if (!data) return <section className="card"><SkeletonTable rows={4} columns={5} /></section>;
  const bills: any[] = data.bills;
  const orders: any[] = data.orders;

  const billTable = (rows: any[]) => (
    <div className="table-wrap"><table>
      <thead><tr><th>Bill</th><th>Your ref</th><th>Due</th><th>Status</th><th className="num">Amount</th><th className="num">Still to be paid</th></tr></thead>
      <tbody>{rows.map((b) => (
        <tr key={b.id}><td><strong>{b.number}</strong>{b.po && <div className="muted small">Order {b.po}</div>}</td><td>{b.vendor_ref || '-'}</td><td>{dayText(b.due)}</td>
          <td><span className={`badge ${b.status === 'paid' ? 'paid' : b.status === 'partial' ? 'partial' : b.status === 'checking' ? 'scheduled' : 'pending'}`}>{b.status === 'paid' ? 'Paid' : b.status === 'partial' ? 'Part paid' : b.status === 'checking' ? 'Received, being checked' : 'Waiting for payment'}</span></td>
          <td className="num">{moneyText(b.amount, b.currency)}</td><td className="num">{b.balance > 0 ? moneyText(b.balance, b.currency) : '-'}</td></tr>
      ))}</tbody>
    </table></div>
  );

  if (tab === 'Overview') {
    const unpaid = bills.filter((b) => b.balance > 0);
    return (
      <>
        <div className="stats">
          <div className="card"><div className="stat-label">Owed to you</div><div className="stat-value">{moneyText(me.unpaid_bills, me.currency)}</div><span className="muted">{unpaid.length} unpaid {unpaid.length === 1 ? 'bill' : 'bills'}</span></div>
          <div className="card"><div className="stat-label">Open orders</div><div className="stat-value">{me.open_orders || 0}</div><span className="muted">Waiting to be billed</span></div>
        </div>
        <section className="card"><h3 style={{ marginTop: 0 }}>Unpaid bills</h3>{unpaid.length === 0 ? <EmptyState compact tone="done" icon="inbox" title="Everything is paid" /> : billTable(unpaid)}</section>
      </>
    );
  }
  if (tab === 'Bills') return <section className="card">{bills.length === 0 ? <EmptyState compact icon="invoice" title="No bills yet" /> : billTable(bills)}</section>;
  if (tab === 'Orders') {
    return (
      <section className="card">
        {orders.length === 0 ? <EmptyState compact icon="item" title="No purchase orders yet" /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Order</th><th>Ordered</th><th>Expected</th><th>Status</th><th className="num">Amount</th><th /></tr></thead>
            <tbody>{orders.map((o) => (
              <tr key={o.id}><td className="wrap"><strong>{o.number}</strong>{(o.lines || []).length > 0 && <div className="muted small">{o.lines.map((l: any) => l.description || l.name).filter(Boolean).slice(0, 3).join(', ')}</div>}</td>
                <td>{dayText(o.date)}</td><td>{dayText(o.expected)}{o.promised && <div className="muted small">You promised {dayText(o.promised)}</div>}</td>
                <td><span className={`badge ${o.status === 'billed' ? 'paid' : o.status === 'pending' ? 'pending' : o.confirmed_at ? 'paid' : 'scheduled'}`}>
                  {o.status === 'billed' ? 'Billed' : o.status === 'pending' ? 'Waiting for approval' : o.status === 'approved' ? (o.confirmed_at ? 'Confirmed' : 'Please confirm') : o.status}</span></td>
                <td className="num">{moneyText(o.amount, o.currency)}</td>
                <td className="row-actions">
                  {o.status === 'approved' && !o.confirmed_at && !me.preview && <ConfirmOrder order={o} onDone={load} onError={onError} />}
                  {o.billable && !me.preview && <SendBill order={o} onDone={load} onError={onError} />}
                </td></tr>
            ))}</tbody>
          </table></div>
        )}
      </section>
    );
  }
  return <Details me={me} vendor={data.vendor} onSaved={load} />;
}

// Supplier sends their invoice for an approved order. It becomes a draft bill the company checks and posts.
function SendBill({ order, onDone, onError }: { order: any; onDone: () => void; onError: (e: any) => void }) {
  const todayText = new Date().toISOString().slice(0, 10);
  const [open, setOpen] = useState(false);
  const [ref, setRef] = useState('');
  const [date, setDate] = useState(todayText);
  const [busy, setBusy] = useState(false);
  if (!open) return <button className="small ghost" onClick={() => setOpen(true)}>Send bill</button>;
  const send = async (event: FormEvent) => {
    event.preventDefault();
    setBusy(true);
    try {
      const r: any = await post({ action: 'bill', id: order.id, ref, date });
      toast.success(`Bill sent for ${moneyText(r?.amount ?? order.amount, order.currency)}. We'll check it against the order.`);
      onDone();
    } catch (err) { onError(err); setBusy(false); }
  };
  return (
    <form onSubmit={send} style={{ display: 'flex', gap: 6, alignItems: 'center', justifyContent: 'flex-end', flexWrap: 'wrap' }}>
      <label className="small">Your invoice no. <input required maxLength={60} value={ref} onChange={(e) => setRef(e.target.value)} style={{ width: 110 }} /></label>
      <label className="small">Date <input type="date" required max={todayText} value={date} onChange={(e) => setDate(e.target.value)} /></label>
      <span className="muted small">{moneyText(order.amount, order.currency)}</span>
      <button className="small primary always" disabled={busy}>Send</button>
    </form>
  );
}

// Requests for quotes sent to this supplier; each opens the quote form for that request
function Rfqs({ onError }: { onError: (e: any) => void }) {
  const [rows, setRows] = useState<any[] | null>(null);
  useEffect(() => { get<any[]>('rfqs').then(setRows, onError); }, []);
  const label: Record<string, [string, string]> = { open: ['pending', 'Open'], won: ['paid', 'You won this'], closed: ['scheduled', 'Closed'] };
  return (
    <section className="card">
      {!rows ? <SkeletonTable rows={4} columns={5} /> : rows.length === 0 ? <EmptyState compact icon="quote" title="No requests for quotes yet" /> : (
        <div className="table-wrap"><table>
          <thead><tr><th>Request</th><th>Reply by</th><th>Status</th><th>Your quote</th><th /></tr></thead>
          <tbody>{rows.map((r) => {
            const [badge, text] = label[r.status] || ['pending', r.status];
            return (
              <tr key={r.link}>
                <td className="wrap"><strong>{r.number}</strong> {r.title}</td>
                <td>{dayText(r.due)}</td>
                <td><span className={`badge ${badge}`}>{text}</span></td>
                <td>{r.quoted ? (r.total != null ? `Sent · ${r.total}` : 'Sent') : <span className="muted">Not sent</span>}</td>
                <td className="row-actions"><Link className={`button small ${r.open ? 'primary always' : 'ghost'}`} href={r.link}>{r.open ? (r.quoted ? 'Change quote' : 'Quote') : 'View'}</Link></td>
              </tr>
            );
          })}</tbody>
        </table></div>
      )}
    </section>
  );
}

// Supplier confirms an approved order and the day they'll deliver it
function ConfirmOrder({ order, onDone, onError }: { order: any; onDone: () => void; onError: (e: any) => void }) {
  const todayText = new Date().toISOString().slice(0, 10);
  const [open, setOpen] = useState(false);
  const [promised, setPromised] = useState(order.expected && order.expected >= todayText ? order.expected : todayText);
  const [busy, setBusy] = useState(false);
  if (!open) return <button className="small primary always" onClick={() => setOpen(true)}>Confirm</button>;
  const send = async (event: FormEvent) => {
    event.preventDefault();
    setBusy(true);
    try { await post({ action: 'po_confirm', id: order.id, promised }); onDone(); } catch (err) { onError(err); setBusy(false); }
  };
  return (
    <form onSubmit={send} style={{ display: 'flex', gap: 6, alignItems: 'center', justifyContent: 'flex-end' }}>
      <label className="small">Deliver by <input type="date" required min={todayText} value={promised} onChange={(e) => setPromised(e.target.value)} /></label>
      <button className="small primary always" disabled={busy}>Send</button>
    </form>
  );
}

function Details({ me, vendor, onSaved }: { me: Me; vendor: any; onSaved: () => void }) {
  const [form, setForm] = useState({ email: vendor.email || '', phone: vendor.phone || '', address: vendor.address || '' });
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true);
    setError('');
    try {
      await post({ action: 'vendor', ...form });
      toast.success('Details saved', { detail: `${me.company} will use these from now on.` });
      onSaved();
    } catch (err: any) { setError(err.message); } finally { setBusy(false); }
  };
  return (
    <section className="card" style={{ maxWidth: 560 }}>
      <h3 style={{ marginTop: 0 }}>{vendor.name}</h3>
      <form onSubmit={submit} className={p.fields}>
        <label>Email for orders and remittances<input type="email" maxLength={254} value={form.email} onChange={(e) => setForm({ ...form, email: e.target.value })} /></label>
        <label>Phone<input maxLength={40} value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} /></label>
        <label>Address<textarea rows={3} maxLength={500} value={form.address} onChange={(e) => setForm({ ...form, address: e.target.value })} /></label>
        <p className="muted small" style={{ margin: 0 }}>You sign in with {me.email}. To change that, ask {me.company}.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions"><button className="primary" disabled={busy}>Save details</button></div>
      </form>
    </section>
  );
}
