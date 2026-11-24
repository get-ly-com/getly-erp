import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ChatNav, { stars, timeText } from '@/components/ChatNav';
import EmptyState from '@/components/EmptyState';
import Skeleton, { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { CompareBars } from '@/components/ui/DataViz';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { api } from '@/lib/api';
import c from '@/styles/chat.module.css';

export default function ChatRatings() {
  return <AppShell><Ratings /></AppShell>;
}

const RANGES = ['7', '30', '90', '365'] as const;
type Range = typeof RANGES[number];

// Stars drawn for the eye, with the number for screen readers
const Stars = ({ rating }: { rating: number }) => (
  <span className={c.rating} title={`${rating} of 5`}><span aria-hidden="true">{stars(rating)}</span><span className="sr-only">{rating} of 5</span></span>
);

// What visitors said when their chat was closed, overall and for each person
function Ratings() {
  const [days, setDays] = useState<Range>('30');
  const [stats, setStats] = useState<any>(null);
  const [error, setError] = useState('');
  const [tick, setTick] = useState(0);
  const [show, setShow] = useState<'all' | 'low'>('all');

  useEffect(() => {
    setStats(null);
    setError('');
    api.get(`/api/chatbot/ratings?days=${days}`).then(setStats).catch((err: any) => setError(err.message));
  }, [days, tick]);

  const count = Number(stats?.count || 0);
  const scores = stats?.scores || {};
  const lowCount = Number(scores[1] || 0) + Number(scores[2] || 0);
  const recent: any[] = stats?.recent || [];
  const recentLow = recent.filter((row) => Number(row.rating) <= 2);
  const shownRecent = show === 'low' ? recentLow : recent;
  const average = Number(stats?.average || 0);
  const tone = average >= 4 ? 'good' : average >= 3 ? 'warn' : 'bad';
  // People with the lowest average first, so coaching starts where it is needed
  const people = [...(stats?.by_person || [])].sort((a: any, b: any) => Number(a.average) - Number(b.average));

  return (
    <div className="stack">
      <ChatNav />
      <div className="page-head">
        <div>
          <h1>Ratings</h1>
          <p className="muted">How visitors felt about their chats.</p>
        </div>
        <Segmented<Range> label="Period" value={days} onChange={setDays}
          options={RANGES.map((value) => ({ value, label: value === '365' ? '1 year' : `${value} days` }))} />
      </div>
      <p className="muted small">When a chat is closed, the visitor can rate it from 1 to 5 and leave a comment. A rating of 1 or 2 alerts the person who had the chat. You can turn ratings off in <Link href="/dashboard/chat/settings">Settings</Link>.</p>
      <ErrorNotice message={error} onRetry={() => setTick((n) => n + 1)} />
      <p className="sr-only" role="status" aria-live="polite">{stats ? `${count} ratings in the last ${days} days${lowCount ? `, ${lowCount} low` : ''}` : ''}</p>
      {!stats && !error && <><Skeleton height={64} radius={12} /><SkeletonStats count={3} /><SkeletonTable rows={5} columns={3} /></>}
      {stats && !count && (
        <div className="card"><EmptyState icon="star" title="No ratings in this period" line="When a chat closes, the visitor can rate it. Their scores show up here."
          action={days !== '365' ? { label: 'Look at the last year', onClick: () => setDays('365') } : { label: 'Check rating settings', href: '/dashboard/chat/settings' }} /></div>
      )}
      {stats && count > 0 && (
        <>
          <section className={`${c.attention} ${lowCount ? c.danger : c.good}`} aria-label="What needs you now">
            <div>
              <h2 className={c.attentionTitle}>{lowCount
                ? `${lowCount} unhappy ${lowCount === 1 ? 'visitor' : 'visitors'} (1 or 2 stars) to follow up`
                : `No low ratings in the last ${days} days`}</h2>
              <p>{stats.happy_percent}% rated 4 or 5. Average {average.toFixed(1)} of 5 from {count} {count === 1 ? 'rating' : 'ratings'}.</p>
            </div>
            {lowCount > 0 && show !== 'low' && (
              <div className={c.attentionActions}><button type="button" className="small" onClick={() => setShow('low')}>Show low ratings</button></div>
            )}
          </section>
          <div className={c.statRow}>
            <Stat label="Average" value={<>{average.toFixed(1)} <Stars rating={Math.round(average)} /></>} tone={tone}
              note={tone === 'good' ? 'Visitors are happy' : tone === 'warn' ? 'Mixed' : 'Needs attention'} />
            <Stat label="Ratings" value={count} note={`of ${stats.closed} chats closed`} />
            <Stat label="Happy (4 or 5)" value={`${stats.happy_percent}%`}
              tone={Number(stats.happy_percent) >= 80 ? 'good' : Number(stats.happy_percent) >= 60 ? 'warn' : 'bad'} />
          </div>
          <div className="card stack">
            <h2>Scores</h2>
            <CompareBars
              rows={[5, 4, 3, 2, 1].map((score) => ({
                label: `${score} ${score === 1 ? 'star' : 'stars'} · ${Number(scores[score] || 0)}`,
                pct: count ? (Number(scores[score] || 0) / count) * 100 : 0,
                tone: score >= 4 ? 'good' as const : score === 3 ? 'warn' as const : 'danger' as const
              }))}
              note="Share of all ratings in the period. The count is next to each score." />
          </div>
          <div className="card table-wrap">
            <h2 style={{ margin: '0 0 var(--s-2)' }}>By person <span className="muted small">(lowest average first)</span></h2>
            <table>
              <thead><tr><th>Person</th><th className="num">Ratings</th><th className="num">Average</th></tr></thead>
              <tbody>
                {people.length === 0 && <tr><td colSpan={3} className="empty">No ratings yet</td></tr>}
                {people.map((row: any) => (
                  <tr key={row.user_id || 'nobody'}><td>{row.email || 'Nobody had the chat'}</td><td className="num">{row.count}</td>
                    <td className="num">{Number(row.average).toFixed(1)}{Number(row.average) < 3 && <span className="badge overdue" style={{ marginLeft: 6 }}>Low</span>}</td></tr>
                ))}
              </tbody>
            </table>
          </div>
          <div className="card table-wrap">
            <div className="section-head">
              <h2 style={{ margin: 0 }}>Recent ratings</h2>
              <Segmented label="Which ratings" value={show} onChange={setShow} size="sm"
                options={[{ value: 'all', label: `All ${recent.length}` }, { value: 'low', label: `Low ${recentLow.length}` }]} />
            </div>
            <table className={c.stackTable}>
              <thead><tr><th>When</th><th>Visitor</th><th>Rating</th><th>Comment</th></tr></thead>
              <tbody>
                {shownRecent.length === 0 && (
                  <tr><td colSpan={4} className="empty">{show === 'low'
                    ? <>No low ratings among the recent ones. <button type="button" className="link" onClick={() => setShow('all')}>Show all</button></>
                    : 'No ratings yet'}</td></tr>
                )}
                {shownRecent.map((row: any) => (
                  <tr key={row.conversation_id}>
                    <td>{timeText(row.rated_at)}</td>
                    <td><Link href={`/dashboard/chat?c=${row.conversation_id}`}>{row.visitor}</Link></td>
                    <td><Stars rating={row.rating} /></td>
                    <td className="wrap">{row.comment || <span className="muted">No comment</span>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}
    </div>
  );
}
