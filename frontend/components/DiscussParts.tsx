import { FormEvent, Fragment, ReactNode, useEffect, useMemo, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { Avatar } from '@/components/ProjectForms';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/discuss.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Shared by the Team chat page: the shapes the database sends, small helpers and the dialogs.
// Every call goes to a discuss.* database function, which checks membership itself.

export type Reaction = { emoji: string; count: number; users: string[]; mine: boolean };
export type Message = {
  id: number; channel_id: string; parent_id: number | null; user_id: string | null; kind: 'text' | 'system' | string;
  body: string; attachments: any[]; mentions: string[]; client_id: string | null; created_at: string;
  edited_at: string | null; deleted: boolean; pinned: boolean; pinned_by: string | null; reply_count: number; last_reply_at?: string | null; seq: number;
  reactions: Reaction[];
  forwarded?: Forwarded | null; poll?: Poll | null;
  links?: { kind: 'task' | 'record'; ref: string; title: string; link: string }[] | null;
  // Only on messages still on their way
  pending?: boolean; failed?: boolean;
};
export type Channel = {
  id: string; kind: 'channel' | 'dm' | 'group'; name: string | null; topic: string; is_private: boolean; is_default: boolean;
  archived: boolean; created_by: string; created_at: string; last_message_at: string | null; last_message_id: number | null;
  my_role: string; muted: boolean; last_read_id: number; member_count: number; member_ids: string[]; unread: number; mentions: number;
};
export type Forwarded = {
  message_id: number; channel_id: string; parent_id: number | null; channel_kind: string; channel_name: string | null;
  user_id: string | null; author: string; body: string; files: number; created_at: string;
};
export type Poll = {
  question: string; multi: boolean; closed: boolean; voters: number;
  options: { text: string; votes: number; users: string[]; mine: boolean }[];
};
export type Person = { user_id: string; name: string; email: string; role: string; presence: string; last_seen_at: string | null; dnd: boolean;
  status_text?: string | null; status_emoji?: string | null; status_until?: string | null };
export type Home = { me: string; role: string; seq: number; channels: Channel[]; people: Person[]; settings: any };

// Shapes the shared icon set doesn't have yet. Same 24 grid and stroke as components/Icon.
const GLYPHS: Record<string, string> = {
  hash: 'M5 9h15M4 15h15M10 3L8 21M16 3l-2 18',
  lock: 'M6 11h12a1 1 0 0 1 1 1v8a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1v-8a1 1 0 0 1 1-1zM8 11V7a4 4 0 0 1 8 0v4',
  pin: 'M9 4h6l-1 6 3 3v2H7v-2l3-3zM12 15v6',
  smile: 'M12 21a9 9 0 1 0 0-18a9 9 0 1 0 0 18zM8.5 14.5c.9 1.2 2.1 1.8 3.5 1.8s2.6-.6 3.5-1.8M9 9.5h.01M15 9.5h.01',
  pencil: 'M4 20h4L19 9l-4-4L4 16zM13.5 6.5l4 4',
  trash: 'M4 7h16M10 11v6M14 11v6M6 7l1 13h10l1-13M9 7V4h6v3',
  send: 'M4 12l16-8-6 16-2.5-6.5zM11.5 13.5L20 4',
  mute: 'M4 10v4h3l5 4V6L7 10zM16 9l5 6M21 9l-5 6',
  clip: 'M20 11.5l-7.8 7.8a5 5 0 0 1-7.1-7.1l8.5-8.5a3.3 3.3 0 0 1 4.7 4.7l-8.5 8.5a1.7 1.7 0 0 1-2.4-2.4l7.8-7.8',
  thread: 'M4 5h16v10H9l-5 4zM8 9h8M8 12h5',
  forward: 'M14 5l6 6-6 6M20 11H9a5 5 0 0 0-5 5v3',
  task: 'M9 11l3 3 8-8M20 12v7a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h11',
  poll: 'M5 20V10M12 20V4M19 20v-7',
  clock: 'M12 21a9 9 0 1 0 0-18a9 9 0 1 0 0 18zM12 7v5l3 2',
  bookmark: 'M6.5 4h11a.5.5 0 0 1 .5.5V21l-6-4.2L6 21V4.5a.5.5 0 0 1 .5-.5z',
  bookmarkFilled: 'M6.5 4h11a.5.5 0 0 1 .5.5V21l-6-4.2L6 21V4.5a.5.5 0 0 1 .5-.5z',
  people: 'M9 11a3.5 3.5 0 1 0 0-7a3.5 3.5 0 1 0 0 7zM2.5 20c.6-3.4 3.2-5.5 6.5-5.5s5.9 2.1 6.5 5.5M16 4.3a3.5 3.5 0 0 1 0 6.4M18.5 14.8c1.7.8 2.8 2.6 3 5.2'
};

export function Glyph({ name, size = 16 }: { name: string; size?: number }) {
  return (
    <svg className="icon" width={size} height={size} viewBox="0 0 24 24" fill={name.endsWith('Filled') ? 'currentColor' : 'none'} stroke="currentColor" strokeWidth="1.8"
      strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d={GLYPHS[name]} /></svg>
  );
}

export const QUICK_EMOJI = ['👍', '❤️', '😂', '🎉', '👀', '🙏', '✅'];

export const nameOf = (people: Map<string, Person>, id: string | null | undefined) =>
  (id && people.get(id)?.name) || 'Someone';

// What a conversation is called in the list and the header
export const channelTitle = (channel: Channel, people: Map<string, Person>, me: string) => {
  if (channel.kind === 'channel') return channel.name || 'channel';
  const others = channel.member_ids.filter((id) => id !== me);
  return others.length ? others.map((id) => nameOf(people, id)).join(', ') : 'Just you';
};

const dayKey = (iso: string) => new Date(iso).toDateString();
export const sameDay = (a: string, b: string) => dayKey(a) === dayKey(b);

export const dayLabel = (iso: string) => {
  const date = new Date(iso);
  const now = new Date();
  const yesterday = new Date(now);
  yesterday.setDate(now.getDate() - 1);
  if (date.toDateString() === now.toDateString()) return 'Today';
  if (date.toDateString() === yesterday.toDateString()) return 'Yesterday';
  const withinWeek = now.getTime() - date.getTime() < 6 * 86400000;
  return date.toLocaleDateString(undefined, withinWeek
    ? { weekday: 'long', month: 'long', day: 'numeric' }
    : { weekday: 'short', month: 'short', day: 'numeric', year: date.getFullYear() === now.getFullYear() ? undefined : 'numeric' });
};

export const timeLabel = (iso: string) => new Date(iso).toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' });
export const fullTime = (iso: string) => new Date(iso).toLocaleString(undefined, { dateStyle: 'full', timeStyle: 'short' });

// Mentions travel as <@user id> and <!channel>; people type and read them as @Name
export const toDisplay = (body: string, people: Map<string, Person>) =>
  body.replace(/<@([0-9a-f-]{36})>/g, (_, id) => `@${nameOf(people, id)}`).replace(/<!channel>/g, '@channel');

export const toWire = (text: string, people: Person[]) => {
  let out = text.replace(/(^|\s)@(channel|everyone|here)\b/gi, '$1<!channel>');
  // Longest names first, so "@Sam Lee" wins over "@Sam"
  [...people].sort((a, b) => b.name.length - a.name.length).forEach((person) => {
    out = out.split(`@${person.name}`).join(`<@${person.user_id}>`);
  });
  return out;
};

// The message text with mentions and links picked out; everything else stays plain text
export function Body({ body, people, me }: { body: string; people: Map<string, Person>; me: string }) {
  const parts: ReactNode[] = [];
  const pattern = /<@([0-9a-f-]{36})>|<!channel>|(https?:\/\/[^\s<]+[^\s<.,:;"')\]!?])/g;
  let last = 0;
  let match: RegExpExecArray | null;
  while ((match = pattern.exec(body))) {
    if (match.index > last) parts.push(body.slice(last, match.index));
    if (match[2]) {
      parts.push(<a key={match.index} href={match[2]} target="_blank" rel="noopener noreferrer">{match[2]}</a>);
    } else {
      const id = match[1];
      const self = !id || id === me;
      parts.push(<span key={match.index} className={`${s.mention} ${self ? s.mentionMe : ''}`}>@{id ? nameOf(people, id) : 'channel'}</span>);
    }
    last = pattern.lastIndex;
  }
  if (last < body.length) parts.push(body.slice(last));
  return <>{parts.map((part, i) => <Fragment key={i}>{part}</Fragment>)}</>;
}

// ---------- Browse channels ----------

export function BrowseChannels({ onClose, onOpen, onCreate }: { onClose: () => void; onOpen: (id: string) => void; onCreate: () => void }) {
  const [list, setList] = useState<any[] | null>(null);
  const [query, setQuery] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    rpc<any[]>('discuss', 'browse_channels').then(setList).catch((err) => setError(err.message));
  }, []);

  const shown = useMemo(() => {
    const q = query.trim().toLowerCase().replace(/^#/, '');
    return (list || []).filter((row) => !q || row.name.includes(q) || (row.topic || '').toLowerCase().includes(q));
  }, [list, query]);

  const join = (row: any) => run(async () => {
    try {
      await rpc('discuss', 'join_channel', { p_channel: row.id });
      toast.success(`You joined #${row.name}`);
      onOpen(row.id);
    } catch (err: any) {
      toast.error('Could not join the channel', { detail: err.message });
    }
  });

  return (
    <Modal title="Browse channels" onClose={onClose}>
      <div className={s.browseTop}>
        <input type="search" autoFocus aria-label="Search channels" placeholder="Search by name or topic" value={query} onChange={(e) => setQuery(e.target.value)} />
        <button type="button" onClick={onCreate}><Icon name="plus" size={15} /> New channel</button>
      </div>
      <ErrorNotice message={error} />
      {!list && !error && <p className="muted">Loading channels…</p>}
      {list && shown.length === 0 && (
        <EmptyState compact icon="search" title={query ? 'No channels match' : 'No channels yet'}
          line={query ? 'Try another word, or start the channel yourself.' : 'Start one for a team, a project or a topic.'}
          action={{ label: 'New channel', onClick: onCreate }} />
      )}
      <ul className={s.browseList}>
        {shown.map((row) => (
          <li key={row.id} className={s.browseRow}>
            <div style={{ minWidth: 0 }}>
              <div className={s.browseName}><Glyph name="hash" size={14} />{row.name}{row.archived && <span className="badge">Archived</span>}</div>
              <div className={s.browseMeta}>
                {row.member_count} {row.member_count === 1 ? 'member' : 'members'}
                {row.topic ? ` · ${row.topic}` : ''}
              </div>
            </div>
            {row.joined
              ? <button type="button" className="small" onClick={() => onOpen(row.id)}>Open</button>
              : <button type="button" className="small primary" disabled={busy || row.archived} onClick={() => join(row)}>Join</button>}
          </li>
        ))}
      </ul>
      <div className="form-actions"><button type="button" onClick={onClose}>Close</button></div>
    </Modal>
  );
}

// ---------- New channel ----------

const cleanName = (value: string) => value.toLowerCase().replace(/^#+/, '').replace(/[^a-z0-9_-]+/g, '-').replace(/-{2,}/g, '-').slice(0, 40);

export function NewChannel({ people, me, onClose, onCreated }: { people: Person[]; me: string; onClose: () => void; onCreated: (channel: Channel) => void }) {
  const [name, setName] = useState('');
  const [topic, setTopic] = useState('');
  const [isPrivate, setPrivate] = useState(false);
  const [members, setMembers] = useState<string[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const others = people.filter((p) => p.user_id !== me);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const channel = await rpc<Channel>('discuss', 'create_channel', {
          p_name: name.replace(/-+$/, ''), p_topic: topic, p_private: isPrivate, p_members: members
        });
        toast.success(`#${channel.name} is ready`, { detail: members.length ? `${members.length} added` : 'Invite people any time' });
        onCreated(channel);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="New channel" onClose={onClose}>
      <form onSubmit={submit} className="stack">
        <label>
          Name
          <span className={s.prefixed}>
            <span aria-hidden="true">#</span>
            <input required autoFocus maxLength={40} placeholder="e.g. warehouse" value={name} onChange={(e) => setName(cleanName(e.target.value))} />
          </span>
          <span className="muted" style={{ fontWeight: 400 }}>Lowercase letters, numbers and dashes.</span>
        </label>
        <label>What is it about? <span className="muted" style={{ fontWeight: 400 }}>(optional)</span>
          <input maxLength={250} placeholder="e.g. Deliveries, stock and shipping" value={topic} onChange={(e) => setTopic(e.target.value)} />
        </label>
        <label className="check" style={{ marginTop: 0 }}>
          <input type="checkbox" checked={isPrivate} onChange={(e) => setPrivate(e.target.checked)} />
          <span><Glyph name="lock" size={14} /> Private: only people you invite can find and read it</span>
        </label>
        {others.length > 0 && (
          <fieldset className={s.fieldset}>
            <legend>Add people</legend>
            <PeoplePicker people={others} picked={members} onChange={setMembers} />
          </fieldset>
        )}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy || !name.replace(/-/g, '')}>{busy ? 'Creating…' : 'Create channel'}</button>
        </div>
      </form>
    </Modal>
  );
}

function PeoplePicker({ people, picked, onChange }: { people: Person[]; picked: string[]; onChange: (ids: string[]) => void }) {
  const toggle = (id: string) => onChange(picked.includes(id) ? picked.filter((x) => x !== id) : [...picked, id]);
  return (
    <div className={s.chips}>
      {people.map((person) => (
        <button key={person.user_id} type="button" className={s.personChip} aria-pressed={picked.includes(person.user_id)} onClick={() => toggle(person.user_id)}>
          <Avatar name={person.name} size={22} />{person.name}
        </button>
      ))}
    </div>
  );
}

// ---------- New direct message ----------

export function NewDirect({ people, me, onClose, onOpened }: { people: Person[]; me: string; onClose: () => void; onOpened: (channel: Channel) => void }) {
  const [picked, setPicked] = useState<string[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const others = people.filter((p) => p.user_id !== me);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        onOpened(await rpc<Channel>('discuss', 'open_dm', { p_users: picked }));
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="New message" onClose={onClose}>
      {others.length === 0 ? (
        <>
          <EmptyState compact icon="team" title="No teammates yet"
            line="Invite people to your company, then you can message them here."
            action={{ label: 'Invite your team', href: '/dashboard/team' }} />
          <div className="form-actions"><button type="button" onClick={onClose}>Close</button></div>
        </>
      ) : (
        <form onSubmit={submit} className="stack">
          <p className="muted" style={{ margin: 0 }}>Pick one person for a direct message, or up to eight for a group.</p>
          <PeoplePicker people={others} picked={picked} onChange={setPicked} />
          <ErrorNotice message={error} />
          <div className="form-actions">
            <button type="button" onClick={onClose}>Cancel</button>
            <button className="primary" disabled={busy || !picked.length || picked.length > 8}>Start conversation</button>
          </div>
        </form>
      )}
    </Modal>
  );
}

// ---------- Conversation details ----------

export function ChannelDetails({ channel, title, people, me, companyRole, onClose, onChanged, onLeft }: {
  channel: Channel; title: string; people: Map<string, Person>; me: string; companyRole: string;
  onClose: () => void; onChanged: () => Promise<void> | void; onLeft: () => void;
}) {
  const isChannel = channel.kind === 'channel';
  const canManage = channel.my_role === 'admin' || companyRole === 'owner' || companyRole === 'admin';
  const [name, setName] = useState(channel.name || '');
  const [topic, setTopic] = useState(channel.topic || '');
  const [members, setMembers] = useState<any[] | null>(null);
  const [adding, setAdding] = useState<string[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const loadMembers = () => rpc<any[]>('discuss', 'channel_members', { p_channel: channel.id }).then(setMembers).catch(() => setMembers([]));
  useEffect(() => { loadMembers(); }, [channel.id]);

  const call = (fn: string, params: Record<string, unknown>, done: string, after?: () => void) => run(async () => {
    try {
      await rpc('discuss', fn, { p_channel: channel.id, ...params });
      toast.success(done);
      setError('');
      await onChanged();
      after?.();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const save = (event: FormEvent) => {
    event.preventDefault();
    call('update_channel', { p_name: isChannel && canManage ? name : null, p_topic: topic }, 'Saved');
  };

  const inIt = new Set((members || []).map((m) => m.user_id));
  const invitable = Array.from(people.values()).filter((p) => !inIt.has(p.user_id));

  return (
    <Modal title={isChannel ? `#${channel.name}` : title} onClose={onClose}>
      <div className="stack">
        {isChannel && !channel.archived && (
          <form onSubmit={save} className="stack">
            <label>Name
              <span className={s.prefixed}><span aria-hidden="true">#</span>
                <input maxLength={40} value={name} disabled={!canManage || channel.is_default} onChange={(e) => setName(cleanName(e.target.value))} />
              </span>
            </label>
            <label>Topic<input maxLength={250} value={topic} placeholder="Add a topic so people know what goes here" onChange={(e) => setTopic(e.target.value)} /></label>
            <div><button disabled={busy || (name === channel.name && topic === channel.topic)}>Save changes</button></div>
          </form>
        )}

        <section className={s.detailSection} aria-label="Members">
          <h3>{channel.member_count} {channel.member_count === 1 ? 'member' : 'members'}</h3>
          <ul className={s.memberList}>
            {(members || []).map((m) => (
              <li key={m.user_id}>
                <Avatar name={nameOf(people, m.user_id)} size={26} />
                <span style={{ flex: 1, minWidth: 0 }}>{nameOf(people, m.user_id)}{m.user_id === me ? ' (you)' : ''}</span>
                {m.role === 'admin' && <span className="badge">Channel admin</span>}
                {isChannel && canManage && m.user_id !== me && !channel.is_default && (
                  <button type="button" className="small ghost" disabled={busy}
                    aria-label={`Remove ${nameOf(people, m.user_id)} from this channel`}
                    onClick={async () => { if ((await confirmDialog(`Remove ${nameOf(people, m.user_id)} from #${channel.name}? They can be added back later.`))) call('remove_member', { p_user: m.user_id }, `${nameOf(people, m.user_id)} removed`, loadMembers); }}>Remove</button>
                )}
              </li>
            ))}
          </ul>
          {channel.kind !== 'dm' && !channel.archived && invitable.length > 0 && (
            <div className="stack" style={{ gap: 8 }}>
              <span className="muted">Add people</span>
              <PeoplePicker people={invitable} picked={adding} onChange={setAdding} />
              {adding.length > 0 && (
                <div><button type="button" className="primary small" disabled={busy}
                  onClick={() => call('add_members', { p_users: adding }, `${adding.length} added`, () => { setAdding([]); loadMembers(); })}>Add {adding.length}</button></div>
              )}
            </div>
          )}
        </section>

        <section className={s.detailSection} aria-label="Settings">
          <label className="check" style={{ marginTop: 0 }}>
            <input type="checkbox" checked={channel.muted} disabled={busy}
              onChange={(e) => call('set_mute', { p_muted: e.target.checked }, e.target.checked ? 'Muted. It won’t count as unread.' : 'Unmuted')} />
            Mute this conversation
          </label>
        </section>

        <ErrorNotice message={error} />

        <div className="form-actions" style={{ justifyContent: 'space-between' }}>
          <span style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            {!channel.is_default && channel.kind !== 'dm' && (
              <button type="button" className="danger" disabled={busy}
                onClick={async () => { if ((await confirmDialog(isChannel ? `Leave #${channel.name}?${channel.is_private ? ' It is private, so you will need an invite to come back.' : ''}` : 'Leave this conversation?'))) call('leave_channel', {}, isChannel ? `You left #${channel.name}` : 'You left the conversation', onLeft); }}>Leave</button>
            )}
            {isChannel && !channel.is_default && canManage && (
              <button type="button" disabled={busy}
                onClick={async () => { if (channel.archived || (await confirmDialog(`Archive #${channel.name}? Nobody can post in it until it is unarchived.`))) call('archive_channel', { p_archive: !channel.archived }, channel.archived ? 'Channel brought back' : 'Channel archived'); }}>
                {channel.archived ? 'Unarchive' : 'Archive'}
              </button>
            )}
          </span>
          <button type="button" onClick={onClose}>Done</button>
        </div>
      </div>
    </Modal>
  );
}
