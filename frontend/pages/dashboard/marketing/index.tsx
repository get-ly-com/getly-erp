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
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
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
      <span>{pctText(part, whole)} <span className="muted small">{part.toLocaleString()}</span></span>
      <div className={`${m.bar} ${good ? m.good : ''}`} aria-hidden="true"><i style={{ width: `${Math.min(100, pct(part, whole))}%` }} /></div>
    </div>
  );
}

type Tab = 'all' | 'draft' | 'scheduled' | 'sent';
const TAB_KEYS: Tab[] = ['all', 'draft', 'scheduled', 'sent'];
const TAB_NAMES: Record<Tab, string> = { all: 'All', draft: 'Drafts', scheduled: 'Scheduled', sent: 'Sent' };
const inTab = (c: Row, t: Tab) => t === 'all' || (t === 'sent' ? ['sent', 'sending'].includes(c.status) : c.status === t);

function CampaignsApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const [open, setOpen] = useState<Row | null>(null);
  const [q, setQ] = useState('');
  // The status filter lives in the URL (?status=draft) so a filtered list can be shared or bookmarked.
  const tab: Tab = TAB_KEYS.includes(router.query.status as Tab) ? (router.query.status as Tab) : 'all';
  const setTab = (t: Tab) => router.replace({ pathname: router.pathname, query: t === 'all' ? {} : { status: t } }, undefined, { shallow: true, scroll: false });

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
      router.push(`/dashboard/marketing/campaign/${id}`);
    } catch (err: any) { toast.error('Couldn’t start a campaign', { detail: err.message }); }
  });

  const head = (
    <PageHead title="Email campaigns" line="Send an email to the people in your CRM, see who opened and clicked, and which campaigns brought in sales.">
      {canEdit && <button className="primary" onClick={create} disabled={busy} aria-busy={busy || undefined}>{busy ? 'Starting…' : 'New campaign'}</button>}
    </PageHead>
  );

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="Campaigns didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={4} columns={6} /></div>;

  const l = data.last_30;
  const term = q.trim().toLowerCase();
  const matches = data.campaigns.filter((c) => !term || `${c.name} ${c.subject || ''}`.toLowerCase().includes(term));
  const shown = matches.filter((c) => inTab(c, tab));
  const filtered = tab !== 'all' || !!term;
  const clear = () => { setQ(''); setTab('all'); };
  // What needs a look next: campaigns with a problem first, then the next ones going out, then unsent drafts.
  const problems = data.campaigns.filter((c) => c.problem);
  const upcoming = data.campaigns.filter((c) => c.status === 'scheduled' && c.scheduled_at && !c.problem)
    .sort((a, b) => String(a.scheduled_at).localeCompare(String(b.scheduled_at))).slice(0, 3);
  const drafts = data.campaigns.filter((c) => c.status === 'draft').length;
  const openRate = pct(l.opened, l.sent);

  return (
    <div className="stack">
      <MarketingNav />
      {head}

      {data.is_demo && <p className="notice">This is the demo account, so campaigns are never actually emailed. You can build, preview and look at results as you would for your own company.</p>}
      {!data.is_demo && (!data.email_connected || !data.address_set) && (
        <p className="notice">
          {!data.email_connected ? 'Email sending isn’t connected for this workspace yet. ' : ''}
          {!data.address_set ? 'Add your company’s postal address before sending; the law requires it in marketing emails. ' : ''}
          <Link href="/dashboard/marketing/settings">Open settings</Link>
        </p>
      )}

      <div className="stats">
        <Stat label="Sent, last 30 days" value={l.sent.toLocaleString()} note={`Up to ${data.daily_limit.toLocaleString()} a day`} />
        <Stat label="Opened" value={pctText(l.opened, l.sent)} note={`${l.opened.toLocaleString()} people`}
          tone={l.sent ? (openRate >= 20 ? 'good' : openRate < 10 ? 'warn' : undefined) : undefined} />
        <Stat label="Clicked" value={pctText(l.clicked, l.sent)} note={`${l.clicked.toLocaleString()} people`} />
        <Stat label="Unsubscribed or bounced" value={data.suppressed.toLocaleString()} note="Never emailed again" href="/dashboard/marketing/audience" />
      </div>

      {(problems.length > 0 || upcoming.length > 0 || drafts > 0) && (
        <section className="card" aria-labelledby="mk-next">
          <h2 id="mk-next" className={m.title}>Needs your attention</h2>
          <ul className={m.attention}>
            {problems.map((c) => (
              <li key={c.id}>
                <span><span className="badge warn">Problem</span> <strong>{c.name}</strong>: {c.problem}</span>
                <Link className="button ghost" href={`/dashboard/marketing/campaign/${c.id}`}>Fix it<span className="sr-only">: {c.name}</span></Link>
              </li>
            ))}
            {upcoming.map((c) => (
              <li key={c.id}>
                <span><span className="badge">Next out</span> <strong>{c.name}</strong> goes {dateTimeText(c.scheduled_at)}</span>
                <Link className="button ghost" href={`/dashboard/marketing/campaign/${c.id}`}>Check it<span className="sr-only">: {c.name}</span></Link>
              </li>
            ))}
            {drafts > 0 && (
              <li>
                <span>{drafts} {drafts === 1 ? 'draft hasn’t' : 'drafts haven’t'} been sent yet</span>
                <button type="button" className="ghost" onClick={() => setTab('draft')}>Show drafts</button>
              </li>
            )}
          </ul>
        </section>
      )}

      {data.campaigns.length === 0 ? (
        <div className="card">
          <EmptyState icon="social" title="No campaigns yet" line="Write an email, choose who gets it from your contacts and leads, and send or schedule it."
            action={canEdit ? { label: 'New campaign', onClick: create } : undefined} />
        </div>
      ) : (
        <>
          <div className={m.toolbar}>
            <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search by name or subject" aria-label="Search campaigns" />
            <Segmented label="Filter campaigns by status" value={tab} onChange={setTab}
              options={TAB_KEYS.map((t) => ({ value: t, label: `${TAB_NAMES[t]} ${matches.filter((c) => inTab(c, t)).length}` }))} />
          </div>
          <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'campaign' : 'campaigns'} shown</p>
          {shown.length === 0 ? (
            <div className="card">
              <EmptyState compact icon="social" title="No campaigns match" line="Nothing fits this search and status."
                action={filtered ? { label: 'Clear filters', onClick: clear } : undefined} />
            </div>
          ) : (
            <div className="card table-wrap">
              <table>
                <caption className="sr-only">Email campaigns</caption>
                <thead>
                  <tr>
                    <th scope="col">Campaign</th><th scope="col">Status</th><th scope="col" className={m.hideSm}>When</th>
                    <th scope="col" className={`num ${m.hideSm}`}>People</th><th scope="col">Opened</th><th scope="col" className={m.hideSm}>Clicked</th>
                  </tr>
                </thead>
                <tbody>
                  {shown.map((c) => {
                    const st = CAMPAIGN_STATUS[c.status] || CAMPAIGN_STATUS.draft;
                    const sent = c.stats.sent;
                    return (
                      <tr key={c.id} onClick={() => setOpen(c)} className={m.rowLink}>
                        <td className="wrap">
                          <button type="button" className="link" onClick={(e) => { e.stopPropagation(); setOpen(c); }}><strong>{c.name}</strong></button>
                          <div className="muted small">{c.subject || 'No subject yet'}</div>
                          {c.problem && <div className="small" style={{ color: 'var(--warn)' }}><strong>Problem:</strong> {c.problem}</div>}
                        </td>
                        <td><span className={`badge ${st.badge}`}>{st.label}</span></td>
                        <td className={m.hideSm}>{c.status === 'scheduled' ? dateTimeText(c.scheduled_at) : c.sent_at || c.started_at ? dateTimeText(c.sent_at || c.started_at) : <span className="muted">Edited {dateTimeText(c.updated_at)}</span>}</td>
                        <td className={`num ${m.hideSm}`}>{c.stats.recipients ? c.stats.recipients.toLocaleString() : '-'}</td>
                        <td>{sent ? <Rate part={c.stats.opened} whole={sent} /> : <span className="muted">-</span>}</td>
                        <td className={m.hideSm}>{sent ? <Rate part={c.stats.clicked} whole={sent} good /> : <span className="muted">-</span>}</td>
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
        footer={open && <Link className="button primary" href={`/dashboard/marketing/campaign/${open.id}`}>Open campaign</Link>}>
        {open && (() => {
          const st = CAMPAIGN_STATUS[open.status] || CAMPAIGN_STATUS.draft;
          const s = open.stats;
          return (
            <div className="stack">
              <div><span className={`badge ${st.badge}`}>{st.label}</span></div>
              {open.problem && <p className="notice">{open.problem}</p>}
              <div className="stats">
                <Stat label="People" value={(s.recipients || 0).toLocaleString()} />
                <Stat label="Opened" value={s.sent ? pctText(s.opened, s.sent) : '-'} />
                <Stat label="Clicked" value={s.sent ? pctText(s.clicked, s.sent) : '-'} />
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
