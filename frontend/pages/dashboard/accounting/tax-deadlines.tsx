import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import LawRadar from '@/components/LawRadar';
import TaxSetAsideJar from '@/components/TaxSetAsideJar';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

// Never-Fined Shield (migration 5310): every tax return due, from the country pack cycle, kept 4 ahead each day,
// ticked off when the return is filed. Reminders come from the key-dates alerts (14 days before, on the day, late).

export default function TaxDeadlines() {
  return <AppShell><TaxDeadlinesApp /></AppShell>;
}

type Item = { id: string; title: string; due_on: string; days_left: number; done_on: string | null; status: 'done' | 'late' | 'urgent' | 'soon' | 'ok' };
type Country = { code: string; name: string; is_home: boolean; tax_name: string | null; every: string | null; due_days: number | null; has_cycle: boolean };
type Shield = { can_edit: boolean; countries: Country[]; items: Item[]; filed_recent: number };

const LABEL: Record<Item['status'], string> = { late: 'Late', urgent: 'This week', soon: 'Within 2 weeks', ok: 'Coming up', done: 'Filed' };
const BADGE: Record<Item['status'], string> = { late: 'failed', urgent: 'failed', soon: 'pending', ok: 'draft', done: 'paid' };

function TaxDeadlinesApp() {
  const [d, setD] = useState<Shield | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  const load = useCallback(async () => {
    try { setD(await rpc<Shield>('core', 'tax_shield')); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = <PageHead title="Tax deadlines" line="Every tax return you owe, from your country's filing cycle. New deadlines are added each day, and each one is ticked off when you file its return here." />;
  if (error) return <div className="stack"><AccountingNav />{head}<ErrorNotice title="Tax deadlines didn’t load" message={error} onRetry={load} /></div>;
  if (!d) return <div className="stack"><AccountingNav />{head}<SkeletonTable rows={5} columns={4} /></div>;

  const addNow = async () => {
    setBusy(true);
    try {
      const n = await rpc<number>('core', 'add_tax_dates', { p_count: 4 });
      toast.success(n ? `${n} deadline${n === 1 ? '' : 's'} added` : 'Already up to date');
      await load();
    } catch (err: any) { toast.error('Could not add deadlines', { detail: err.message }); }
    finally { setBusy(false); }
  };

  const open = d.items.filter((i) => i.status !== 'done');
  const late = open.filter((i) => i.status === 'late').length;
  const urgent = open.filter((i) => i.status === 'urgent').length;
  const noCycle = d.countries.filter((c) => !c.has_cycle);

  return (
    <div className="stack">
      <AccountingNav />
      {head}

      <TaxSetAsideJar />

      {(late > 0 || urgent > 0) && (
        <div className="card" role="alert" style={{ borderColor: 'var(--danger, #b42318)' }}>
          <strong>{late > 0 ? `${late} return${late === 1 ? ' is' : 's are'} late` : `${urgent} return${urgent === 1 ? '' : 's'} due this week`}</strong>
          <p className="muted" style={{ margin: 0 }}>Prepare it now on <Link href="/dashboard/accounting/tax-returns">Tax returns</Link>. Filing it there ticks it off here.</p>
        </div>
      )}

      {d.countries.length === 0 && (
        <p className="notice">No country is set for your company, so we can’t work out your deadlines. <Link href="/dashboard/countries">Choose your country</Link>.</p>
      )}
      {noCycle.length > 0 && (
        <p className="notice">We don’t have a filing cycle for {noCycle.map((c) => c.name).join(', ')} yet. Add those deadlines by hand in <Link href="/dashboard/governance/dates">Key dates</Link>.</p>
      )}

      <section className="card">
        <div className="row" style={{ justifyContent: 'space-between' }}>
          <strong>Your returns</strong>
          {d.can_edit && <button type="button" className="ghost small" disabled={busy} onClick={addNow}>{busy ? 'Checking…' : 'Check for new deadlines'}</button>}
        </div>
        {d.items.length === 0 ? (
          <EmptyState icon="calendar" title="No tax deadlines yet" line="They are added each morning from your country pack." />
        ) : (
          <div className="table-wrap"><table>
            <thead><tr><th>Return</th><th>Due</th><th>When</th><th>Status</th></tr></thead>
            <tbody>{d.items.map((i) => (
              <tr key={i.id}>
                <td>{i.title}</td>
                <td>{formatDate(i.due_on)}</td>
                <td>{i.status === 'done' ? `Filed ${formatDate(i.done_on!)}` : i.days_left < 0 ? `${-i.days_left} days late` : i.days_left === 0 ? 'Today' : `In ${i.days_left} days`}</td>
                <td><span className={`badge ${BADGE[i.status]}`}>{LABEL[i.status]}</span></td>
              </tr>))}</tbody>
          </table></div>
        )}
      </section>

      <section className="card">
        <strong>Your filing cycle</strong>
        <ul>{d.countries.map((c) => (
          <li key={c.code}>{c.name}{c.is_home ? ' (home)' : ''}: {c.has_cycle ? `${c.tax_name || 'Tax'} return every ${String(c.every).replace('_', ' ')}, due ${c.due_days} days after the period ends` : 'no cycle on file'}</li>
        ))}</ul>
        <p className="muted" style={{ margin: 0 }}>Your tax office may have given you a different frequency. If so, change the dates in <Link href="/dashboard/governance/dates">Key dates</Link>.</p>
      </section>

      <LawRadar />
    </div>
  );
}
