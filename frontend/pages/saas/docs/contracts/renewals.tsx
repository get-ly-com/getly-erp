import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import DocsNav from '@/components/DocsNav';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { cur, day, errorText, inDays } from '@/lib/revenue';
import r from '@/styles/revenue.module.css';
import { contractLabel } from './index';

export default function Renewals() {
  return <AppShell><RenewalsApp /></AppShell>;
}

type Event = { contract_id: string; number: number; title: string; counterparty: string; status: string; auto_renew: boolean; value: number | null; currency: string | null;
  kind: 'notice' | 'renewal' | 'expiry' | 'obligation'; on_date: string; label: string };

const KIND: Record<Event['kind'], string> = { notice: 'Notice deadline', renewal: 'Renews', expiry: 'Ends', obligation: 'Obligation due' };
const iso = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;

function RenewalsApp() {
  const [anchor, setAnchor] = useState(() => { const d = new Date(`${today()}T00:00:00`); d.setDate(1); return d; });
  const [view, setView] = useState<'month' | 'list'>('month');
  const [events, setEvents] = useState<Event[] | null>(null);
  const [error, setError] = useState('');
  const [openEvent, setOpenEvent] = useState<Event | null>(null);

  // The month grid starts on the Monday on or before the 1st and runs six weeks
  const grid = useMemo(() => {
    const first = new Date(anchor);
    const start = new Date(first);
    start.setDate(1 - ((first.getDay() + 6) % 7));
    return Array.from({ length: 42 }, (_, i) => { const d = new Date(start); d.setDate(start.getDate() + i); return d; });
  }, [anchor]);
  const range = useMemo(() => (view === 'month'
    ? [iso(grid[0]), iso(grid[41])]
    : [today(), iso(new Date(new Date(`${today()}T00:00:00`).setMonth(new Date().getMonth() + 12)))]), [grid, view]);

  const load = useCallback(async () => {
    try {
      setEvents(await rpc<Event[]>('revenue', 'contract_calendar', { p_from: range[0], p_to: range[1] }));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, [range[0], range[1]]);
  useEffect(() => { load(); }, [load]);

  const move = (by: number) => setAnchor((a) => { const d = new Date(a); d.setMonth(d.getMonth() + by); return d; });
  const head = (
    <div className="page-head">
      <div>
        <h1>Renewals calendar</h1>
        <p className="muted">Notice deadlines, renewals, end dates and obligations for every contract that is active or about to be signed.</p>
      </div>
    </div>
  );

  return (
    <div className="stack">
      <DocsNav />
      {head}
      <div className="report-filters">
        <div className="tabs" role="tablist">
          <button role="tab" aria-selected={view === 'month'} className={view === 'month' ? 'active' : ''} onClick={() => setView('month')}>Month</button>
          <button role="tab" aria-selected={view === 'list'} className={view === 'list' ? 'active' : ''} onClick={() => setView('list')}>Next 12 months</button>
        </div>
        {view === 'month' && (
          <div className={r.row}>
            <button className="small" onClick={() => move(-1)} aria-label="Previous month">Previous</button>
            <strong>{anchor.toLocaleDateString(undefined, { month: 'long', year: 'numeric' })}</strong>
            <button className="small" onClick={() => move(1)} aria-label="Next month">Next</button>
            <button className="small ghost" onClick={() => { const d = new Date(`${today()}T00:00:00`); d.setDate(1); setAnchor(d); }}>This month</button>
          </div>
        )}
        <div className={r.legend}>
          <span><i style={{ background: 'var(--warn-soft)' }} />Notice deadline</span>
          <span><i style={{ background: 'var(--good-soft)' }} />Renews</span>
          <span><i style={{ background: 'var(--danger-soft)' }} />Ends</span>
          <span><i style={{ background: 'var(--accent-soft)' }} />Obligation</span>
        </div>
      </div>

      {error && !events ? <div className="card"><EmptyState icon="error" title="The calendar didn’t load" line={error} action={{ label: 'Try again', onClick: load }} /></div>
        : !events ? <SkeletonTable rows={6} columns={7} />
        : view === 'month' ? (
          <div className="card">
            <div className={r.calendar}>
              {['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].map((d) => <div key={d} className={r.dow}>{d}</div>)}
              {grid.map((d) => {
                const key = iso(d);
                const todays = events.filter((e) => e.on_date === key);
                return (
                  <div key={key} className={`${r.cell} ${d.getMonth() !== anchor.getMonth() ? r.out : ''} ${key === today() ? r.today : ''}`}>
                    <span className={r.num}>{d.getDate()}</span>
                    {todays.map((e, i) => (
                      <Link key={i} href={`/saas/docs/contracts/${e.contract_id}`} className={`${r.event} ${r[e.kind]}`} title={`${KIND[e.kind]}: ${e.title} with ${e.counterparty}`}>
                        {KIND[e.kind]}: {e.kind === 'obligation' ? e.title : e.counterparty}
                      </Link>
                    ))}
                  </div>
                );
              })}
            </div>
          </div>
        ) : events.length === 0 ? (
          <div className="card"><EmptyState compact tone="done" icon="check" title="Nothing coming up" line="No notice deadlines, renewals or obligations in the next 12 months." /></div>
        ) : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Date</th><th>What</th><th>Contract</th><th>With</th><th className="num">Value</th></tr></thead>
              <tbody>
                {events.map((e, i) => (
                  <tr key={i} onClick={(ev) => { if (!(ev.target as HTMLElement).closest('a,button')) setOpenEvent(e); }}
                    onKeyDown={(ev) => { if (ev.target === ev.currentTarget && (ev.key === 'Enter' || ev.key === ' ')) { ev.preventDefault(); setOpenEvent(e); } }}
                    tabIndex={0} aria-label={`${KIND[e.kind]} ${day(e.on_date)}, ${contractLabel(e.number)}`} style={{ cursor: 'pointer' }}>
                    <td>{day(e.on_date)}<div className="muted small">{inDays(e.on_date)}</div></td>
                    <td><span className={`badge ${e.kind === 'notice' ? 'pending' : e.kind === 'expiry' ? 'overdue' : e.kind === 'renewal' ? 'active' : 'new'}`}>{KIND[e.kind]}</span><div className="small">{e.kind === 'obligation' ? `${e.label}: ${e.title}` : e.label}</div></td>
                    <td><Link href={`/saas/docs/contracts/${e.contract_id}`}>{contractLabel(e.number)}</Link>{e.kind !== 'obligation' && <div className="muted small">{e.title}</div>}</td>
                    <td>{e.counterparty}</td>
                    <td className="num">{e.value === null ? '-' : cur(e.value, e.currency || 'USD')}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      <Drawer open={!!openEvent} title={openEvent ? `${KIND[openEvent.kind]}: ${day(openEvent.on_date)}` : ''} subtitle={openEvent ? `${contractLabel(openEvent.number)} · ${openEvent.title}` : undefined} onClose={() => setOpenEvent(null)}>
        {openEvent && (
          <div className="stack">
            <dl className="stack" style={{ margin: 0 }}>
              <div><dt className="muted small">When</dt><dd style={{ margin: 0 }}>{day(openEvent.on_date)} ({inDays(openEvent.on_date)})</dd></div>
              <div><dt className="muted small">What</dt><dd style={{ margin: 0 }}>{openEvent.label}</dd></div>
              <div><dt className="muted small">With</dt><dd style={{ margin: 0 }}>{openEvent.counterparty}</dd></div>
              <div><dt className="muted small">Value</dt><dd style={{ margin: 0 }}>{openEvent.value === null ? '-' : cur(openEvent.value, openEvent.currency || 'USD')}</dd></div>
              <div><dt className="muted small">Renews on its own</dt><dd style={{ margin: 0 }}>{openEvent.auto_renew ? 'Yes' : 'No'}</dd></div>
            </dl>
            <div className="row-actions"><Link className="button small primary" href={`/saas/docs/contracts/${openEvent.contract_id}`}>Open contract</Link></div>
          </div>
        )}
      </Drawer>
    </div>
  );
}
