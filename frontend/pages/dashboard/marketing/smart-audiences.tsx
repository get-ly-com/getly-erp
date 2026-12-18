import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

// Smart audiences (8612). Ready-made audiences worked out by plain rules from each customer's own buying history
// (no AI). Each one is kept as a "Smart: ..." marketing list, refreshed every day, that campaigns can pick.

export default function SmartAudiencesPage() {
  return <AppShell><SmartAudiencesApp /></AppShell>;
}

type Person = { name: string | null; email: string | null; phone: string | null; reason: string };
type Audience = { key: string; name: string; list_id: string | null; count: number; with_email: number; with_phone: number; sample: Person[] };
type Overview = { enabled: boolean; refreshed_at: string | null; last_error: string | null; audiences: Audience[]; can_manage: boolean };

const ABOUT: Record<string, string> = {
  likely_again: 'Bought 2 or more times and are due about now, going by their own usual gap between orders.',
  drifting: 'Now 1.5 times past their usual gap (and at least 14 days). Spent with you before.',
  big_quiet: 'Your top 20% by spend who have gone quiet for longer than usual.',
  new_once: 'Bought once in the last 90 days. A nudge for the second order.',
  engaged_never: 'Opened or clicked emails, visited or filled a form in the last 90 days, but never bought.'
};

const when = (iso: string | null) => (iso ? new Date(iso).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : 'Never');

function SmartAudiencesApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<Audience | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('marketing', 'smart_audiences_overview', {})); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const toggle = async (enabled: boolean) => {
    if (!enabled && !(await confirmDialog('Turn Smart audiences off? The Smart lists stay as they are but stop updating.', { confirmLabel: 'Turn off' }))) return;
    run(async () => {
      try {
        const n = await rpc<number>('marketing', 'smart_audiences_save', { p_enabled: enabled });
        toast.success(enabled ? `Smart audiences on: ${n} people sorted` : 'Smart audiences off');
        await load();
      } catch (err: any) { toast.error('Couldn’t save', { detail: err.message }); }
    });
  };

  const refresh = () => run(async () => {
    try {
      const n = await rpc<number>('marketing', 'smart_audiences_refresh_now', {});
      toast.success(`Refreshed: ${n} people sorted`);
      await load();
    } catch (err: any) { toast.error('Couldn’t refresh', { detail: err.message }); }
  });

  const head = (
    <PageHead title="Smart audiences" line="Ready-made groups worked out from what people bought and when. Plain rules, no AI. Each one becomes a list you can send to.">
      {data?.can_manage && data.enabled && <button disabled={busy} aria-busy={busy || undefined} onClick={refresh}>{busy ? 'Working…' : 'Refresh now'}</button>}
    </PageHead>
  );

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="Smart audiences didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonStats count={3} /><SkeletonTable rows={5} columns={4} /></div>;

  const total = data.audiences.reduce((s, a) => s + a.count, 0);

  return (
    <div className="stack">
      <MarketingNav />
      {head}

      <section className="card">
        <label className={`check ${m.check}`}>
          <input type="checkbox" checked={data.enabled} disabled={!data.can_manage || busy} onChange={(e) => toggle(e.target.checked)} /> Keep Smart audiences up to date every day
        </label>
        <p className="muted small">
          {data.can_manage ? 'Off until you turn it on. When on, five lists named “Smart: …” are rebuilt every morning. Edits to those lists are replaced.' : 'Only owners and admins can change this.'}
        </p>
        {data.last_error && <p className="small" role="alert">Last refresh failed: {data.last_error}</p>}
      </section>

      {!data.enabled && total === 0 ? (
        <EmptyState icon="users" title="Smart audiences are off" line="Turn them on to see who is likely to buy again, who is drifting away and more, with the reason for each person." />
      ) : (
        <>
          <div className="stats">
            <Stat label="People sorted" value={total.toLocaleString()} note="One person can be in more than one audience" />
            <Stat label="Last refresh" value={when(data.refreshed_at)} />
            <Stat label="Status" value={data.enabled ? 'On' : 'Off'} tone={data.enabled ? 'good' : 'warn'} note={data.enabled ? 'Refreshed daily' : 'Lists are not updating'} />
          </div>

          <section className="card">
            <h3 className={m.title}>Audiences</h3>
            <div className="table-wrap"><table>
              <caption className="sr-only">Smart audiences with how many people are in each</caption>
              <thead><tr><th scope="col">Audience</th><th scope="col" className="num">People</th><th scope="col" className={`num ${m.hideSm}`}>With email</th>
                <th scope="col" className={`num ${m.hideSm}`}>With phone</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{data.audiences.map((a) => (
                <tr key={a.key}>
                  <td className="wrap"><strong>{a.name}</strong><div className="muted small">{ABOUT[a.key]}</div></td>
                  <td className="num">{a.count.toLocaleString()}</td>
                  <td className={`num ${m.hideSm}`}>{a.with_email.toLocaleString()}</td>
                  <td className={`num ${m.hideSm}`}>{a.with_phone.toLocaleString()}</td>
                  <td className="actions">
                    <button className="ghost small" disabled={!a.count} onClick={() => setOpen(a)}>See people</button>
                    {a.list_id && a.count > 0 && <Link className="button ghost small" href={`/dashboard/marketing/whatsapp?list=${a.list_id}`}>Use in a campaign</Link>}
                  </td>
                </tr>
              ))}</tbody>
            </table></div>
            <p className="muted small">Each audience is the list “Smart: {'<name>'}”. Pick it as the audience of a <Link href="/dashboard/marketing/whatsapp">WhatsApp campaign</Link> or an event follow-up. Unsubscribes and opt-outs are still checked when the campaign goes out.</p>
          </section>
        </>
      )}

      {open && (
        <Modal title={open.name} onClose={() => setOpen(null)}>
          <p className="muted small">{ABOUT[open.key]} Showing the top {open.sample.length} of {open.count.toLocaleString()}.</p>
          <ul className={m.attention}>
            {open.sample.map((p, i) => (
              <li key={`${p.email || p.phone || i}`}>
                <span><strong>{p.name || p.email || p.phone || 'Unnamed'}</strong>
                  <span className="muted small"> {[p.email, p.phone].filter(Boolean).join(' · ')}</span>
                  <div className="small">{p.reason}</div></span>
              </li>
            ))}
          </ul>
          <div className="form-actions">
            <button type="button" className="ghost" onClick={() => setOpen(null)}>Close</button>
            {open.list_id && <Link className="button" href={`/dashboard/marketing/whatsapp?list=${open.list_id}`}>Use in a campaign</Link>}
          </div>
        </Modal>
      )}
    </div>
  );
}
