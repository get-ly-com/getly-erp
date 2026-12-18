import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import DiscussMessageList, { FoundMessage } from '@/components/DiscussMessageList';
import DiscussNav from '@/components/DiscussNav';
import { Home, channelTitle } from '@/components/DiscussParts';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import { rpc } from '@/lib/db';

// Search messages across every conversation you're in, with optional filters:
// from a person, in one conversation, with files, between dates. Latest 100 matches.

const FILTERS = ['q', 'from', 'in', 'files', 'after', 'before'] as const;
type Query = Partial<Record<(typeof FILTERS)[number], string>>;
const one = (v: unknown) => (typeof v === 'string' ? v : '');

export default function SearchMessages() {
  const router = useRouter();
  const asked: Query = Object.fromEntries(FILTERS.map((k) => [k, one(router.query[k])]));
  const askedKey = FILTERS.map((k) => asked[k]).join('|');
  const anything = FILTERS.some((k) => asked[k]);
  const [form, setForm] = useState<Query>({});
  const [home, setHome] = useState<Home | null>(null);
  const [list, setList] = useState<FoundMessage[] | null>(null);
  const [error, setError] = useState('');

  useEffect(() => { rpc<Home>('discuss', 'home').then(setHome).catch(() => undefined); }, []);
  useEffect(() => { setForm(asked); }, [askedKey]);

  const find = () => {
    if (!anything) { setList(null); return; }
    setList(null);
    rpc<FoundMessage[]>('discuss', 'search_filtered', {
      p_query: asked.q || '', p_channel: asked.in || null, p_from: asked.from || null,
      p_has_file: asked.files === '1', p_after: asked.after || null, p_before: asked.before || null
    }).then((l) => { setList(l || []); setError(''); }).catch((e) => setError(e.message));
  };
  useEffect(() => { if (router.isReady) find(); }, [askedKey, router.isReady]);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    const query = Object.fromEntries(Object.entries(form).map(([k, v]) => [k, String(v || '').trim()]).filter(([, v]) => v));
    router.replace({ pathname: router.pathname, query }, undefined, { shallow: true });
  };
  const set = (k: keyof Query, v: string) => setForm((cur) => ({ ...cur, [k]: v }));
  const people = new Map((home?.people || []).map((p) => [p.user_id, p]));
  const filled = FILTERS.some((k) => String(form[k] || '').trim());

  return (
    <AppShell>
      <Head><title>Search messages • Team chat • ErpJoy</title></Head>
      <div className="stack">
        <div className="page-head">
          <div>
            <h1>Search messages</h1>
            <p className="muted">Find something someone said in any channel or direct message you’re in.</p>
          </div>
        </div>
        <DiscussNav />
        <form className="card" onSubmit={submit} role="search" style={{ display: 'grid', gap: 10 }}>
          <div className="row" style={{ gap: 8 }}>
            <input type="search" autoFocus aria-label="Words to find" placeholder="For example: invoice March" value={form.q || ''} onChange={(e) => set('q', e.target.value)} style={{ flex: 1 }} />
            <button type="submit" className="primary" disabled={!filled}>Search</button>
          </div>
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
            <select aria-label="From" value={form.from || ''} onChange={(e) => set('from', e.target.value)}>
              <option value="">From anyone</option>
              {(home?.people || []).map((p) => <option key={p.user_id} value={p.user_id}>{p.user_id === home?.me ? `${p.name} (you)` : p.name}</option>)}
            </select>
            <select aria-label="In" value={form.in || ''} onChange={(e) => set('in', e.target.value)}>
              <option value="">In any conversation</option>
              {(home?.channels || []).map((c) => <option key={c.id} value={c.id}>{c.kind === 'channel' ? '#' : ''}{channelTitle(c, people, home!.me)}</option>)}
            </select>
            <label style={{ display: 'flex', gap: 6, alignItems: 'center' }}><input type="checkbox" checked={form.files === '1'} onChange={(e) => set('files', e.target.checked ? '1' : '')} /> Has files</label>
            <label style={{ display: 'flex', gap: 6, alignItems: 'center' }}>From <input type="date" aria-label="On or after" value={form.after || ''} onChange={(e) => set('after', e.target.value)} /></label>
            <label style={{ display: 'flex', gap: 6, alignItems: 'center' }}>to <input type="date" aria-label="On or before" value={form.before || ''} onChange={(e) => set('before', e.target.value)} /></label>
            {filled && <button type="button" className="link small" onClick={() => { setForm({}); router.replace({ pathname: router.pathname }, undefined, { shallow: true }); }}>Clear</button>}
          </div>
        </form>
        {error && <ErrorNotice title="Search didn’t work" message={error} onRetry={find} />}
        {!error && anything && !list && <div role="status" aria-label="Searching"><Skeleton height={64} /><Skeleton height={64} /></div>}
        {list?.length === 0 && <div className="card"><EmptyState icon="search" title="Nothing found" line="Try fewer words or filters, or the start of a word. Only conversations you’re in are searched." /></div>}
        {!!list?.length && (
          <>
            <p className="muted small" aria-live="polite">{list.length === 100 ? 'Showing the latest 100 matches. Add a word or filter to narrow it down.' : `${list.length} ${list.length === 1 ? 'match' : 'matches'}`}</p>
            <DiscussMessageList messages={list} highlight={asked.q} />
          </>
        )}
      </div>
    </AppShell>
  );
}
