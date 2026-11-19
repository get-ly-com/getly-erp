import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { CAMPAIGN_STATUS, Stats, dateTimeText, pct, pctText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

export default function Campaigns() {
  return <AppShell><CampaignsApp /></AppShell>;
}

type Row = { id: string; name: string; subject: string | null; status: string; scheduled_at: string | null; sent_at: string | null; started_at: string | null; updated_at: string; problem: string | null; stats: Stats };
type Data = {
  email_connected: boolean; is_demo: boolean; address_set: boolean; daily_limit: number; suppressed: number;
  last_30: { sent: number; opened: number; clicked: number }; campaigns: Row[];
};

function Rate({ part, whole, good }: { part: number; whole: number; good?: boolean }) {
  return (
    <div className={m.rate}>
      <span>{pctText(part, whole)} <span className="muted small">{part}</span></span>
      <div className={`${m.bar} ${good ? m.good : ''}`}><i style={{ width: `${Math.min(100, pct(part, whole))}%` }} /></div>
    </div>
  );
}

function CampaignsApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const [tab, setTab] = useState('all');
  const [open, setOpen] = useState<Row | null>(null);

  const load = useCallback(async () => {
    try {
      setData(await rpc<Data>('marketing', 'overview'));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const create = () => run(async () => {
    try {
      const id = await rpc<string>('marketing', 'save_campaign', {
        p_id: null,
        p_data: {
          name: 'New campaign',
          blocks: [
            { type: 'heading', text: 'A headline people want to read' },
            { type: 'text', text: 'Hi {{first_name}},\n\nSay the one thing you want them to know.' }
          ],
          audience: { source: 'all' }
        }
      });
      router.push(`/saas/marketing/campaign/${id}`);
    } catch (err: any) { toast.error('Couldn’t start a campaign', { detail: err.message }); }
  });

  const head = (
    <PageHead title="Email campaigns" line="Send an email to the people in your CRM, see who opened and clicked, and which campaigns brought in sales.">
      {canEdit && <button className="primary" onClick={create} disabled={busy}>New campaign</button>}
    </PageHead>
  );

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="Campaigns didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><MarketingNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={4} columns={6} /></div>;

  const l = data.last_30;
  const TABS: [string, string][] = [['all', 'All'], ['draft', 'Drafts'], ['scheduled', 'Scheduled'], ['sent', 'Sent']];
  const countOf = (k: string) => k === 'all' ? data.campaigns.length : data.campaigns.filter((c) => (k === 'sent' ? ['sent', 'sending'].includes(c.status) : c.status === k)).length;
  const shown = tab === 'all' ? data.campaigns : data.campaigns.filter((c) => (tab === 'sent' ? ['sent', 'sending'].includes(c.status) : c.status === tab));
  return (
    <div className="stack">
      <MarketingNav />
      {head}

      {data.is_demo && <p className="notice">This is the demo account, so campaigns are never actually emailed. You can build, preview and look at results as you would for your own company.</p>}
      {!data.is_demo && (!data.email_connected || !data.address_set) && (
        <p className="notice">
          {!data.email_connected ? 'Email sending isn’t connected for this workspace yet. ' : ''}
          {!data.address_set ? 'Add your company’s postal address before sending; the law requires it in marketing emails. ' : ''}
          <Link href="/saas/marketing/settings">Open settings</Link>
        </p>
      )}

      <div className="stats">
        <div className="card"><div className="stat-label">Sent, last 30 days</div><div className="stat-value">{l.sent}</div><span className="muted">Up to {data.daily_limit} a day</span></div>
        <div className="card"><div className="stat-label">Opened</div><div className="stat-value">{pctText(l.opened, l.sent)}</div><span className="muted">{l.opened} people</span></div>
        <div className="card"><div className="stat-label">Clicked</div><div className="stat-value">{pctText(l.clicked, l.sent)}</div><span className="muted">{l.clicked} people</span></div>
        <Link href="/saas/marketing/audience" className="card stat-link"><div className="stat-label">Unsubscribed or bounced</div><div className="stat-value">{data.suppressed}</div><span className="muted">Never emailed again</span></Link>
      </div>

      {data.campaigns.length === 0 ? (
        <div className="card">
          <EmptyState icon="social" title="No campaigns yet" line="Write an email, choose who gets it from your contacts and leads, and send or schedule it."
            action={canEdit ? { label: 'New campaign', onClick: create } : undefined} />
        </div>
      ) : (
        <>
        <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'campaign' : 'campaigns'} shown</p>
        <div className="tabs" role="tablist" aria-label="Filter campaigns by status">
          {TABS.map(([k, label]) => (
            <button key={k} role="tab" aria-selected={tab === k} className={tab === k ? 'active' : ''} onClick={() => setTab(k)}>
              {label} <span className="count-pill">{countOf(k)}</span>
            </button>
          ))}
        </div>
        <p className="sr-only" aria-live="polite">{shown.length} campaigns shown</p>
        {shown.length === 0 ? (
          <div className="card"><EmptyState compact icon="social" title="Nothing here" line="No campaigns have this status. Pick another tab or start a new campaign." /></div>
        ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Campaign</th><th>Status</th><th>When</th><th className="num">People</th><th>Opened</th><th>Clicked</th></tr></thead>
            <tbody>
              {shown.map((c) => {
                const st = CAMPAIGN_STATUS[c.status] || CAMPAIGN_STATUS.draft;
                const sent = c.stats.sent;
                return (
                  <tr key={c.id} onClick={() => setOpen(c)} style={{ cursor: 'pointer' }}>
                    <td className="wrap"><button type="button" className="link" onClick={(e) => { e.stopPropagation(); setOpen(c); }}><strong>{c.name}</strong></button><div className="muted small">{c.subject || 'No subject yet'}</div>
                      {c.problem && <div className="small" style={{ color: 'var(--warn)' }}>{c.problem}</div>}</td>
                    <td><span className={`badge ${st.badge}`}>{st.label}</span></td>
                    <td>{c.status === 'scheduled' ? dateTimeText(c.scheduled_at) : c.sent_at || c.started_at ? dateTimeText(c.sent_at || c.started_at) : <span className="muted">Edited {dateTimeText(c.updated_at)}</span>}</td>
                    <td className="num">{c.stats.recipients || '-'}</td>
                    <td>{sent ? <Rate part={c.stats.opened} whole={sent} /> : <span className="muted">-</span>}</td>
                    <td>{sent ? <Rate part={c.stats.clicked} whole={sent} good /> : <span className="muted">-</span>}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
        )}
        </>
      )}

      <Drawer open={!!open} title={open?.name} subtitle={open?.subject || 'No subject yet'} onClose={() => setOpen(null)}
        footer={open && <Link className="button primary" href={`/saas/marketing/campaign/${open.id}`}>Open campaign</Link>}>
        {open && (() => {
          const st = CAMPAIGN_STATUS[open.status] || CAMPAIGN_STATUS.draft;
          const s = open.stats;
          return (
            <div className="stack">
              <div><span className={`badge ${st.badge}`}>{st.label}</span></div>
              {open.problem && <p className="notice">{open.problem}</p>}
              <div className="stats">
                <div className="card"><div className="stat-label">People</div><div className="stat-value">{s.recipients || 0}</div></div>
                <div className="card"><div className="stat-label">Opened</div><div className="stat-value">{s.sent ? pctText(s.opened, s.sent) : '-'}</div></div>
                <div className="card"><div className="stat-label">Clicked</div><div className="stat-value">{s.sent ? pctText(s.clicked, s.sent) : '-'}</div></div>
              </div>
              <p className="muted small">
                {open.status === 'scheduled' ? `Scheduled for ${dateTimeText(open.scheduled_at)}` : open.sent_at || open.started_at ? `Sent ${dateTimeText(open.sent_at || open.started_at)}` : `Edited ${dateTimeText(open.updated_at)}`}
              </p>
            </div>
          );
        })()}
      </Drawer>
    </div>
  );
}
