import { FormEvent, ReactNode, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { PlatformMark, accountLabel } from '@/components/SocialForms';
import { rpc } from '@/lib/db';
import { takesFollowups } from '@/lib/socialText';
import useSubmit from '@/lib/useSubmit';

// The three forms on the Automation page: account groups, boost rules and feeds
type Props = { row: any; accounts: any[]; onClose: () => void; onSaved: () => void };
const NEEDS_PICTURE = ['instagram', 'pinterest', 'tiktok', 'youtube'];

function Shell({ title, fn, row, data, onClose, onSaved, children }: { title: string; fn: string; row: any; data: Record<string, unknown>; onClose: () => void; onSaved: () => void; children: ReactNode }) {
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setError('');
      try { await rpc('social', fn, { p_id: row.id || null, p_data: data }); onSaved(); onClose(); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={title} onClose={onClose}>
      <form onSubmit={submit}>
        {children}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function AccountPicks({ accounts, value, onChange }: { accounts: any[]; value: string[]; onChange: (ids: string[]) => void }) {
  return (
    <fieldset style={{ border: 0, padding: 0, margin: '12px 0' }}>
      <legend>Accounts (up to 10)</legend>
      <div className="social-accounts">
        {accounts.map((a) => (
          <label key={a.id} className="check">
            <input type="checkbox" checked={value.includes(a.id)} onChange={() => onChange(value.includes(a.id) ? value.filter((id) => id !== a.id) : [...value, a.id])} />
            <PlatformMark platform={a.platform} />{accountLabel(a)}
          </label>
        ))}
      </div>
    </fieldset>
  );
}

const known = (ids: string[] | undefined, accounts: any[]) => (ids || []).filter((id) => accounts.some((a) => a.id === id));

export function GroupForm({ row, accounts, onClose, onSaved }: Props) {
  const [name, setName] = useState(row.name || '');
  const [ids, setIds] = useState<string[]>(known(row.account_ids, accounts));
  return (
    <Shell title={row.id ? 'Edit group' : 'New group'} fn="save_group" row={row} data={{ name, account_ids: ids }} onClose={onClose} onSaved={onSaved}>
      <label>Name<input required maxLength={60} placeholder="All shops" value={name} onChange={(e) => setName(e.target.value)} /></label>
      <AccountPicks accounts={accounts} value={ids} onChange={setIds} />
    </Shell>
  );
}

export function RuleForm({ row, accounts, onClose, onSaved }: Props) {
  const [form, setForm] = useState({ name: row.name || '', account_id: row.account_id || '', metric: row.metric || 'likes', at_least: String(row.at_least || 50), body: row.body || '' });
  const set = (field: string, value: string) => setForm({ ...form, [field]: value });
  return (
    <Shell title={row.id ? 'Edit boost rule' : 'New boost rule'} fn="save_rule" row={row} data={form} onClose={onClose} onSaved={onSaved}>
      <div className="form-grid">
        <label>Name<input required maxLength={100} placeholder="Point to the shop" value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
        <label>Account
          <select value={form.account_id} onChange={(e) => set('account_id', e.target.value)}>
            <option value="">Every account</option>
            {accounts.filter((a) => takesFollowups(a.platform)).map((a) => <option key={a.id} value={a.id}>{accountLabel(a)}</option>)}
          </select>
        </label>
        <label>When a post reaches<input required inputMode="numeric" pattern="[1-9][0-9]{0,5}" title="A number from 1 to 999999" value={form.at_least} onChange={(e) => set('at_least', e.target.value)} /></label>
        <label>Of
          <select value={form.metric} onChange={(e) => set('metric', e.target.value)}><option value="likes">Likes</option><option value="comments">Comments</option><option value="shares">Shares</option></select>
        </label>
      </div>
      <label>Add this comment under it<textarea required rows={3} maxLength={2000} value={form.body} onChange={(e) => set('body', e.target.value)} /></label>
      <p className="muted small">Goes out once per post, only on posts published after you make the rule. Works where the network shares results: Facebook, Instagram, LinkedIn, YouTube, Bluesky and Mastodon.</p>
    </Shell>
  );
}

export function FeedForm({ row, accounts, onClose, onSaved }: Props) {
  const usable = accounts.filter((a) => !NEEDS_PICTURE.includes(a.platform));
  const [form, setForm] = useState({ name: row.name || '', url: row.url || '', template: row.template || '{title}', mode: row.mode || 'draft' });
  const [ids, setIds] = useState<string[]>(known(row.account_ids, usable));
  const set = (field: string, value: string) => setForm({ ...form, [field]: value });
  return (
    <Shell title={row.id ? 'Edit feed' : 'New feed'} fn="save_feed" row={row} data={{ ...form, account_ids: ids }} onClose={onClose} onSaved={onSaved}>
      <div className="form-grid">
        <label>Name<input required maxLength={100} placeholder="Our blog" value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
        <label>Feed address<input required type="url" maxLength={500} pattern="https://.*" title="Starts with https://" placeholder="https://yourshop.com/feed" value={form.url} onChange={(e) => set('url', e.target.value)} /></label>
        <label>New items become
          <select value={form.mode} onChange={(e) => set('mode', e.target.value)}><option value="draft">Drafts to check</option><option value="schedule">Scheduled posts in the next free time</option></select>
        </label>
        <label>Text ({'{title}'} is the item’s title)<input required maxLength={500} value={form.template} onChange={(e) => set('template', e.target.value)} /></label>
      </div>
      <AccountPicks accounts={usable} value={ids} onChange={setIds} />
      <p className="muted small">Checked every 30 minutes. Items already there are skipped; new ones make up to 3 posts a check, with the link added. Instagram, Pinterest, TikTok and YouTube need a picture or video, so they can’t be used here.</p>
      {form.mode === 'schedule' && <p className="notice">These go out without anyone reading them first. Use drafts if the feed isn’t yours.</p>}
    </Shell>
  );
}
