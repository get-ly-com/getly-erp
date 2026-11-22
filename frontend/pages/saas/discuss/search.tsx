import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import DiscussMessageList, { FoundMessage } from '@/components/DiscussMessageList';
import DiscussNav from '@/components/DiscussNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import { rpc } from '@/lib/db';

// Search the words in messages across every conversation you're in (latest 50 matches).

export default function SearchMessages() {
  const router = useRouter();
  const asked = typeof router.query.q === 'string' ? router.query.q : '';
  const [text, setText] = useState('');
  const [list, setList] = useState<FoundMessage[] | null>(null);
  const [error, setError] = useState('');

  useEffect(() => { setText(asked); }, [asked]);
  const find = () => {
    if (!asked.trim()) { setList(null); return; }
    setList(null);
    rpc<FoundMessage[]>('discuss', 'search', { p_query: asked, p_channel: null })
      .then((l) => { setList(l || []); setError(''); }).catch((e) => setError(e.message));
  };
  useEffect(() => { if (router.isReady) find(); }, [asked, router.isReady]);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    router.replace({ pathname: router.pathname, query: text.trim() ? { q: text.trim() } : {} }, undefined, { shallow: true });
  };

  return (
    <AppShell>
      <Head><title>Search messages • Team chat • Get-ly</title></Head>
      <div className="stack">
        <div className="page-head">
          <div>
            <h1>Search messages</h1>
            <p className="muted">Find something someone said in any channel or direct message you’re in.</p>
          </div>
        </div>
        <DiscussNav />
        <form className="card row" onSubmit={submit} role="search" style={{ gap: 8 }}>
          <input type="search" autoFocus aria-label="Words to find" placeholder="For example: invoice March" value={text} onChange={(e) => setText(e.target.value)} style={{ flex: 1 }} />
          <button type="submit" className="primary" disabled={!text.trim()}>Search</button>
        </form>
        {error && <ErrorNotice title="Search didn’t work" message={error} onRetry={find} />}
        {!error && asked && !list && <div role="status" aria-label="Searching"><Skeleton height={64} /><Skeleton height={64} /></div>}
        {list?.length === 0 && <div className="card"><EmptyState icon="search" title={`Nothing found for “${asked}”`} line="Try fewer words, or the start of a word. Only conversations you’re in are searched." /></div>}
        {!!list?.length && (
          <>
            <p className="muted small" aria-live="polite">{list.length === 50 ? 'Showing the latest 50 matches. Add a word to narrow it down.' : `${list.length} ${list.length === 1 ? 'match' : 'matches'}`}</p>
            <DiscussMessageList messages={list} highlight={asked} />
          </>
        )}
      </div>
    </AppShell>
  );
}
