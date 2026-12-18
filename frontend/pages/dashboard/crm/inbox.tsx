import { useCallback, useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import ErrorNotice from '@/components/ErrorNotice';
import NewTag from '@/components/NewTag';
import { SkeletonTable } from '@/components/Skeleton';
import ContactPanel from '@/components/inbox/ContactPanel';
import InboxList from '@/components/inbox/InboxList';
import ThreadView from '@/components/inbox/ThreadView';
import s from '@/components/inbox/inbox.module.css';
import { Filters, InboxPage, InboxRow, PAGE_SIZE, listInbox } from '@/lib/crmInbox';
import useSubmit from '@/lib/useSubmit';

// One inbox for every channel (migration 8451): website chat, WhatsApp, the shared email inbox, social messages, and
// WhatsApp / SMS campaign sends (read only). Replies go through each channel's own existing sender.

const START: Filters = { channel: '', status: 'open', assigned: 'all', search: '' };
const SEARCH_DELAY_MS = 350;

export default function CrmInbox() {
  return <AppShell><InboxApp /></AppShell>;
}

function InboxApp() {
  const [filters, setFilters] = useState<Filters>(START);
  const [page, setPage] = useState<InboxPage | null>(null);
  const [selected, setSelected] = useState<InboxRow | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const latest = useRef(0);

  const load = useCallback(async (f: Filters) => {
    const ticket = ++latest.current;
    try {
      const next = await listInbox(f, 0);
      if (ticket !== latest.current) return;
      setPage(next); setError('');
      // Keep the open conversation in step with the list (status, assignee)
      setSelected((cur) => (cur ? next.rows.find((r) => r.id === cur.id && r.channel === cur.channel) || cur : cur));
    } catch (err: any) {
      if (ticket === latest.current) setError(err.message);
    }
  }, []);

  useEffect(() => {
    const timer = setTimeout(() => load(filters), filters.search ? SEARCH_DELAY_MS : 0);
    return () => clearTimeout(timer);
  }, [filters, load]);

  const more = () => run(async () => {
    if (!page) return;
    try {
      const next = await listInbox(filters, page.rows.length);
      setPage({ ...next, rows: [...page.rows, ...next.rows] });
    } catch (err: any) { setError(err.message); }
  });

  const head = (
    <div className="page-head"><div>
      <h1><NewTag />Inbox</h1>
      <p className="muted">Every customer conversation in one place: website chat, WhatsApp, email and social. Reply, assign and
        close from here, and see who the customer is in your CRM.</p>
    </div></div>
  );
  if (error && !page) return <div className="stack"><CrmNav />{head}<ErrorNotice title="The inbox didn’t load" message={error} onRetry={() => load(filters)} /></div>;
  if (!page) return <div className="stack"><CrmNav />{head}<SkeletonTable rows={6} columns={3} /></div>;

  const totalUnread = Object.values(page.unread).reduce((sum, n) => sum + (n || 0), 0);
  return (
    <div className="stack">
      <CrmNav />
      {head}
      {error && <ErrorNotice title="Something didn’t load" message={error} onRetry={() => load(filters)} />}
      <p className="muted small">{totalUnread > 0 ? `${totalUnread} unread across all channels.` : 'Nothing unread.'}
        {' '}Showing up to {PAGE_SIZE} at a time, newest first.</p>
      <div className={s.layout}>
        <InboxList rows={page.rows} filters={filters} unread={page.unread} selectedId={selected?.id || null} hasMore={page.has_more}
          busy={busy} onFilters={setFilters} onSelect={setSelected} onMore={more} />
        {selected ? (
          <>
            <ThreadView row={selected} team={page.team} onChanged={() => load(filters)} />
            <ContactPanel row={selected} />
          </>
        ) : (
          <section className="card"><p className="muted">Pick a conversation on the left to read and reply.</p></section>
        )}
      </div>
    </div>
  );
}
