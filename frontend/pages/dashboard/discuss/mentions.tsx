import Head from 'next/head';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import DiscussMessageList, { FoundMessage } from '@/components/DiscussMessageList';
import DiscussNav from '@/components/DiscussNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import { rpc } from '@/lib/db';

// Every message that @mentions you, newest first, from conversations you're in.

export default function Mentions() {
  const [list, setList] = useState<FoundMessage[] | null>(null);
  const [error, setError] = useState('');
  const load = () => rpc<FoundMessage[]>('discuss', 'my_mentions').then((l) => { setList(l || []); setError(''); }).catch((e) => setError(e.message));
  useEffect(() => { load(); }, []);

  return (
    <AppShell>
      <Head><title>Mentions • Team chat • Get-ly</title></Head>
      <div className="stack">
        <div className="page-head">
          <div>
            <h1>Mentions</h1>
            <p className="muted">Messages where someone @mentioned you. Open one to reply in the conversation.</p>
          </div>
        </div>
        <DiscussNav />
        {error && <ErrorNotice title="Mentions didn’t load" message={error} onRetry={load} />}
        {!error && !list && <div role="status" aria-label="Loading mentions"><Skeleton height={64} /><Skeleton height={64} /></div>}
        {list?.length === 0 && <div className="card"><EmptyState icon="discuss" title="No mentions yet" line="When someone types @ and your name in a message, it shows here." /></div>}
        {!!list?.length && <DiscussMessageList messages={list} />}
      </div>
    </AppShell>
  );
}
