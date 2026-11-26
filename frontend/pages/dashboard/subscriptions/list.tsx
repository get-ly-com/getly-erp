import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { SkeletonTable } from '@/components/Skeleton';
import { RUNNING, RunBillingForm, SubscriptionForm, SubscriptionStatus, every } from '@/components/SubscriptionForms';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import s from '@/styles/subscriptions.module.css';
import Segmented from '@/components/ui/Segmented';

export default function SubscriptionList() {
  return <AppShell><ListApp /></AppShell>;
}

const addDaysIso = (n: number) => { const d = new Date(); d.setDate(d.getDate() + n); return d.toISOString().slice(0, 10); };

const FILTERS = [
  { key: 'running', label: 'Running' },
  { key: 'trial', label: 'Trials' },
  { key: 'past_due', label: 'Past due' },
  { key: 'paused', label: 'Paused' },
  { key: 'ended', label: 'Ended' },
  { key: 'all', label: 'All' }
];

function ListApp() {
  const router = useRouter();
  const canEdit = useAccount()?.canEdit;
  const [subs, setSubs] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [billing, setBilling] = useState(false);
  const [show, setShow] = useState('running');
  const [search, setSearch] = useState('');
  const [peek, setPeek] = useState<any>(null);

  const load = async () => {
    try {
      setSubs(await rpc<any[]>('billing', 'list_subscriptions'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const counts = useMemo(() => {
    const out: Record<string, number> = { all: (subs || []).length };
    for (const row of subs || []) {
      if (RUNNING.includes(row.status)) out.running = (out.running || 0) + 1;
      if (['cancelled', 'expired'].includes(row.status)) out.ended = (out.ended || 0) + 1;
      out[row.status] = (out[row.status] || 0) + 1;
    }
    return out;
  }, [subs]);

  const shown = useMemo(() => {
    const words = search.trim().toLowerCase();
    return (subs || [])
      .filter((row) => {
        if (show === 'running') return RUNNING.includes(row.status);
        if (show === 'ended') return ['cancelled', 'expired'].includes(row.status);
        if (show === 'all') return true;
        return row.status === show;
      })
      .filter((row) => !words || `${row.number} ${row.customer_name} ${row.customer_email || ''} ${(row.lines || []).map((line: any) => line.name).join(' ')}`.toLowerCase().includes(words));
  }, [subs, show, search]);

  const due = (subs || []).filter((row) => RUNNING.includes(row.status) && row.next_billing_date <= today()).length;
  const total = (subs || []).length;
  const mrr = (subs || []).filter((row) => RUNNING.includes(row.status)).reduce((sum, row) => sum + Number(row.mrr || 0), 0);

  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>Subscriptions</h1>
          <p className="muted">Every customer on a plan, what they pay and when they are billed next.</p>
        </div>
        {canEdit && (
          <div className={s.heroActions}>
            <button type="button" onClick={() => setBilling(true)}><Icon name="invoice" size={16} /> Bill due{due ? ` (${due})` : ''}</button>
            <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> New subscription</button>
          </div>
        )}
      </div>

      <ErrorNotice title="Could not load subscriptions" message={error} onRetry={load} />

      {subs && (() => {
        const week = addDaysIso(7);
        const trials = subs.filter((row) => row.status === 'trial' && row.trial_end && row.trial_end <= week);
        return (trials.length > 0 || (counts.past_due || 0) > 0) && (
          <div className={`card ${s.attention}`} role="note" aria-label="Needs attention">
            <strong>Needs attention</strong>
            <ul>
              {(counts.past_due || 0) > 0 && <li><b>{counts.past_due}</b> past due. Send a pay link before they churn. <button type="button" className="link" onClick={() => setShow('past_due')}>Show them</button></li>}
              {trials.length > 0 && <li><b>{trials.length}</b> {trials.length === 1 ? 'trial ends' : 'trials end'} within 7 days. A check-in now lifts conversion. <button type="button" className="link" onClick={() => setShow('trial')}>Show trials</button></li>}
            </ul>
          </div>
        );
      })()}

      {subs && total > 0 && (
        <div className="stats">
          <div className="card"><div className="stat-label">MRR from running</div><div className="stat-value">{money(mrr)}</div></div>
          <div className="card"><div className="stat-label">Running</div><div className="stat-value">{counts.running || 0}</div></div>
          <button type="button" className={`card stat-link ${s.tileButton}`} onClick={() => setShow('past_due')}><div className="stat-label">Past due</div><div className="stat-value">{counts.past_due || 0}</div></button>
          <div className="card"><div className="stat-label">Due to bill now</div><div className="stat-value">{due}</div></div>
        </div>
      )}

      <div className={s.toolbar}>
        <input type="search" aria-label="Search subscriptions" placeholder="Search by customer, number or plan" value={search} onChange={(e) => setSearch(e.target.value)} style={{ minHeight: 44 }} />
        <Segmented label="Filter by status" size="sm" value={show} onChange={setShow}
          options={FILTERS.map((item) => ({ value: item.key, label: `${item.label} ${counts[item.key] || 0}` }))} />
        {subs && <span className={s.toolbarEnd} aria-live="polite">{shown.length} of {total}</span>}
      </div>

      {!subs ? (error ? null : <SkeletonTable rows={5} columns={6} />) : total === 0 ? (
        <div className="card">
          <EmptyState icon="money" title="No subscriptions yet" line="Subscribe a customer to a plan and they are billed on schedule, with trials, pauses and cancellations handled for you."
            action={canEdit ? { label: 'New subscription', onClick: () => setAdding(true) } : undefined}
            secondary={{ label: 'See plans', href: '/dashboard/subscriptions/plans' }} />
        </div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another word or show all subscriptions." action={{ label: 'Show all', onClick: () => { setShow('all'); setSearch(''); } }} /></div>
      ) : (
        <div className="card table-wrap">
          <table className={s.collapse}>
            <thead>
              <tr><th>Customer</th><th className={s.lo}>Plans</th><th>Status</th><th className={`num ${s.lo}`}>Each period</th><th className="num">MRR</th><th>Next bill</th></tr>
            </thead>
            <tbody>
              {shown.map((row) => {
                const isDue = RUNNING.includes(row.status) && row.next_billing_date <= today();
                return (
                  <tr key={row.id} onClick={(e) => { if (!(e.target as HTMLElement).closest('a')) setPeek(row); }} style={{ cursor: 'pointer' }}>
                    <td className="wrap">
                      <div className={s.name}>
                        <Link href={`/dashboard/subscriptions/${row.id}`}>{row.customer_name}</Link>
                        <span className={s.sub}>{row.number} · since {formatDate(row.start_date)}</span>
                      </div>
                    </td>
                    <td className={`wrap ${s.lo}`}>
                      {(row.lines || []).map((line: any) => <div key={line.id}>{line.quantity > 1 ? `${line.quantity} × ` : ''}{line.name}</div>)}
                    </td>
                    <td><SubscriptionStatus sub={row} /></td>
                    <td className={`num ${s.lo}`}>{money(row.period_amount, row.currency)}<div className={s.sub}>per {every(row.interval_unit, row.interval_count)}</div></td>
                    <td className="num">{Number(row.mrr) ? money(row.mrr) : <span className="muted">—</span>}</td>
                    <td>
                      {['cancelled', 'expired'].includes(row.status) ? <span className="muted">Ended {formatDate(row.ended_at)}</span>
                        : row.status === 'paused' ? <span className="muted">On hold</span>
                          : <span className={isDue ? s.due : ''}>{isDue ? 'Due now' : formatDate(row.next_billing_date)}</span>}
                      {row.status === 'trial' && row.trial_end && <div className={s.sub}>Trial ends {formatDate(row.trial_end)}</div>}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      <Drawer open={!!peek} title={peek?.customer_name} subtitle={peek ? `${peek.number} · since ${formatDate(peek.start_date)}` : ''} onClose={() => setPeek(null)}
        footer={peek ? <Link className="button primary" href={`/dashboard/subscriptions/${peek.id}`}>Open subscription</Link> : null}>
        {peek && (
          <div className="stack">
            <div><SubscriptionStatus sub={peek} /></div>
            <dl className={s.peek}>
              <dt>Each period</dt><dd className="num">{money(peek.period_amount, peek.currency)} per {every(peek.interval_unit, peek.interval_count)}</dd>
              <dt>MRR</dt><dd className="num">{Number(peek.mrr) ? money(peek.mrr) : '—'}</dd>
              <dt>Next bill</dt><dd>{['cancelled', 'expired'].includes(peek.status) ? `Ended ${formatDate(peek.ended_at)}` : peek.status === 'paused' ? 'On hold' : formatDate(peek.next_billing_date)}</dd>
              {peek.trial_end && <><dt>Trial ends</dt><dd>{formatDate(peek.trial_end)}</dd></>}
              {peek.customer_email && <><dt>Email</dt><dd>{peek.customer_email}</dd></>}
            </dl>
            <div>
              <div className="stat-label">Plans</div>
              {(peek.lines || []).map((line: any) => <div key={line.id}>{line.quantity > 1 ? `${line.quantity} × ` : ''}{line.name}</div>)}
            </div>
          </div>
        )}
      </Drawer>

      {adding && <SubscriptionForm onClose={() => setAdding(false)} onSaved={(id) => router.push(`/dashboard/subscriptions/${id}`)} />}
      {billing && <RunBillingForm due={due} onClose={() => setBilling(false)} onSaved={load} />}
    </div>
  );
}
