import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import DiscussNav from '@/components/DiscussNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Everyone in the company: who's online, who's on do-not-disturb, and a button to message them.

type Person = { user_id: string; name: string; email: string; role: string; presence: string; last_seen_at: string | null; dnd: boolean; status_text?: string | null; status_emoji?: string | null };

const seen = (p: Person) => {
  if (p.presence === 'online') return 'Online';
  if (p.presence === 'away') return 'Away';
  if (!p.last_seen_at) return 'Not active yet';
  const mins = Math.round((Date.now() - new Date(p.last_seen_at).getTime()) / 60000);
  if (mins < 60) return `Seen ${mins} min ago`;
  if (mins < 60 * 24) return `Seen ${Math.round(mins / 60)} h ago`;
  return `Seen ${new Date(p.last_seen_at).toLocaleDateString(undefined, { day: 'numeric', month: 'short' })}`;
};

const DOT: Record<string, string> = { online: '#16a34a', away: '#f59e0b', offline: '#9ca3af' };

export default function People() {
  return <AppShell><PeopleApp /></AppShell>;
}

function PeopleApp() {
  const router = useRouter();
  const account = useAccount();
  const myEmail = account?.me.user.email;
  const [people, setPeople] = useState<Person[] | null>(null);
  const [error, setError] = useState('');
  const [filter, setFilter] = useState('');
  const { busy, run } = useSubmit();

  const load = () => rpc<Person[]>('discuss', 'directory').then((l) => { setPeople(l || []); setError(''); }).catch((e) => setError(e.message));
  useEffect(() => { load(); }, []);

  const shown = useMemo(() => {
    const n = filter.trim().toLowerCase();
    return (people || []).filter((p) => !n || [p.name, p.email, p.role].some((v) => String(v || '').toLowerCase().includes(n)));
  }, [people, filter]);
  const online = (people || []).filter((p) => p.presence === 'online').length;

  const message = (p: Person) => run(async () => {
    try {
      const channel = await rpc<{ id: string }>('discuss', 'open_dm', { p_users: [p.user_id] });
      router.push(`/dashboard/discuss?c=${channel.id}`);
    } catch (err: any) { toast.error('Couldn’t open the conversation', { detail: err.message }); }
  });

  return (
    <>
      <Head><title>People • Team chat • ErpJoy</title></Head>
      <div className="stack">
        <div className="page-head">
          <div>
            <h1>People</h1>
            <p className="muted">{people ? `${people.length} ${people.length === 1 ? 'person' : 'people'} in your company · ${online} online now` : 'Everyone in your company'}</p>
          </div>
        </div>
        <DiscussNav />
        {error && <ErrorNotice title="People didn’t load" message={error} onRetry={load} />}
        {!error && !people && <div role="status" aria-label="Loading people"><Skeleton height={56} /><Skeleton height={56} /></div>}
        {!!people?.length && (
          <input type="search" aria-label="Find a person" placeholder="Find by name, email or role" value={filter} onChange={(e) => setFilter(e.target.value)} />
        )}
        {people && shown.length === 0 && <div className="card"><EmptyState icon="search" title={filter ? 'Nobody matches' : 'Nobody here yet'} line={filter ? 'Try part of their name or email.' : 'Invite your team from Setup → Team.'} /></div>}
        {shown.length > 0 && (
          <ul className="card" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
            {shown.map((p) => (
              <li key={p.user_id} style={{ display: 'flex', alignItems: 'center', gap: 12, padding: '12px 16px', borderBottom: '1px solid var(--border, #e5e7eb)', flexWrap: 'wrap' }}>
                <span aria-hidden="true" style={{ width: 10, height: 10, borderRadius: 5, background: DOT[p.presence] || DOT.offline, flex: 'none' }} />
                <div style={{ flex: 1, minWidth: 180 }}>
                  <strong>{p.name}</strong>{p.email === myEmail && <span className="muted"> (you)</span>}
                  <div className="muted small">{[p.role, p.email].filter(Boolean).join(' · ')}</div>
                </div>
                <span className="muted small">{seen(p)}{p.dnd ? ' · Alerts paused' : ''}</span>
                {(p.status_text || p.status_emoji) && <span className="small">{p.status_emoji} {p.status_text}</span>}
                {p.email !== myEmail && <button type="button" className="small" disabled={busy} onClick={() => message(p)} aria-label={`Message ${p.name}`}>Message</button>}
              </li>
            ))}
          </ul>
        )}
      </div>
    </>
  );
}
