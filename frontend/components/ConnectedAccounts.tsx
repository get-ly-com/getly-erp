import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { dateTime } from '@/components/IntegrationsNav';
import { toast } from '@/components/Toast';
import { connectApi } from '@/lib/connectClient';
import useSubmit from '@/lib/useSubmit';
import p from '@/styles/planning.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Ready-made connectors that use Get-ly's own apps, so nobody has to make a developer app:
// bank feeds (Plaid, GoCardless), Gmail and Outlook (send as yourself) and Slack (agent
// notifications and approvals). Each card shows "Needs keys" until the server has them.

type Link_ = { provider: 'gmail' | 'outlook' | 'slack'; status: string; email: string | null; name: string | null; connected_at: string;
  last_used_at: string | null; last_error: string | null; last_result: any; channel_name: string | null; channel_id: string | null };
type Status = {
  links: Link_[]; slack_linked_me: boolean;
  bank_feeds: { provider: string; status: string; institution: string | null; last_sync_at: string | null; last_error: string | null }[];
  keys: Record<string, { configured: boolean; env: string[] }>;
};

function Head({ badge, name, label, pill }: { badge: string; name: string; label: string; pill: string }) {
  return (
    <div className={p.connectorHead}>
      <div style={{ display: 'flex', gap: 10, alignItems: 'center' }}>
        <span className={p.logo} aria-hidden="true">{badge}</span>
        <div><h3>{name}</h3><span className={`badge ${pill}`}>{label}</span></div>
      </div>
    </div>
  );
}

const NeedsKeys = ({ env }: { env: string[] }) => (
  <p className="small" style={{ margin: 0 }}>Needs keys on the server: <code>{env.join(', ')}</code>. Ask whoever runs Get-ly to add them.</p>
);

export default function ConnectedAccounts({ manager, demo }: { manager: boolean; demo: boolean }) {
  const [s, setS] = useState<Status | null>(null);
  const [channels, setChannels] = useState<{ id: string; name: string; member: boolean }[] | null>(null);
  const busy = useSubmit();

  const load = useCallback(async () => {
    try { setS(await connectApi<Status>('status')); } catch (err: any) { toast.error('Couldn’t load connected accounts', { detail: err.message }); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const start = (provider: string, mode?: string) => busy.run(async () => {
    try { const { url } = await connectApi<{ url: string }>('start', { provider, mode }); window.location.assign(url); }
    catch (err: any) { toast.error('Couldn’t start connecting', { detail: err.message }); }
  });
  const disconnect = (provider: string, name: string) => busy.run(async () => {
    if (!(await confirmDialog(`Disconnect ${name}? Get-ly forgets the sign-in. Nothing already sent is changed.`))) return;
    try { await connectApi('disconnect', { provider }); toast.success('Disconnected'); await load(); }
    catch (err: any) { toast.error('Not disconnected', { detail: err.message }); }
  });
  const act = (action: string, done: (r: any) => string, body: Record<string, unknown> = {}) => busy.run(async () => {
    try { const r = await connectApi(action, body); toast.success(done(r)); await load(); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); await load(); }
  });
  const loadChannels = () => busy.run(async () => {
    try { setChannels((await connectApi<{ channels: any[] }>('slack-channels')).channels); }
    catch (err: any) { toast.error('Couldn’t list channels', { detail: err.message }); }
  });

  if (!s) return null;
  const link = (provider: string) => s.links.find((l) => l.provider === provider);
  const keys = (k: string) => s.keys[k] || { configured: false, env: [] };

  const feeds = s.bank_feeds;
  const feedErr = feeds.filter((f) => f.last_error).length;
  const lastFeed = feeds.map((f) => f.last_sync_at).filter(Boolean).sort().pop();

  const mailCard = (provider: 'gmail' | 'outlook', badge: string, name: string) => {
    const l = link(provider);
    const k = keys(provider);
    const [label, pill] = l ? (l.status === 'error' ? ['Needs attention', 'failed'] : ['Connected', 'active']) : k.configured ? ['Ready to connect', 'pending'] : ['Needs keys', 'draft'];
    return (
      <section key={provider} className={`card ${p.connector}`}>
        <Head badge={badge} name={name} label={label} pill={pill} />
        <p className="muted small" style={{ margin: 0 }}>Invoices, reminders and replies go from your own {name} address, and land in your Sent folder. Each person connects their own.</p>
        {l && (
          <dl className={p.kv}>
            <div><dt>Sends as</dt><dd>{l.email}</dd></div>
            <div><dt>Connected</dt><dd>{dateTime(l.connected_at)}</dd></div>
            <div><dt>Last sent</dt><dd>{l.last_used_at ? dateTime(l.last_used_at) : 'Not yet'}</dd></div>
          </dl>
        )}
        {l?.last_error && <p className="error small" style={{ margin: 0 }}>{l.last_error}</p>}
        {!k.configured && <NeedsKeys env={k.env} />}
        <div className="row-actions">
          {!l && k.configured && <button className="small primary" disabled={busy.busy || demo} onClick={() => start(provider)}>Connect {name}</button>}
          {l && <button className="small" disabled={busy.busy} onClick={() => act('send-test', (r) => `Test sent to ${r.from}`, { provider })}>Send me a test</button>}
          {l && <button className="small ghost" disabled={busy.busy} onClick={() => disconnect(provider, name)}>Disconnect</button>}
        </div>
      </section>
    );
  };

  const slack = link('slack');
  const sk = keys('slack');
  const [slackLabel, slackPill] = slack ? (slack.status === 'error' ? ['Needs attention', 'failed'] : slack.channel_id ? ['Connected', 'active'] : ['Choose a channel', 'pending'])
    : sk.configured ? ['Ready to connect', 'pending'] : ['Needs keys', 'draft'];

  return (
    <>
      <section className={`card ${p.connector}`}>
        <Head badge="B" name="Bank feeds (Plaid, GoCardless)" label={feeds.length ? (feedErr ? 'Needs attention' : `${feeds.length} connected`) : 'Not set up'}
          pill={feeds.length ? (feedErr ? 'failed' : 'active') : 'draft'} />
        <p className="muted small" style={{ margin: 0 }}>Bank transactions arrive in the bank-matching queue, where Get-ly suggests the invoice, bill or account for each line. Plaid covers the US and Canada; GoCardless Bank Data covers the EU and UK.</p>
        {feeds.length > 0 && (
          <dl className={p.kv}>
            {feeds.slice(0, 3).map((f, i) => <div key={i}><dt>{f.provider === 'plaid' ? 'Plaid' : 'GoCardless'}</dt><dd>{f.institution || 'Bank'} · {f.status}</dd></div>)}
            <div><dt>Last sync</dt><dd>{lastFeed ? dateTime(lastFeed) : 'Not yet'}</dd></div>
          </dl>
        )}
        {!keys('gocardless_bank_data').configured && <p className="small muted" style={{ margin: 0 }}>GoCardless needs <code>GOCARDLESS_SECRET_ID, GOCARDLESS_SECRET_KEY</code>. Plaid needs <code>PLAID_CLIENT_ID, PLAID_SECRET</code> on the accounting service.</p>}
        <div className="row-actions"><Link className="button small" href="/dashboard/accounting/bank-feeds">Bank feeds</Link></div>
      </section>

      {mailCard('gmail', 'M', 'Gmail')}
      {mailCard('outlook', 'O', 'Outlook')}

      <section className={`card ${p.connector}`}>
        <Head badge="#" name="Slack" label={slackLabel} pill={slackPill} />
        <p className="muted small" style={{ margin: 0 }}>Agents post what they did and what needs a decision to one channel. Owners and admins can approve or reject straight from Slack.</p>
        {slack && (
          <dl className={p.kv}>
            <div><dt>Workspace</dt><dd>{slack.name}</dd></div>
            <div><dt>Channel</dt><dd>{slack.channel_name ? `#${slack.channel_name}` : 'Not chosen'}</dd></div>
            <div><dt>Last post</dt><dd>{slack.last_used_at ? dateTime(slack.last_used_at) : 'Not yet'}</dd></div>
            <div><dt>You in Slack</dt><dd>{s.slack_linked_me ? 'Linked, so your buttons count' : 'Not linked'}</dd></div>
          </dl>
        )}
        {slack?.last_error && <p className="error small" style={{ margin: 0 }}>{slack.last_error}</p>}
        {!sk.configured && <NeedsKeys env={sk.env} />}
        {slack && manager && channels && (
          <label className="small">Post to
            <select defaultValue={slack.channel_id || ''} disabled={busy.busy} onChange={(e) => {
              const c = channels.find((x) => x.id === e.target.value);
              if (c) act('slack-channel', () => `Posting to #${c.name}${c.member ? '' : '. Invite @Get-ly to the channel if it is private.'}`, { id: c.id, name: c.name });
            }}>
              <option value="" disabled>Choose a channel</option>
              {channels.map((c) => <option key={c.id} value={c.id}>#{c.name}</option>)}
            </select>
          </label>
        )}
        {manager && (
          <div className="row-actions" style={{ flexWrap: 'wrap' }}>
            {!slack && sk.configured && <button className="small primary" disabled={busy.busy || demo} onClick={() => start('slack')}>Add to Slack</button>}
            {slack && !channels && <button className="small" disabled={busy.busy} onClick={loadChannels}>{slack.channel_id ? 'Change channel' : 'Choose channel'}</button>}
            {slack && !s.slack_linked_me && <button className="small" disabled={busy.busy} onClick={() => start('slack', 'person')}>Link my Slack user</button>}
            {slack?.channel_id && <button className="small" disabled={busy.busy} onClick={() => act('slack-test', () => 'Posted a test message')}>Send a test</button>}
            {slack?.channel_id && <button className="small" disabled={busy.busy} onClick={() => act('slack-approvals', (r) => (r.sent ? `${r.sent} waiting ${r.sent === 1 ? 'decision' : 'decisions'} sent to Slack` : 'Nothing is waiting for a decision'))}>Send waiting approvals</button>}
            {slack && <button className="small ghost" disabled={busy.busy} onClick={() => disconnect('slack', 'Slack')}>Disconnect</button>}
          </div>
        )}
      </section>
    </>
  );
}
