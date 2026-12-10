import Link from 'next/link';
import { Fragment, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import { toast } from '@/components/Toast';
import { LoadState, Tabs, when } from '@/components/SectorKit';
import { rpc } from '@/lib/db';
import { count } from '@/lib/format';
import { pushMessages } from '@/lib/msgClient';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

export default function ShopTickets() {
  return <AppShell><TicketsApp /></AppShell>;
}

type Serial = { item?: string; serial: string };
type Ticket = {
  order_id: string; number: string | number; ticket: string; label: string; details: string | null; pickup_on: string | null;
  status: 'open' | 'ready' | 'collected'; ready_at: string | null; collected_at: string | null; customer_name: string | null;
  phone: string | null; email: string | null; total: number; currency: string; created_at: string;
  measurements: Record<string, any> | null; serials: Serial[] | null;
};
type Rental = { order_id: string; number: string | number; return_on: string | null; returned_at: string | null; customer_name: string | null; phone: string | null; serials: Serial[] | null; overdue: boolean };
type Warranty = { order_id: string; number: string | number; warranty_end: string; customer_name: string | null; serials: Serial[] | null };
type Data = { tickets: Ticket[]; rentals: Rental[]; warranties: Warranty[] };
type View = 'tickets' | 'rentals' | 'warranties';
type Action = 'ready' | 'collected' | 'reopen' | 'returned';

const today = () => new Date().toISOString().slice(0, 10);
const day = (v?: string | null) => (v ? new Date(v.length <= 10 ? `${v}T00:00:00` : v).toLocaleDateString(undefined, { dateStyle: 'medium' }) : '');
const daysUntil = (v: string) => Math.round((new Date(`${v.slice(0, 10)}T00:00:00`).getTime() - new Date(`${today()}T00:00:00`).getTime()) / 86400000);
const TICKET_BADGE: Record<string, [string, string]> = { open: ['open', 'Open'], ready: ['pending', 'Ready to collect'], collected: ['done', 'Collected'] };

// Rows where any of the given texts contains the search (case-insensitive)
const matches = (q: string, ...texts: unknown[]) => {
  const text = q.trim().toLowerCase();
  return !text || texts.some((v) => String(v ?? '').toLowerCase().includes(text));
};
const serialText = (serials: Serial[] | null) => (serials || []).map((x) => `${x.item || ''} ${x.serial}`).join(' ');

function SearchBox({ value, onChange, label, placeholder }: { value: string; onChange: (v: string) => void; label: string; placeholder: string }) {
  return <label>{label}<input type="search" value={value} onChange={(e) => onChange(e.target.value)} placeholder={placeholder} /></label>;
}

const normalise = (d: any): Data => ({ tickets: d?.tickets || [], rentals: d?.rentals || [], warranties: d?.warranties || [] });

function TicketsApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState<View>('tickets');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(normalise(await rpc('commerce', 'pos_tickets'))); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const act = (order: string, action: Action) => run(async () => {
    setProblem('');
    try {
      setData(normalise(await rpc('commerce', 'pos_ticket_set', { p_order: order, p_action: action })));
      if (action === 'ready') {
        pushMessages();
        toast.success('Customer told it is ready', { detail: 'Sent by your SMS, WhatsApp or email rules' });
      } else {
        toast.success(action === 'collected' ? 'Marked as collected' : action === 'returned' ? 'Marked as returned' : 'Ticket reopened');
      }
    } catch (err: any) { setProblem(err.message); }
  });

  const openCount = data ? data.tickets.filter((t) => t.status === 'open').length : 0;
  const lateTickets = data ? data.tickets.filter((t) => t.status === 'open' && t.pickup_on && t.pickup_on.slice(0, 10) < today()).length : 0;
  const waiting = data ? data.tickets.filter((t) => t.status === 'ready').length : 0;
  const rentalsOut = data ? data.rentals.filter((r) => !r.returned_at) : [];
  const lateRentals = rentalsOut.filter((r) => r.overdue).length;

  return (
    <div className="stack">
      <ShopNav />
      <div className="page-head">
        <div>
          <h1>Tickets and rentals</h1>
          <p className="muted">Repairs, alterations and orders left with you, things rented out, and warranties ending soon. Tickets and rentals are made at the register.</p>
        </div>
        <Link href="/dashboard/shop/pos-industry" className="button">Till setup by industry</Link>
      </div>
      <LoadState error={error} data={data} reload={load} what="Tickets">
        {data && <>
          <Attention clear="Every ticket is on time and every rental is back when due." items={[
            lateTickets > 0 && { label: `${count(lateTickets)} ${lateTickets === 1 ? 'ticket is' : 'tickets are'} past the promised date`, onClick: () => setView('tickets'), cta: 'Show', tone: 'danger' },
            waiting > 0 && { label: `${count(waiting)} ${waiting === 1 ? 'job is' : 'jobs are'} ready and waiting to be collected`, onClick: () => setView('tickets'), cta: 'Show', tone: 'warn' },
            lateRentals > 0 && { label: `${count(lateRentals)} ${lateRentals === 1 ? 'rental is' : 'rentals are'} overdue`, onClick: () => setView('rentals'), cta: 'Show', tone: 'danger' }
          ]} />
          <div className="stats">
            <div className="card"><div className="stat-label">Open tickets</div><div className="stat-value">{count(openCount)}</div></div>
            <div className="card"><div className="stat-label">Ready to collect</div><div className="stat-value">{count(waiting)}</div></div>
            <div className="card"><div className="stat-label">Rentals out</div><div className="stat-value">{count(rentalsOut.length)}</div></div>
            <div className="card"><div className="stat-label">Warranties ending in 90 days</div><div className="stat-value">{count(data.warranties.length)}</div></div>
          </div>
          <ErrorNotice title="That change didn’t save" message={problem} onRetry={() => { setProblem(''); load(); }} />
          <Tabs panelId="tickets-panel" label="Tickets and rentals" value={view} onChange={setView}
            tabs={[['tickets', `Tickets (${count(data.tickets.length)})`], ['rentals', `Rentals (${count(data.rentals.length)})`], ['warranties', `Warranties (${count(data.warranties.length)})`]]} />
          <div role="tabpanel" id="tickets-panel" aria-labelledby={`tickets-panel-tab-${view}`}>
            {view === 'tickets' && <Tickets list={data.tickets} busy={busy} act={act} />}
            {view === 'rentals' && <Rentals list={data.rentals} busy={busy} act={act} />}
            {view === 'warranties' && <Warranties list={data.warranties} />}
          </div>
        </>}
      </LoadState>
    </div>
  );
}

function SetupHint({ title, line }: { title: string; line: string }) {
  return (
    <EmptyState compact icon="inbox" title={title} line={line}
      action={{ label: 'Till setup by industry', href: '/dashboard/shop/pos-industry' }}
      secondary={{ label: 'Open the register', href: '/dashboard/shop/register' }} />
  );
}

function SerialList({ serials }: { serials: Serial[] | null }) {
  if (!serials || serials.length === 0) return null;
  return (
    <div className="muted small">
      {serials.map((x, i) => <div key={i}>{x.item ? `${x.item}: ` : 'Serial: '}<span style={{ fontFamily: 'var(--font-mono, monospace)' }}>{x.serial}</span></div>)}
    </div>
  );
}

function Measurements({ m }: { m: Record<string, any> | null }) {
  const rows = Object.entries(m || {}).filter(([, v]) => v !== null && v !== undefined && String(v).trim() !== '');
  if (rows.length === 0) return null;
  return (
    <dl className={s.facts} style={{ margin: '4px 0 0', gap: '2px 12px' }}>
      {rows.map(([k, v]) => <Fragment key={k}><dt>{k}</dt><dd>{typeof v === 'object' ? JSON.stringify(v) : String(v)}</dd></Fragment>)}
    </dl>
  );
}

function Customer({ name, phone, email }: { name: string | null; phone: string | null; email?: string | null }) {
  return (
    <>
      {name || <span className="muted">Walk-in customer</span>}
      {phone && <div className="muted small"><a href={`tel:${phone}`}>{phone}</a></div>}
      {email && <div className="muted small">{email}</div>}
    </>
  );
}

function Tickets({ list, busy, act }: { list: Ticket[]; busy: boolean; act: (order: string, a: Action) => void }) {
  const [show, setShow] = useState<'open' | 'ready' | 'collected'>('open');
  const [find, setFind] = useState('');
  const counts = { open: 0, ready: 0, collected: 0 } as Record<string, number>;
  list.forEach((t) => { counts[t.status] = (counts[t.status] || 0) + 1; });
  const inStatus = list.filter((t) => t.status === show);
  const rows = inStatus.filter((t) => matches(find, t.ticket, t.label, t.number, t.customer_name, t.phone, t.email, t.details, serialText(t.serials))).sort((a, b) =>
    show === 'collected' ? String(b.collected_at || '').localeCompare(String(a.collected_at || '')) : String(a.pickup_on || '9999').localeCompare(String(b.pickup_on || '9999')));

  if (list.length === 0) {
    return <section className="card"><SetupHint title="No tickets yet" line="When your industry uses drop-off tickets (repairs, alterations, orders), the register gives each one a ticket and it shows here until the customer collects it." /></section>;
  }
  return (
    <section className="card stack">
      <Tabs panelId="tickets-status-panel" label="Ticket status" value={show} onChange={setShow}
        tabs={[['open', `Open (${count(counts.open)})`], ['ready', `Ready (${count(counts.ready)})`], ['collected', `Collected (${count(counts.collected)})`]]} />
      <div role="tabpanel" id="tickets-status-panel" aria-labelledby={`tickets-status-panel-tab-${show}`}>
        {inStatus.length > 0 && <SearchBox value={find} onChange={setFind} label="Find a ticket" placeholder="Ticket, customer, phone, details or serial" />}
        {inStatus.length > 0 && rows.length === 0 ? (
          <EmptyState compact icon="search" title="No ticket matches" line={`Nothing matches "${find}".`} action={{ label: 'Clear search', onClick: () => setFind('') }} />
        ) : rows.length === 0 ? (
          <EmptyState compact icon="inbox" title={show === 'open' ? 'No open tickets' : show === 'ready' ? 'Nothing waiting to be collected' : 'Nothing collected yet'}
            line={show === 'open' ? 'Every job is ready or collected.' : undefined} tone={show === 'open' ? 'done' : 'plain'} />
        ) : (
          <div className="table-wrap"><table>
            <thead><tr><th>Ticket</th><th>Customer</th><th>Details</th><th>{show === 'collected' ? 'Collected' : 'Due'}</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{rows.map((t) => {
              const late = t.status === 'open' && !!t.pickup_on && t.pickup_on.slice(0, 10) < today();
              const [tone, label] = TICKET_BADGE[t.status] || ['', t.status];
              return (
                <tr key={t.order_id}>
                  <td><strong>{t.ticket}</strong>
                    <div className="muted small">{t.label} · sale #{t.number}</div>
                    <div className="muted small">{amount(t.total, t.currency)}</div>
                  </td>
                  <td><Customer name={t.customer_name} phone={t.phone} email={t.email} /></td>
                  <td style={{ minWidth: 180 }}>
                    {t.details ? <div style={{ whiteSpace: 'pre-wrap' }}>{t.details}</div> : <span className="muted small">No details</span>}
                    <Measurements m={t.measurements} />
                    <SerialList serials={t.serials} />
                  </td>
                  <td>
                    {show === 'collected' ? when(t.collected_at) : t.pickup_on ? (
                      <span className={late ? 'error' : ''}>{day(t.pickup_on)}{late && <div className="small">Overdue</div>}</span>
                    ) : <span className="muted small">No date</span>}
                    {t.status === 'ready' && t.ready_at && <div className="muted small">Ready {when(t.ready_at)}</div>}
                  </td>
                  <td>{late ? <span className="badge overdue">Overdue</span> : <span className={`badge ${tone}`}>{label}</span>}</td>
                  <td>
                    <div className="row-actions" style={{ flexWrap: 'wrap' }}>
                      {t.status === 'open' && <button type="button" className="small primary" disabled={busy} onClick={() => act(t.order_id, 'ready')}>Mark ready</button>}
                      {t.status !== 'collected' && <button type="button" className="small" disabled={busy} onClick={() => act(t.order_id, 'collected')}>Collected</button>}
                      {t.status !== 'open' && <button type="button" className="small" disabled={busy} onClick={() => act(t.order_id, 'reopen')}>Reopen</button>}
                    </div>
                  </td>
                </tr>
              );
            })}</tbody>
          </table></div>
        )}
      </div>
      {show === 'open' && rows.length > 0 && <p className="muted small" style={{ margin: 0 }}>Mark ready sends the customer a ready-to-collect message by your SMS, WhatsApp or email rules in <Link href="/dashboard/setup/messages">Setup → Messages</Link>.</p>}
    </section>
  );
}

function Rentals({ list, busy, act }: { list: Rental[]; busy: boolean; act: (order: string, a: Action) => void }) {
  const [find, setFind] = useState('');
  if (list.length === 0) {
    return <section className="card"><SetupHint title="Nothing rented out" line="When your industry uses rentals, the register asks for a return date on the sale and the rental shows here until it comes back." /></section>;
  }
  const rows = list.filter((r) => matches(find, r.number, r.customer_name, r.phone, serialText(r.serials))).sort((a, b) => Number(!!a.returned_at) - Number(!!b.returned_at) || String(a.return_on || '9999').localeCompare(String(b.return_on || '9999')));
  return (
    <section className="card stack">
      <SearchBox value={find} onChange={setFind} label="Find a rental" placeholder="Sale number, customer, phone or serial" />
      {rows.length === 0 ? <EmptyState compact icon="search" title="No rental matches" line={`Nothing matches "${find}".`} action={{ label: 'Clear search', onClick: () => setFind('') }} /> : (
      <div className="table-wrap"><table>
        <thead><tr><th>Sale</th><th>Customer</th><th>Items</th><th>Due back</th><th><span className="sr-only">Actions</span></th></tr></thead>
        <tbody>{rows.map((r) => (
          <tr key={r.order_id}>
            <td>#{r.number}</td>
            <td><Customer name={r.customer_name} phone={r.phone} /></td>
            <td>{r.serials && r.serials.length > 0 ? <SerialList serials={r.serials} /> : <span className="muted small">No serials recorded</span>}</td>
            <td>
              {r.return_on ? <span className={r.overdue && !r.returned_at ? 'error' : ''}>{day(r.return_on)}</span> : <span className="muted small">No date</span>}
              {r.overdue && !r.returned_at && <> <span className="badge overdue">Overdue</span></>}
              {r.returned_at && <div className="muted small">Returned {when(r.returned_at)}</div>}
            </td>
            <td className="num">
              {r.returned_at ? <span className="badge done">Returned</span>
                : <button type="button" className="small primary" disabled={busy} onClick={() => act(r.order_id, 'returned')}>Mark returned</button>}
            </td>
          </tr>
        ))}</tbody>
      </table></div>
      )}
      <p className="muted small" style={{ marginBottom: 0 }}>Customers get a reminder the day before the return date, if rental reminders are set up in <Link href="/dashboard/setup/messages">Setup → Messages</Link>.</p>
    </section>
  );
}

function Warranties({ list }: { list: Warranty[] }) {
  if (list.length === 0) {
    return <section className="card"><SetupHint title="No warranties ending in the next 90 days" line="When your industry records warranties, the register keeps the end date on each sale. Ones ending in the next 90 days show here." /></section>;
  }
  const rows = [...list].sort((a, b) => String(a.warranty_end).localeCompare(String(b.warranty_end)));
  return (
    <section className="card">
      <div className="table-wrap"><table>
        <thead><tr><th>Sale</th><th>Customer</th><th>Items</th><th>Warranty ends</th></tr></thead>
        <tbody>{rows.map((w) => {
          const left = w.warranty_end ? daysUntil(w.warranty_end) : null;
          return (
            <tr key={w.order_id}>
              <td>#{w.number}</td>
              <td><Customer name={w.customer_name} phone={null} /></td>
              <td>{w.serials && w.serials.length > 0 ? <SerialList serials={w.serials} /> : <span className="muted small">No serials recorded</span>}</td>
              <td>{day(w.warranty_end)}
                {left !== null && <div className="muted small">{left < 0 ? 'Ended' : left === 0 ? 'Ends today' : `${count(left)} ${left === 1 ? 'day' : 'days'} left`}</div>}
              </td>
            </tr>
          );
        })}</tbody>
      </table></div>
      <p className="muted small" style={{ marginBottom: 0 }}>Read only. A good moment to offer an extended warranty or a service.</p>
    </section>
  );
}
