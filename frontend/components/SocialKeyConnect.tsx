import { FormEvent, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { PlatformMark } from '@/components/SocialForms';
import { toast } from '@/components/Toast';
import { socialApi } from '@/lib/socialApi';
import { KEY_NETWORKS, KeyNetwork, PLATFORM_LIMITS } from '@/lib/socialText';
import useSubmit from '@/lib/useSubmit';

// Bluesky, Mastodon, Telegram, Discord and Slack. Each connects with a key or link the company makes
// itself, so there is no developer app. The key is tried first, then kept in Vault.

type Field = { id: string; label: string; placeholder?: string; secret?: boolean };
const GUIDE: Record<KeyNetwork, { line: string; steps: string[]; fields: Field[] }> = {
  bluesky: {
    line: 'Posts, threads, replies in the inbox, and results.',
    steps: ['In Bluesky, open Settings > Privacy and security > App passwords.', 'Add an app password and copy it. Don’t use your normal password.'],
    fields: [{ id: 'handle', label: 'Handle', placeholder: 'yourshop.bsky.social' }, { id: 'app_password', label: 'App password', placeholder: 'xxxx-xxxx-xxxx-xxxx', secret: true }]
  },
  mastodon: {
    line: 'Posts, threads, replies in the inbox, and results.',
    steps: ['On your Mastodon server, open Preferences > Development > New application.', 'Keep the read and write permissions, save, and copy “Your access token”.'],
    fields: [{ id: 'server', label: 'Server', placeholder: 'mastodon.social' }, { id: 'token', label: 'Access token', secret: true }]
  },
  telegram: {
    line: 'Posts to a channel or group. Telegram doesn’t share comments or results.',
    steps: ['In Telegram, message @BotFather, send /newbot, and copy the bot token.', 'Add the bot to your channel as an admin that can post messages.'],
    fields: [{ id: 'channel', label: 'Channel', placeholder: '@yourchannel' }, { id: 'token', label: 'Bot token', secret: true }]
  },
  discord: {
    line: 'Posts to one channel. Discord doesn’t share comments or results.',
    steps: ['In Discord, open the channel’s settings > Integrations > Webhooks > New webhook.', 'Copy the webhook URL.'],
    fields: [{ id: 'webhook', label: 'Webhook link', placeholder: 'https://discord.com/api/webhooks/…', secret: true }]
  },
  slack: {
    line: 'Posts to one channel. Slack doesn’t share comments or results.',
    steps: ['At api.slack.com/apps, create an app and switch on Incoming Webhooks.', 'Add a webhook for the channel and copy its link.'],
    fields: [{ id: 'name', label: 'Channel name', placeholder: '#news' }, { id: 'webhook', label: 'Webhook link', placeholder: 'https://hooks.slack.com/services/…', secret: true }]
  }
};

export default function SocialKeyConnect({ data, rows, onConnected }: {
  data: any; rows: (list: any[], reconnect: (c: any) => void, name: string) => React.ReactNode; onConnected: () => void;
}) {
  const [open, setOpen] = useState<{ network: KeyNetwork; account?: any } | null>(null);
  const canConnect = data.can_manage && !data.demo;
  return (
    <>
      {KEY_NETWORKS.map((id) => {
        const { name } = PLATFORM_LIMITS[id];
        const list = (data.connections || []).filter((c: any) => c.network === id);
        return (
          <div key={id} style={{ borderTop: '1px solid var(--border)', paddingTop: 12, display: 'grid', gap: 8 }}>
            <div style={{ display: 'flex', gap: 10, alignItems: 'center', flexWrap: 'wrap' }}>
              <PlatformMark platform={id} /><strong>{name}</strong>
              <span className="badge pending" title={`Built from ${name}’s public reference and checked against sample answers`}>Not yet tested with a live account</span>
              <span style={{ flex: 1 }} />
              {canConnect && <button className="small" onClick={() => setOpen({ network: id })}>{list.length ? `Connect another ${name}` : `Connect ${name}`}</button>}
            </div>
            <p className="muted small" style={{ margin: 0 }}>{GUIDE[id].line}</p>
            {list.length > 0 && rows(list, (account) => setOpen({ network: id, account }), name)}
          </div>
        );
      })}
      {open && <KeyForm network={open.network} account={open.account} onClose={() => setOpen(null)} onConnected={onConnected} />}
    </>
  );
}

function KeyForm({ network, account, onClose, onConnected }: { network: KeyNetwork; account?: any; onClose: () => void; onConnected: () => void }) {
  const [fields, setFields] = useState<Record<string, string>>({});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const { steps, fields: asked } = GUIDE[network];
  const { name } = PLATFORM_LIMITS[network];

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setError('');
      try {
        const made = await socialApi<{ handle: string }>('connect-key', { network, fields, account: account?.account_id });
        toast.success(`${made.handle} is connected`);
        onConnected();
        onClose();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={account ? `Reconnect ${account.handle}` : `Connect ${name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <ol style={{ paddingLeft: 18, marginTop: 0 }}>{steps.map((s) => <li key={s} style={{ marginBottom: 4 }}>{s}</li>)}</ol>
        <div className="form-grid">
          {asked.map((f) => (
            <label key={f.id}>{f.label}
              <input required maxLength={500} type={f.secret ? 'password' : 'text'} autoComplete="off" spellCheck={false} placeholder={f.placeholder}
                value={fields[f.id] || ''} onChange={(e) => setFields({ ...fields, [f.id]: e.target.value })} />
            </label>
          ))}
        </div>
        <p className="muted small">We check it with {name} first. Nothing is posted. Then it’s stored encrypted, and nobody can read it back here.</p>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Checking…' : 'Connect'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
