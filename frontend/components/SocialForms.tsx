import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import { withTracking } from '@/lib/campaign';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import ss from '@/styles/social.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';
import { NextSlotButton } from '@/components/SocialPostingSchedule';
import { FollowUp, FollowUpsEditor, FollowUpsView, followUpProblem } from '@/components/SocialFollowups';
import SocialPreview from '@/components/SocialPreview';
import { rpc } from '@/lib/db';
import { PLATFORM_LIMITS, countFor, finalText, textProblem } from '@/lib/socialText';

// A small tile with the platform's initial, in its own colour, so posts read at a glance
export function PlatformMark({ platform, large = false }: { platform: string; large?: boolean }) {
  const name = PLATFORMS[platform]?.name || platform;
  const letter = ({ linkedin: 'in', instagram: 'IG', tiktok: 'TT', youtube: 'YT', bluesky: 'BS', mastodon: 'M', telegram: 'TG', discord: 'DC', slack: 'SL' } as Record<string, string>)[platform] || (name || '?').charAt(0).toUpperCase();
  return <span className={`${ss.mark} ${ss[platform] || ''} ${large ? ss.large : ''}`} title={name} aria-label={name} role="img">{letter}</span>;
}

export function PlatformMarks({ platforms }: { platforms: string[] }) {
  const unique = Array.from(new Set(platforms));
  if (!unique.length) return null;
  return <span className={ss.marks}>{unique.map((platform) => <PlatformMark key={platform} platform={platform} />)}</span>;
}

// Connected accounts post by themselves (pages/api/social/publish). For the rest, people post from the
// platform and record the live link here.
export const PLATFORMS = PLATFORM_LIMITS;

export const IMAGE_BUCKET = 'social-media';
const IMAGE_MAX_BYTES = 5 * 1024 * 1024;
const IMAGE_TYPES: Record<string, string> = {
  jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png', gif: 'image/gif', webp: 'image/webp'
};

// Characters as the platforms count them: an emoji is one
export const charCount = (text: string) => Array.from(text || '').length;
const HASHTAG = new RegExp('#[\\p{L}\\p{N}_]+', 'gu');
export const hashtagCount = (text: string) => (text || '').match(HASHTAG)?.length || 0;

export const statusLabel = (status: string, approvalOn: boolean) => ({
  draft: 'Draft',
  needs_approval: 'Needs approval',
  approved: approvalOn ? 'Approved' : 'Ready',
  scheduled: 'Scheduled',
  posted: 'Posted'
} as Record<string, string>)[status] || status;

// The shared pill colours: draft grey, needs approval amber, approved and posted green, scheduled accent
export const statusClass = (status: string) =>
  ['needs_approval', 'approved', 'scheduled', 'posted'].includes(status) ? status : '';

export const imageUrl = (path: string) => getSupabase().storage.from(IMAGE_BUCKET).getPublicUrl(path).data.publicUrl;

export const formatWhen = (value: string | null | undefined) =>
  value ? new Date(value).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : 'No date yet';

// <input type="datetime-local"> works in local time with no zone
export const toLocalInput = (value: string | null | undefined) => {
  if (!value) return '';
  const date = new Date(value);
  return new Date(date.getTime() - date.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
};

const fromLocalInput = (value: string) => (value ? new Date(value).toISOString() : null);

export const memberName = (members: any[], userId: string | null) =>
  members.find((member) => member.user_id === userId)?.email || (userId ? 'Someone who left' : '—');

const extensionOf = (fileName: string) => (fileName.includes('.') ? fileName.split('.').pop()!.toLowerCase() : '');
const safeFileName = (fileName: string) =>
  fileName.normalize('NFKD').replace(/[^A-Za-z0-9._-]+/g, '-').replace(/-+/g, '-').replace(/^[-.]+/, '').slice(-100) || 'image';
export const fileSize = (bytes: number) =>
  bytes >= 1024 * 1024 ? `${(bytes / 1024 / 1024).toFixed(1)} MB` : `${Math.max(1, Math.round(bytes / 1024))} KB`;

const removeImage = (path: string | null | undefined) =>
  path ? getSupabase().storage.from(IMAGE_BUCKET).remove([path]).catch(() => null) : null;

export const accountLabel = (account: any) => `${PLATFORMS[account?.platform]?.name || ''} · ${account?.handle || ''}`;

// The platform's own page for writing a post. X and LinkedIn take the text; Facebook takes a link.
const composeUrl = (platform: string, body: string, link: string | null) => {
  if (platform === 'x') {
    return `https://twitter.com/intent/tweet?text=${encodeURIComponent(body)}${link && !body.includes(link) ? `&url=${encodeURIComponent(link)}` : ''}`;
  }
  if (platform === 'linkedin') return `https://www.linkedin.com/feed/?shareActive=true&text=${encodeURIComponent(body)}`;
  if (platform === 'facebook') {
    return link ? `https://www.facebook.com/sharer/sharer.php?u=${encodeURIComponent(link)}` : 'https://www.facebook.com/';
  }
  if (platform === 'tiktok') return 'https://www.tiktok.com/upload';
  if (platform === 'youtube') return 'https://studio.youtube.com/';
  if (platform === 'pinterest') return 'https://www.pinterest.com/pin-creation-tool/';
  if (platform === 'bluesky') return `https://bsky.app/intent/compose?text=${encodeURIComponent(finalText('telegram', { body, link }))}`;
  if (platform === 'mastodon') return `https://share.joinmastodon.org/#text=${encodeURIComponent(finalText('telegram', { body, link }))}`;
  if (platform === 'telegram') return 'https://web.telegram.org/';
  if (platform === 'discord') return 'https://discord.com/channels/@me';
  if (platform === 'slack') return 'https://app.slack.com/client';
  return 'https://www.instagram.com/';
};

const POST_HINT: Record<string, string> = {
  x: 'X opens with your text filled in. Add the image if there is one, then post.',
  linkedin: 'LinkedIn opens a new post. If the text isn’t there, paste it (it’s copied). Add the image if there is one.',
  facebook: 'Facebook opens. Paste the text (it’s copied) and add the image if there is one.',
  instagram: 'Instagram opens. Choose Create, add the image (download it below first), and paste the text as the caption.',
  tiktok: 'TikTok opens its upload page. Add the video, and paste the text as the caption (it’s copied).',
  youtube: 'YouTube Studio opens. Choose Create > Upload videos, add the video, and paste the text as the description (it’s copied).',
  pinterest: 'Pinterest opens a new pin. Add the image (download it below first), paste the text as the description, and pick the board.',
  bluesky: 'Bluesky opens with your text filled in. Add the image if there is one, then post.',
  mastodon: 'Pick your server and your text is filled in. Add the image if there is one, then post.',
  telegram: 'Telegram opens. Go to your channel and paste the text (it’s copied).',
  discord: 'Discord opens. Go to your channel and paste the text (it’s copied).',
  slack: 'Slack opens. Go to your channel and paste the text (it’s copied).'
};

const STAT_FIELDS: [string, string][] = [['likes', 'Likes'], ['comments', 'Comments'], ['shares', 'Shares'], ['clicks', 'Clicks'], ['views', 'Views']];

function TextCounter({ platform, body, link, image }: { platform: string; body: string; link?: string | null; image?: boolean }) {
  const limit = PLATFORMS[platform]?.limit || 0;
  const used = countFor(platform, finalText(platform, { body, link, image }));
  const tags = hashtagCount(body);
  return (
    <small className={used > limit ? 'error' : 'muted'}>
      {used.toLocaleString()} / {limit.toLocaleString()} characters{link && finalText(platform, { body, link, image }) !== body ? ' with the link' : ''} · {tags} hashtag{tags === 1 ? '' : 's'}
      {platform === 'instagram' && tags > 30 ? ' (Instagram allows 30)' : ''}
      {platform === 'x' && (link || /https?:\/\//.test(body)) ? ' · X counts each link as 23' : ''}
    </small>
  );
}

export function PostForm({ overview, accounts, post: given, startDate, onClose, onSaved }: {
  overview: any; accounts: any[]; post?: any; startDate?: string; onClose: () => void; onSaved: (post: any) => void;
}) {
  // Set when the post was saved but its follow-ups weren't: saving again then changes that post, not a second one
  const [saved, setSaved] = useState<any>(null);
  const post = saved || given;
  const existing = new Map<string, string>((post?.targets || []).map((target: any) => [target.account_id, target.body]));
  const usable = accounts.filter((account) => account.is_active || existing.has(account.id));
  const [form, setForm] = useState({
    title: post?.title || '',
    campaign: post?.campaign || '',
    tags: (post?.tags || []).join(', '),
    link_url: post?.link_url || '',
    scheduled_at: post ? toLocalInput(post.scheduled_at) : startDate || '',
    assigned_to: post?.assigned_to || '',
    notes: post?.notes || ''
  });
  const [bodies, setBodies] = useState<Record<string, string>>(Object.fromEntries(existing));
  const [chosen, setChosen] = useState<string[]>(Array.from(existing.keys()));
  const [keepImage, setKeepImage] = useState(Boolean(post?.image_path));
  const [file, setFile] = useState<File | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [library, setLibrary] = useState<any[]>([]);
  const [groups, setGroups] = useState<{ id: string; name: string; account_ids: string[] }[]>([]);
  // null: follow-ups couldn't be read, so they are neither shown nor changed
  const [followUps, setFollowUps] = useState<FollowUp[] | null>(null);
  const [savedFollowUps, setSavedFollowUps] = useState('[]');
  const set = (field: string, value: string) => setForm({ ...form, [field]: value });
  const platformOf = (accountId: string) => accounts.find((account) => account.id === accountId)?.platform || '';
  const hasImage = Boolean(file || (keepImage && post?.image_path));

  useEffect(() => {
    rpc('social', 'automation', {}).then((all: any) => {
      setGroups(all.groups || []);
      if (!post) return setFollowUps([]);
      return rpc('social', 'followups_of', { p_post: post.id }).then((own: any) => {
        setFollowUps(own.items);
        setSavedFollowUps(JSON.stringify(own.items));
      });
    }).catch(() => setFollowUps(null));
    api.get('/api/social-media/snippets').then(setLibrary).catch(() => setLibrary([]));
  }, []);

  // Text goes on a new line at the end; a hashtag set after a space
  const addSnippet = (accountId: string, snippetId: string) => {
    const snippet = library.find((row) => row.id === snippetId);
    if (!snippet) return;
    const current = bodies[accountId] || '';
    const joiner = !current ? '' : snippet.kind === 'hashtags' ? (/\s$/.test(current) ? '' : ' ') : '\n\n';
    setBodies({ ...bodies, [accountId]: `${current}${joiner}${snippet.body}` });
  };

  const toggle = (accountId: string) =>
    setChosen(chosen.includes(accountId) ? chosen.filter((value) => value !== accountId) : [...chosen, accountId]);

  const copyToAll = (from: string) =>
    setBodies(Object.fromEntries(chosen.map((accountId) => [accountId, bodies[from] || ''])));

  const choose = (picked: File | null) => {
    setError('');
    setFile(null);
    if (!picked) return;
    if (!IMAGE_TYPES[extensionOf(picked.name)]) return setError('Choose a JPEG, PNG, GIF or WebP image.');
    if (picked.size > IMAGE_MAX_BYTES) return setError(`That image is ${fileSize(picked.size)}. Images can be up to 5 MB.`);
    if (picked.size === 0) return setError('That file is empty.');
    setFile(picked);
  };

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    const over = chosen.map((accountId) => textProblem(platformOf(accountId), { body: bodies[accountId] || '', link: form.link_url, image: hasImage })).find(Boolean);
    if (over) return setError(over);
    const wrong = followUps && followUpProblem(followUps, chosen.map(platformOf));
    if (wrong) return setError(wrong);
    setBusy(true);
    setError('');
    const storage = getSupabase().storage.from(IMAGE_BUCKET);
    let uploaded: string | null = null;
    try {
      if (file) {
        uploaded = `${overview.tenant_id}/${crypto.randomUUID()}-${safeFileName(file.name)}`;
        const { error: uploadError } = await storage.upload(uploaded, file, { upsert: false, contentType: IMAGE_TYPES[extensionOf(file.name)] });
        if (uploadError) {
          uploaded = null;
          throw new Error('The image couldn’t be uploaded. Check it’s a JPEG, PNG, GIF or WebP up to 5 MB, and that your company has image space left.');
        }
      }
      const body = {
        ...form,
        tags: form.tags.split(/[\s,]+/).filter(Boolean),
        scheduled_at: fromLocalInput(form.scheduled_at),
        assigned_to: form.assigned_to || null,
        image_path: uploaded || (keepImage ? post?.image_path : null),
        targets: chosen.map((accountId) => ({
          account_id: accountId,
          platform: accounts.find((account) => account.id === accountId)?.platform,
          body: bodies[accountId] || ''
        }))
      };
      let result;
      try {
        result = post ? await api.put(`/api/social-media/posts/${post.id}`, body) : await api.post('/api/social-media/posts', body);
      } catch (err) {
        // Don't leave an image behind that no post points to
        await removeImage(uploaded);
        throw err;
      }
      await removeImage(result.removed_image);
      let followUpsReset = false;
      if (followUps && JSON.stringify(followUps) !== savedFollowUps) {
        try { followUpsReset = (await rpc<any>('social', 'save_followups', { p_post: result.post.id, p_items: followUps })).approval_reset; }
        catch (err: any) {
          setSaved(result.post);
          setFile(null);
          setKeepImage(Boolean(result.post.image_path));
          return setError(`The post is saved, but its follow-ups aren’t: ${err.message} Press Save to try again.`);
        }
      }
      if (result.approval_reset || followUpsReset) window.alert('You changed what was approved, so this post is back in draft. Send it for approval again.');
      onSaved(result.post);
      onClose();
    } catch (err: any) {
      setError(err.message);
    } finally {
      setBusy(false);
    }
  };

  const close = () => {
    if (saved) onSaved(saved);
    onClose();
  };

  return (
    <Modal title={post ? 'Edit post' : 'New post'} onClose={close}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name (only your team sees this)<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
          <label>Date and time<input type="datetime-local" value={form.scheduled_at} onChange={(e) => set('scheduled_at', e.target.value)} />
            <NextSlotButton postId={post?.id} onPick={(iso) => set('scheduled_at', toLocalInput(iso))} />
          </label>
          <label>Looked after by
            <select value={form.assigned_to} onChange={(e) => set('assigned_to', e.target.value)}>
              <option value="">No one yet</option>
              {overview.members.filter((member: any) => member.role !== 'viewer' || member.user_id === form.assigned_to)
                .map((member: any) => <option key={member.user_id} value={member.user_id}>{member.email}</option>)}
            </select>
          </label>
          <label>Campaign<input maxLength={100} list="social-campaigns" value={form.campaign} onChange={(e) => set('campaign', e.target.value)} /></label>
          <label>Tags (comma separated)<input value={form.tags} onChange={(e) => set('tags', e.target.value)} placeholder="launch, offers" /></label>
          <label>Link to share (optional)<input type="url" maxLength={500} placeholder="https://" value={form.link_url} onChange={(e) => set('link_url', e.target.value)} /></label>
        </div>
        <datalist id="social-campaigns">{overview.campaigns.map((name: string) => <option key={name} value={name} />)}</datalist>

        <h3 className="social-heading">Accounts and text</h3>
        {usable.length === 0 && <p className="muted">Add your accounts under Accounts first.</p>}
        {groups.length > 0 && (
          <div className="row-actions social-left" role="group" aria-label="Choose a group of accounts">
            {groups.map((group) => (
              <button key={group.id} type="button" className="small"
                onClick={() => setChosen([...new Set([...chosen, ...group.account_ids.filter((id) => usable.some((account) => account.id === id && account.is_active))])])}>{group.name}</button>
            ))}
          </div>
        )}
        <div className="social-accounts">
          {usable.map((account) => (
            <label key={account.id} className="check">
              <input type="checkbox" checked={chosen.includes(account.id)} onChange={() => toggle(account.id)} />
              <PlatformMark platform={account.platform} />{accountLabel(account)}{account.is_active ? '' : ' (turned off)'}
            </label>
          ))}
        </div>
        {chosen.map((accountId) => {
          const account = accounts.find((row) => row.id === accountId);
          if (!account) return null;
          return (
            <div key={accountId} className="social-target">
              <label><span style={{ display: 'inline-flex', gap: 6, alignItems: 'center' }}><PlatformMark platform={account.platform} />{accountLabel(account)}</span>
                <textarea rows={account.platform === 'x' ? 3 : 5} value={bodies[accountId] || ''}
                  onChange={(e) => setBodies({ ...bodies, [accountId]: e.target.value })} />
              </label>
              <div className="social-target-foot">
                <TextCounter platform={account.platform} body={bodies[accountId] || ''} link={form.link_url} image={hasImage} />
                {library.length > 0 && (
                  <select aria-label="Add from library" value="" onChange={(e) => addSnippet(accountId, e.target.value)} className="social-library-pick">
                    <option value="">Add from library…</option>
                    {library.map((row) => <option key={row.id} value={row.id}>{row.kind === 'hashtags' ? '# ' : ''}{row.name}</option>)}
                  </select>
                )}
                {chosen.length > 1 && <button type="button" className="link" onClick={() => copyToAll(accountId)}>Use this text for all</button>}
              </div>
            </div>
          );
        })}

        <h3 className="social-heading">Image (optional)</h3>
        {keepImage && post?.image_path && !file ? (
          <div className="social-image-row">
            <img src={imageUrl(post.image_path)} alt="" className="social-thumb" />
            <button type="button" onClick={() => setKeepImage(false)}>Remove image</button>
          </div>
        ) : (
          <input type="file" aria-label="Image" accept="image/jpeg,image/png,image/gif,image/webp" onChange={(e) => choose(e.target.files?.[0] || null)} />
        )}
        <p className="muted">JPEG, PNG, GIF or WebP up to 5 MB. Images are public to anyone who has the link, so platforms can show them.</p>

        {followUps && chosen.length > 0 && <FollowUpsEditor items={followUps} onChange={setFollowUps} platforms={chosen.map(platformOf)} />}
        <SocialPreview link={form.link_url} file={file} imageUrl={keepImage && post?.image_path ? imageUrl(post.image_path) : null}
          items={chosen.map((id) => accounts.find((account) => account.id === id)).filter(Boolean).map((account) => ({ id: account.id, platform: account.platform, handle: account.handle, body: bodies[account.id] || '' }))} />

        <label style={{ marginTop: 12 }}>Notes for the team<textarea rows={2} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        {post && overview.require_approval && !overview.is_manager && ['approved', 'scheduled'].includes(post.status) && (
          <p className="muted">Changing the text, image, link, date or follow-ups sends this post back to draft for approval again.</p>
        )}
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" type="submit" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={close} disabled={busy}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// One post: its text for each account, the steps to get it out, and recording the live links
type PublishState = { target_id: string; status: string; error: string | null; gave_up: boolean };
export function PostView({ post, overview, onClose, onEdit, onChanged }: {
  post: any; overview: any; onClose: () => void; onEdit: () => void; onChanged: () => void;
}) {
  const [links, setLinks] = useState<Record<string, string>>({});
  const [opened, setOpened] = useState<string | null>(null);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [comments, setComments] = useState<any[]>([]);
  const [comment, setComment] = useState('');
  const [repeat, setRepeat] = useState({ open: false, every: 'week', count: '4' });
  const [stats, setStats] = useState<Record<string, any>>({});
  const [connected, setConnected] = useState<string[]>([]);
  const [states, setStates] = useState<PublishState[]>([]);
  const approvalOn = overview.require_approval;

  useEffect(() => {
    rpc('social', 'connect_status', {}).then((all: any) => setConnected((all.connections || []).filter((c: any) => c.status === 'connected').map((c: any) => c.account_id))).catch(() => setConnected([]));
  }, []);
  const loadStates = () => rpc<PublishState[]>('social', 'publish_state', { p_post: post.id }).then(setStates).catch(() => setStates([]));
  useEffect(() => { loadStates(); }, [post]);
  const stateOf = (target: any) => states.find((state) => state.target_id === target.id);
  // Won't post by itself any more: it failed for good, or it went out and someone pressed "Undo posted"
  const byHand = (target: any) => !connected.includes(target.account_id) || Boolean(stateOf(target)?.gave_up) || stateOf(target)?.status === 'published';

  const loadComments = () =>
    api.get(`/api/social-media/posts/${post.id}/comments`).then(setComments).catch(() => setComments([]));

  useEffect(() => {
    loadComments();
  }, [post.id]);

  const { busy, run } = useSubmit();
  // act allows one action at a time
  const addComment = (event: FormEvent) => {
    event.preventDefault();
    if (!comment.trim()) return;
    act(async () => {
      await api.post(`/api/social-media/posts/${post.id}/comments`, { body: comment.trim() });
      setComment('');
      await loadComments();
    });
  };

  const removeComment = (commentId: number) => act(async () => {
    await api.delete(`/api/social-media/comments/${commentId}`);
    await loadComments();
  });

  const copy = (every: string | null, count: number) => act(async () => {
    const result = await api.post(`/api/social-media/posts/${post.id}/copy`, every ? { every, count } : {});
    setRepeat({ ...repeat, open: false });
    return result;
  }, every
    ? `Made ${count} repeat${count === 1 ? '' : 's'}. ${approvalOn && !overview.is_manager ? 'They are drafts to send for approval.' : ''}`
    : 'Copied. The copy is a draft with no date, under “No date yet”.');

  const statsFor = (target: any) => stats[target.id] || {
    likes: target.likes ?? '', comments: target.comments ?? '', shares: target.shares ?? '', clicks: target.clicks ?? '', views: target.views ?? ''
  };
  const saveStats = (target: any) => act(() => api.put(`/api/social-media/targets/${target.id}/stats`, statsFor(target)), 'Results saved.');
  const canEdit = overview.can_edit;
  const waiting = approvalOn && ['draft', 'needs_approval'].includes(post.status);

  // One action at a time, so a double click cannot repeat it
  const act = (work: () => Promise<any>, done?: string) => run(async () => {
    setError('');
    setNotice('');
    try {
      await work();
      if (done) toast.success(done.replace(/\.$/, ''));
      onChanged();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const submitLabel = approvalOn && !overview.is_manager ? 'Send for approval' : post.scheduled_at ? 'Schedule' : 'Mark ready';

  // The link carries the campaign (utm_ tags) so leads, contacts and chats it brings in are counted
  const postNow = async (target: any) => {
    setError('');
    const link = withTracking(post.link_url, target.platform, post.campaign);
    const body = post.link_url && link !== post.link_url ? (target.body || '').split(post.link_url).join(link) : target.body;
    try {
      await navigator.clipboard.writeText(body);
      toast.success('Text copied', { detail: `Paste it into ${PLATFORMS[target.platform]?.name || 'the platform'}, which just opened.` });
    } catch {
      setNotice('Copy the text yourself, then paste it on the platform.');
    }
    window.open(composeUrl(target.platform, body, link || null), '_blank', 'noopener');
    setOpened(target.id);
  };

  const sendBack = () => {
    const note = window.prompt('What needs changing? (optional)');
    if (note === null) return;
    act(() => api.post(`/api/social-media/posts/${post.id}/decide`, { approve: false, note }), 'Sent back to draft.');
  };

  const remove = () => run(async () => {
    if (!(await confirmDialog(`Delete “${post.title}”? This can’t be undone. Anything already on the platforms stays there.`))) return;
    setError('');
    try {
      const result = await api.delete(`/api/social-media/posts/${post.id}`);
      await removeImage(result.removed_image);
      onChanged();
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <Modal title={post.title} onClose={onClose}>
      <div className="stack">
        <div className="facts">
          <div><div className="stat-label">Status</div><span className={`badge ${statusClass(post.status)}`}>{statusLabel(post.status, approvalOn)}</span></div>
          <div><div className="stat-label">When</div>{formatWhen(post.scheduled_at)}</div>
          <div><div className="stat-label">Looked after by</div>{memberName(overview.members, post.assigned_to)}</div>
          <div><div className="stat-label">Campaign</div>{post.campaign || '—'}{post.tags?.length ? <div className="muted">{post.tags.map((tag: string) => `#${tag}`).join(' ')}</div> : null}</div>
        </div>
        {post.review_note && <p className="muted">Note from approval: {post.review_note}</p>}
        {post.notes && <p className="muted wrap">Notes: {post.notes}</p>}
        {post.link_url && <p>Link: <a href={post.link_url} target="_blank" rel="noopener noreferrer">{post.link_url}</a></p>}
        {post.link_url && post.campaign && withTracking(post.link_url, 'x', post.campaign) !== post.link_url && (
          <p className="muted">“Post now” adds the campaign to the link for each platform, so the Results view can count who it brings in.</p>
        )}
        {post.image_path && (
          <div className="social-image-row">
            <img src={imageUrl(post.image_path)} alt="" className="social-thumb" />
            <a href={imageUrl(post.image_path)} target="_blank" rel="noopener noreferrer" download>Open or download image</a>
          </div>
        )}

        {post.targets.some((target: any) => !target.posted_at && !byHand(target)) && (
          <p className="muted">{post.status === 'scheduled' ? 'Connected accounts post by themselves at this time.' : 'Connected accounts post by themselves once this is scheduled.'}</p>
        )}
        {post.targets.some((target: any) => !target.posted_at && byHand(target)) && (
          <p className="muted">For accounts that don’t post by themselves, “Post now” copies the text and opens the platform. Then paste the live post’s link to mark it as posted.</p>
        )}
        {waiting && <p className="muted">This post needs approval before it goes out.</p>}

        {post.targets.map((target: any) => (
          <div key={target.id} className="social-target">
            <div className="social-target-foot">
              <strong style={{ display: 'inline-flex', gap: 8, alignItems: 'center' }}><PlatformMark platform={target.platform} large />{accountLabel(target.account)}</strong>
              {target.posted_at ? <span className="badge posted">Posted</span> : <span className="badge">Not posted yet</span>}
            </div>
            <p className="social-body">{target.body || <span className="muted">No text</span>}</p>
            <TextCounter platform={target.platform} body={target.body} link={post.link_url} image={Boolean(post.image_path)} />
            {!target.posted_at && stateOf(target)?.error && <p className="error small">{stateOf(target)!.error}{stateOf(target)!.gave_up ? '' : ' We’ll try again by ourselves.'}</p>}
            {!target.posted_at && canEdit && stateOf(target)?.gave_up && connected.includes(target.account_id) && (
              <div className="row-actions social-left">
                <button type="button" onClick={() => act(async () => { await rpc('social', 'retry_publish', { p_target: target.id }); await loadStates(); }, 'We’ll try again in the next few minutes.')}>Try posting it again</button>
              </div>
            )}
            {target.posted_at ? (
              <>
                <div className="row-actions social-left">
                  {target.post_url && <a href={target.post_url} target="_blank" rel="noopener noreferrer">View live post</a>}
                  {canEdit && <button onClick={() => act(() => api.delete(`/api/social-media/targets/${target.id}/posted`))}>Undo posted</button>}
                </div>
                <div className="social-stats">
                  {STAT_FIELDS.map(([field, label]) => (
                    <label key={field}>{label}
                      <input inputMode="numeric" pattern="[0-9]*" maxLength={10} disabled={!canEdit} value={statsFor(target)[field]}
                        onChange={(e) => setStats({ ...stats, [target.id]: { ...statsFor(target), [field]: e.target.value.replace(/\D/g, '') } })} />
                    </label>
                  ))}
                  {canEdit && <button type="button" onClick={() => saveStats(target)}>Save results</button>}
                </div>
                <small className="muted">{target.stats_at ? `Results from the platform, last updated ${formatWhen(target.stats_at)}` : 'Type in the results from the platform to see your best times under Results.'}</small>
              </>
            ) : canEdit && !waiting && !byHand(target) ? (
              <small className="muted">{post.status === 'scheduled' ? `Posts by itself ${formatWhen(post.scheduled_at)}` : 'Schedule the post and it goes out by itself'}</small>
            ) : canEdit && !waiting ? (
              <>
                {opened === target.id && <p className="muted">{POST_HINT[target.platform]}</p>}
                <div className="social-mark">
                  <button className="primary" type="button" onClick={() => postNow(target)}>Post now</button>
                  <input type="url" aria-label="Live post link" placeholder="Paste the live post link" value={links[target.id] || ''}
                    onChange={(e) => setLinks({ ...links, [target.id]: e.target.value })} />
                  <button type="button" disabled={!links[target.id]}
                    onClick={() => act(() => api.post(`/api/social-media/targets/${target.id}/posted`, { post_url: links[target.id] }), 'Marked as posted.')}>
                    Mark as posted
                  </button>
                </div>
              </>
            ) : null}
          </div>
        ))}
        {post.targets.length === 0 && <p className="muted">No accounts chosen yet.</p>}

        <FollowUpsView postId={post.id} canEdit={canEdit} />

        <h3 className="social-heading">Comments</h3>
        {comments.length === 0 && <p className="muted">No comments yet. Use them to talk the post over before it’s approved.</p>}
        {comments.map((row) => (
          <div key={row.id} className="social-comment">
            <small className="muted">{memberName(overview.members, row.author_id)} · {formatWhen(row.created_at)}</small>
            <p className="social-body">{row.body}</p>
            {canEdit && (overview.is_manager || row.author_id === overview.me) && (
              <button type="button" className="link" onClick={() => removeComment(row.id)}>Remove</button>
            )}
          </div>
        ))}
        {canEdit && (
          <form onSubmit={addComment} className="social-comment-form">
            <textarea rows={2} maxLength={1000} placeholder="Write a comment for the team" value={comment} onChange={(e) => setComment(e.target.value)} aria-label="Comment" />
            <div><button type="submit" disabled={busy || !comment.trim()}>Add comment</button></div>
          </form>
        )}

        {canEdit && repeat.open && (
          <div className="social-repeat">
            <label>Repeat
              <select value={repeat.every} onChange={(e) => setRepeat({ ...repeat, every: e.target.value })}>
                <option value="day">Every day</option>
                <option value="week">Every week</option>
                <option value="month">Every month</option>
              </select>
            </label>
            <label>How many more times (1 to 12)
              <input type="number" min={1} max={12} value={repeat.count} onChange={(e) => setRepeat({ ...repeat, count: e.target.value })} />
            </label>
            <button className="primary" type="button" disabled={!post.scheduled_at}
              onClick={() => copy(repeat.every, Math.min(12, Math.max(1, Number(repeat.count) || 1)))}>Make repeats</button>
            <button type="button" onClick={() => setRepeat({ ...repeat, open: false })}>Cancel</button>
            {!post.scheduled_at && <small className="muted">Give the post a date first.</small>}
          </div>
        )}

        {error && <p className="error">{error}</p>}
        {notice && <p className="notice">{notice}</p>}
        <div className="form-actions social-actions">
          {canEdit && post.status !== 'posted' && <button onClick={onEdit}>Edit</button>}
          {canEdit && (post.status === 'draft' || (post.status === 'needs_approval' && !approvalOn)) && (
            <button className="primary" onClick={() => act(() => api.post(`/api/social-media/posts/${post.id}/submit`, {}),
              approvalOn && !overview.is_manager ? 'Sent for approval.' : 'Done.')}>
              {submitLabel}
            </button>
          )}
          {overview.is_manager && post.status === 'needs_approval' && approvalOn && (
            <>
              <button className="primary" onClick={() => act(() => api.post(`/api/social-media/posts/${post.id}/decide`, { approve: true }), 'Approved.')}>Approve</button>
              <button onClick={sendBack}>Send back</button>
            </>
          )}
          {canEdit && ['needs_approval', 'approved', 'scheduled'].includes(post.status) && (
            <button onClick={() => act(() => api.post(`/api/social-media/posts/${post.id}/draft`, {}), 'Back in draft.')}>Back to draft</button>
          )}
          {canEdit && <button onClick={() => copy(null, 1)}>Copy</button>}
          {canEdit && !repeat.open && <button onClick={() => setRepeat({ ...repeat, open: true })}>Repeat…</button>}
          {canEdit && <button disabled={busy} className="danger" onClick={remove}>Delete</button>}
          <button onClick={onClose}>Close</button>
        </div>
      </div>
    </Modal>
  );
}
