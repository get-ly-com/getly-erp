import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import Stat from '@/components/ui/Stat';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import EmptyState from '@/components/EmptyState';
import Segmented from '@/components/ui/Segmented';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { CAMPAIGN_STATUS, MESSAGE_STATUS, WhatsAppTabs, money, sendBatch, useSendWhileOpen, whenText } from '@/components/WhatsAppParts';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function WhatsAppCampaign() {
  return <AppShell><CampaignApp /></AppShell>;
}

type Counts = { queued: number; sent: number; delivered: number; read: number; failed: number; skipped: number };
type Message = { id: string; phone: string; name: string | null; status: string; attempts: number; error: string | null; simulated: boolean;
  sent_at: string | null; delivered_at: string | null; read_at: string | null; next_attempt_at: string };
type Sale = { kind: string; ref_id: string; label: string; phone: string; amount: number; currency: string; occurred_at: string };
type Data = {
  campaign: { id: string; name: string; status: string; mode: string | null; launched_at: string | null; finished_at: string | null; variable_values: string[] };
  template: { name: string; language: string; category: string; body: string; risks: string[] };
  audience: string; recipients: number; rate: number | null; currency: string; estimate: number | null; connection_mode: string;
  counts: Counts; revenue: { currency: string; amount: number; sales: number }[]; sales: Sale[]; messages: Message[];
};

type MsgView = 'all' | 'read' | 'waiting' | 'failed';
const MSG_VIEWS: MsgView[] = ['all', 'read', 'waiting', 'failed'];
const MSG_NAMES: Record<MsgView, string> = { all: 'All', read: 'Read', waiting: 'Waiting', failed: 'Failed' };
const msgIn = (x: { status: string }, v: MsgView) => v === 'all' || (v === 'read' ? x.status === 'read' : v === 'waiting' ? ['queued', 'sending'].includes(x.status) : ['failed', 'skipped'].includes(x.status));

function CampaignApp() {
  const router = useRouter();
  const id = String(router.query.id || '');
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [msgQ, setMsgQ] = useState('');
  const [msgView, setMsgView] = useState<MsgView>('all');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    if (!id) return;
    try { setData(await rpc<Data>('marketing', 'wa_campaign', { p_id: id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [id]);
  useEffect(() => { load(); }, [load]);
  useSendWhileOpen(!!data && data.counts.queued > 0, load);

  const launch = () => run(async () => {
    if (!data) return;
    const how = data.connection_mode === 'live' ? `This sends a real WhatsApp message to ${data.recipients} people.` : `Test mode: ${data.recipients} messages will be simulated and nobody gets one.`;
    if (!(await confirmDialog(`${how} Send now?`))) return;
    try {
      const r = await rpc<{ queued: number }>('marketing', 'wa_launch_campaign', { p_id: id });
      toast.success(`${r.queued} messages queued`, { detail: 'They go out in batches while this page is open, and every minute in the background.' });
      await load();
      sendBatch().then(load).catch(() => undefined);
    } catch (err: any) { toast.error('The campaign didn’t start', { detail: err.message }); }
  });

  const remove = () => run(async () => {
    if (!(await confirmDialog('Remove this draft?'))) return;
    try { await rpc('marketing', 'wa_delete_campaign', { p_id: id }); router.push('/dashboard/marketing/whatsapp'); } catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
  });

  const back = <Link href="/dashboard/marketing/whatsapp" className="muted small">All WhatsApp campaigns</Link>;
  if (error) return <div className="stack"><MarketingNav /><WhatsAppTabs />{back}<ErrorNotice title="This campaign didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" aria-busy="true"><MarketingNav /><WhatsAppTabs />{back}<SkeletonStats count={4} /><SkeletonTable rows={5} columns={5} /></div>;

  const c = data.counts;
  const msgTerm = msgQ.trim().toLowerCase();
  const msgMatches = data.messages.filter((x) => !msgTerm || `${x.name || ''} ${x.phone}`.toLowerCase().includes(msgTerm));
  const msgShown = msgMatches.filter((x) => msgIn(x, msgView));
  const st = CAMPAIGN_STATUS[data.campaign.status] || CAMPAIGN_STATUS.draft;
  const draft = data.campaign.status === 'draft';
  const preview = data.template.body.replace(/\{\{(\d+)\}\}/g, (match, n) => {
    const v = data.campaign.variable_values[Number(n) - 1];
    return v === undefined ? match : v.split('{name}').join('Sara');
  });

  return (
    <div className="stack">
      <MarketingNav />
      <WhatsAppTabs />
      {back}
      <PageHead title={data.campaign.name} line={<><span className={`badge ${st.badge}`}>{st.label}</span> {data.audience} · template {data.template.name} ({data.template.language})</>}>
        {draft && canEdit && <>
          <button onClick={remove} disabled={busy}>Remove</button>
          <button className="primary" onClick={launch} disabled={busy || data.recipients === 0}>{data.connection_mode === 'live' ? 'Send now' : 'Send (simulated)'}</button>
        </>}
      </PageHead>

      {(data.campaign.mode || data.connection_mode) === 'test' && <p className="notice">{draft ? 'WhatsApp is in test mode, so sending is simulated.' : 'This campaign ran in test mode. Messages were simulated, not sent.'}</p>}

      {draft ? (
        <div className={m.grid}>
          <section className="card">
            <h3 className={m.title}>Message</h3>
            <pre className={m.textPreview}>{preview}</pre>
            {data.template.risks.length > 0 && <p className="notice small">This is a utility template, but “{data.template.risks.join('”, “')}” reads as promotional. Meta may charge it at the marketing rate.</p>}
          </section>
          <section className="card">
            <h3 className={m.title}>Before you send</h3>
            <div className={m.reach}><strong>{data.recipients}</strong><span className="muted small">opted-in numbers. People without consent are never included.</span></div>
            <p className="small">{data.estimate === null
              ? <>Estimated cost unknown. <Link href="/dashboard/marketing/whatsapp/settings">Add your per-message rates</Link>.</>
              : <>Estimated cost {money(data.estimate, data.currency)} ({money(data.rate, data.currency)} per {data.template.category} message). Meta’s actual bill can differ.</>}</p>
          </section>
        </div>
      ) : (
        <>
          <div className="stats">
            <Stat label="Sent" value={c.sent} note={<>{c.queued ? `${c.queued} still waiting` : `Finished ${whenText(data.campaign.finished_at)}`}</>} />
            <Stat label="Delivered" value={c.delivered} note={<>{c.sent ? Math.round((c.delivered / c.sent) * 100) : 0}% of sent</>} />
            <Stat label="Read" value={c.read} note={<>{c.delivered ? Math.round((c.read / c.delivered) * 100) : 0}% of delivered</>} />
            <Stat label="Not sent" value={c.failed + c.skipped} note={<>{c.skipped} opted out before sending</>} />
          </div>

          <section className="card">
            <h3 className={m.title}>Sales after this campaign <span className="muted small">timing, not proof</span></h3>
            <p className="muted small">Paid invoices and shop orders from a phone number that got this campaign in the 7 days before. Each sale counts once, for the latest campaign that reached that number. It shows timing, not that the message caused the sale.</p>
            {data.revenue.length === 0 ? <p className="muted">No matching sales yet.</p> : (
              <div className={m.row} style={{ gap: 24 }}>
                {data.revenue.map((r) => <div key={r.currency}><div className="stat-value">{money(r.amount, r.currency)}</div><span className="muted small">{r.sales} {r.sales === 1 ? 'sale' : 'sales'}</span></div>)}
              </div>
            )}
            {data.sales.length > 0 && (
              <div className="table-wrap"><table>
                <thead><tr><th scope="col">Sale</th><th scope="col" className={m.hideSm}>Phone</th><th scope="col" className={m.hideSm}>When</th><th scope="col" className="num">Amount</th></tr></thead>
                <tbody>{data.sales.map((s) => (
                  <tr key={s.kind + s.ref_id}><td>{s.kind === 'invoice' ? <Link href={`/dashboard/accounting/invoice/${s.ref_id}`}>{s.label}</Link> : s.label}</td><td className={m.hideSm}>{s.phone}</td><td className={m.hideSm}>{whenText(s.occurred_at)}</td><td className="num">{money(s.amount, s.currency)}</td></tr>
                ))}</tbody>
              </table></div>
            )}
          </section>

          {(() => {
            const failed = data.messages.filter((x) => x.status === 'failed');
            if (!failed.length) return null;
            const why = Object.entries(failed.reduce((a: Record<string, number>, x) => { const k = x.error || 'No reason given'; a[k] = (a[k] || 0) + 1; return a; }, {})).sort((a, b) => b[1] - a[1]).slice(0, 3);
            return (
              <section className="card" aria-labelledby="wd-next">
                <h2 id="wd-next" className={m.title}>Needs your attention</h2>
                <ul className={m.attention}>
                  {why.map(([reason, n]) => <li key={reason}><span><span className="badge warn">Failed</span> {n} {n === 1 ? 'message' : 'messages'}: {reason}</span></li>)}
                  <li><span>Filter the list below by Failed to see each number.</span><button type="button" className="ghost" onClick={() => setMsgView('failed')}>Show failed</button></li>
                </ul>
              </section>
            );
          })()}
          <div className={m.toolbar}>
            <input type="search" value={msgQ} onChange={(e) => setMsgQ(e.target.value)} placeholder="Search by name or phone" aria-label="Search messages" />
            <Segmented label="Filter messages by status" value={msgView} onChange={setMsgView} options={MSG_VIEWS.map((v) => ({ value: v, label: `${MSG_NAMES[v]} ${msgMatches.filter((x) => msgIn(x, v)).length}` }))} />
          </div>
          <p className="sr-only" role="status" aria-live="polite">{msgShown.length} shown</p>
          {msgShown.length === 0 ? <div className="card"><EmptyState compact icon="social" title="Nobody matches" action={{ label: 'Clear filters', onClick: () => { setMsgQ(''); setMsgView('all'); } }} /></div> : (
          <div className="card table-wrap">
            <table>
              <caption className="sr-only">Messages in this campaign</caption>
              <thead><tr><th scope="col">Person</th><th scope="col">Status</th><th scope="col" className={m.hideSm}>Sent</th><th scope="col" className={m.hideSm}>Delivered</th><th scope="col" className={m.hideSm}>Read</th><th scope="col">Note</th></tr></thead>
              <tbody>
                {msgShown.map((msg) => {
                  const ms = MESSAGE_STATUS[msg.status] || MESSAGE_STATUS.queued;
                  return (
                    <tr key={msg.id}>
                      <td>{msg.name || '-'}<div className="muted small">{msg.phone}</div></td>
                      <td><span className={`badge ${ms.badge}`}>{ms.label}</span></td>
                      <td className={m.hideSm}>{whenText(msg.sent_at)}</td>
                      <td className={m.hideSm}>{whenText(msg.delivered_at)}</td>
                      <td className={m.hideSm}>{whenText(msg.read_at)}</td>
                      <td className="wrap small">{msg.error || (msg.status === 'queued' && msg.attempts > 0 ? `Retrying (attempt ${msg.attempts + 1} of 3)` : msg.simulated ? 'Simulated' : '')}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
            {data.messages.length >= 300 && <p className="muted small">Showing the first 300 people.</p>}
          </div>
          )}
        </>
      )}
    </div>
  );
}
