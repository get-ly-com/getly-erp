import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { SkeletonTable } from '@/components/Skeleton';
import { RUNNING, RunBillingForm, SubscriptionForm, SubscriptionStatus, every } from '@/components/SubscriptionForms';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import s from '@/styles/subscriptions.module.css';

export default function SubscriptionList() {
  return <AppShell><ListApp /></AppShell>;
}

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

      {error && <p className="error">{error}</p>}

      <div className={s.toolbar}>
        <input type="search" aria-label="Search subscriptions" placeholder="Search by customer, number or plan" value={search} onChange={(e) => setSearch(e.target.value)} />
        <div className={s.segmented} role="group" aria-label="Show">
          {FILTERS.map((item) => (
            <button key={item.key} type="button" aria-pressed={show === item.key} onClick={() => setShow(item.key)}>
              {item.label}{counts[item.key] ? <span className="muted">{counts[item.key]}</span> : null}
            </button>
          ))}
        </div>
        {subs && <span className={s.toolbarEnd}>{shown.length} of {total}</span>}
      </div>

      {!subs ? (error ? null : <SkeletonTable rows={5} columns={6} />) : total === 0 ? (
        <div className="card">
          <EmptyState icon="money" title="No subscriptions yet" line="Subscribe a customer to a plan and they are billed on schedule, with trials, pauses and cancellations handled for you."
            action={canEdit ? { label: 'New subscription', onClick: () => setAdding(true) } : undefined}
            secondary={{ label: 'See plans', href: '/saas/subscriptions/plans' }} />
        </div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another word or show all subscriptions." action={{ label: 'Show all', onClick: () => { setShow('all'); setSearch(''); } }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr><th>Customer</th><th>Plans</th><th>Status</th><th className="num">Each period</th><th className="num">MRR</th><th>Next bill</th></tr>
            </thead>
            <tbody>
              {shown.map((row) => {
                const isDue = RUNNING.includes(row.status) && row.next_billing_date <= today();
                return (
                  <tr key={row.id} onClick={(e) => { if (!(e.target as HTMLElement).closest('a')) router.push(`/saas/subscriptions/${row.id}`); }} style={{ cursor: 'pointer' }}>
                    <td className="wrap">
                      <div className={s.name}>
                        <Link href={`/saas/subscriptions/${row.id}`}>{row.customer_name}</Link>
                        <span className={s.sub}>{row.number} · since {formatDate(row.start_date)}</span>
                      </div>
                    </td>
                    <td className="wrap">
                      {(row.lines || []).map((line: any) => <div key={line.id}>{line.quantity > 1 ? `${line.quantity} × ` : ''}{line.name}</div>)}
                    </td>
                    <td><SubscriptionStatus sub={row} /></td>
                    <td className="num">{money(row.period_amount, row.currency)}<div className={s.sub}>per {every(row.interval_unit, row.interval_count)}</div></td>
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

      {adding && <SubscriptionForm onClose={() => setAdding(false)} onSaved={(id) => router.push(`/saas/subscriptions/${id}`)} />}
      {billing && <RunBillingForm due={due} onClose={() => setBilling(false)} onSaved={load} />}
    </div>
  );
}
