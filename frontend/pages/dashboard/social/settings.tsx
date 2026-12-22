import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import Skeleton from '@/components/Skeleton';
import SocialNav from '@/components/SocialNav';
import PostingSchedule from '@/components/SocialPostingSchedule';
import { toast } from '@/components/Toast';
import { fileSize } from '@/components/SocialForms';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { CompareBars } from '@/components/ui/DataViz';
import { rpc } from '@/lib/db';

export default function SocialSettings() {
  return <AppShell><Settings /></AppShell>;
}

const browserZone = () => {
  try {
    return Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC';
  } catch {
    return 'UTC';
  }
};

const zones = (): string[] => {
  try {
    return (Intl as any).supportedValuesOf('timeZone');
  } catch {
    return [];
  }
};

function Settings() {
  const [overview, setOverview] = useState<any>(null);
  const [form, setForm] = useState({ require_approval: false, timezone: 'UTC' });
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');

  const load = async () => {
    try {
      const summary = await api.get('/api/social-media/overview');
      setOverview(summary);
      // A company that never saved settings starts with this browser's time zone
      setForm({ require_approval: summary.require_approval, timezone: summary.timezone === 'UTC' ? browserZone() : summary.timezone });
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setError('');
      setNotice('');
      try {
        await api.put('/api/social-media/settings', form);
        toast.success('Settings saved');
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  if (!overview) return <div className="stack"><SocialNav />{error ? <ErrorNotice message={error} onRetry={() => load()} /> : <div className="stack" role="status" aria-busy="true" aria-label="Loading settings"><Skeleton width={200} height={28} /><div className="card"><Skeleton width="40%" height={18} /><Skeleton height={80} style={{ marginTop: 12 }} /></div></div>}</div>;

  const list = zones();
  const used = Number(overview.space_used || 0);
  const limit = Number(overview.space_limit || 1);
  const pct = Math.min(100, (used / limit) * 100);
  const changed = form.require_approval !== overview.require_approval || form.timezone !== overview.timezone;

  return (
    <div className="stack">
      <SocialNav />
      <div className="page-head"><div><h1>Social settings</h1><p className="muted">How posts get approved, and how much image space you have.</p></div></div>
      <p style={{ margin: 0, fontSize: 'var(--text-lg)' }}>
        Approval is <strong>{overview.require_approval ? 'on' : 'off'}</strong>, alerts use <strong>{overview.timezone}</strong> time, and image space is <strong>{Math.round(pct)}% used</strong>.
        {pct >= 80 && ' Free some space soon: delete images from old posts.'}
      </p>

      <form className="card" onSubmit={submit}>
        <h2>Approval and time zone</h2>
        <label className="check">
          <input type="checkbox" checked={form.require_approval} disabled={!overview.is_manager}
            onChange={(e) => setForm({ ...form, require_approval: e.target.checked })} />
          Posts need approval from an owner or admin before they go out
        </label>
        <p className="muted">When this is on, posts from other team members wait for approval, and changing an approved post’s text, image, link or date sends it back for approval. Owners’ and admins’ own posts don’t need approving.</p>
        <label style={{ marginTop: 12, maxWidth: 320 }}>Company time zone (for “due today” alerts)
          {list.length ? (
            <select value={form.timezone} disabled={!overview.is_manager} onChange={(e) => setForm({ ...form, timezone: e.target.value })}>
              {!list.includes(form.timezone) && <option value={form.timezone}>{form.timezone}</option>}
              {list.map((zone) => <option key={zone} value={zone}>{zone}</option>)}
            </select>
          ) : (
            <input value={form.timezone} disabled={!overview.is_manager} onChange={(e) => setForm({ ...form, timezone: e.target.value })} />
          )}
        </label>
        {error && <ErrorNotice message={error} />}
        {notice && <p className="notice">{notice}</p>}
        {overview.is_manager ? (
          <div className="form-actions"><button disabled={busy || !changed} aria-busy={busy || undefined} className="primary" type="submit">{busy ? 'Saving…' : changed ? 'Save' : 'Saved'}</button></div>
        ) : (
          <p className="muted">Only owners and admins can change these settings.</p>
        )}
      </form>

      <PostingSchedule />

      <div className="card">
        <h2>Image space</h2>
        <p>{fileSize(used)} of {fileSize(limit)} used ({Math.min(100, Math.round((used / limit) * 100))}%).</p>
        <CompareBars rows={[{ label: 'Image space used', pct, tone: pct >= 90 ? 'danger' : pct >= 80 ? 'warn' : 'good' }]}
          note={pct >= 80 ? 'Running low. Remove images from posts that already went out to free space.' : undefined} />
        <p className="muted">Each company has 100 MB for post images. Removing an image from a post, or deleting the post, frees its space.</p>
      </div>

      <details className="card">
        <summary><h2 style={{ display: 'inline' }}>How posting works</h2></summary>
        <p className="muted">Connect an account under Accounts and its scheduled posts go out on their own. Bluesky, Mastodon, Telegram, Discord and Slack connect with a key or link in a minute. Facebook, Instagram, LinkedIn, X, TikTok, YouTube and Pinterest need a developer app first. TikTok and YouTube take the video from the post’s link (a public video file); Instagram and Pinterest need an image.</p>
        <p className="muted">For accounts you don’t connect, open the post on the day, press “Post now” to copy the text and open the platform, post it there, then paste the live link and mark it as posted.</p>
      </details>
      <NetworkChecks />
    </div>
  );
}

const NETWORK_NAMES: Record<string, string> = { meta: 'Facebook and Instagram', linkedin: 'LinkedIn', x: 'X', tiktok: 'TikTok', google: 'YouTube', pinterest: 'Pinterest' };
type CheckRow = { mode: 'sandbox' | 'live'; ok: boolean; items: number; error: string | null; checked_at: string };

// When each network was last tried. "Sandbox" means sample responses only; "live" means a real call returned data.
function NetworkChecks() {
  const [latest, setLatest] = useState<Record<string, CheckRow> | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    rpc<{ latest: Record<string, CheckRow> }>('social', 'adapter_checks_list', {})
      .then((r) => setLatest(r.latest || {}))
      .catch((err: any) => setError(err.message));
  }, []);
  return (
    <details className="card">
      <summary><h2 style={{ display: 'inline' }}>Network checks</h2></summary>
      {error && <p className="error">{error}</p>}
      {!latest && !error && <Skeleton height={40} />}
      {latest && (
        <ul style={{ paddingLeft: 18 }}>
          {Object.entries(NETWORK_NAMES).map(([id, name]) => {
            const c = latest[id];
            return (
              <li key={id}>
                <strong>{name}</strong>:{' '}
                {!c ? 'not checked yet' : `${c.mode === 'live' ? 'live check' : 'sandbox check (sample responses only)'} ${c.ok ? 'passed' : 'failed'} on ${new Date(c.checked_at).toLocaleString()}${c.error ? `: ${c.error}` : ''}`}
              </li>
            );
          })}
        </ul>
      )}
      <p className="muted small">None of the networks has been proven with a real account yet unless it says “live check passed”.</p>
    </details>
  );
}
