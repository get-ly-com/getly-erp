import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import PortalNav from '@/components/PortalNav';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonStats } from '@/components/Skeleton';
import { rpc } from '@/lib/db';

// Customer portal overview (migration 8280): usage, a 0-100 portal score built from plain rules, and what customers
// searched for but did not find.

type Part = { part: string; max: number; got: number; why: string };
type Check = { check: string; ok: boolean; why: string };
type Report = {
  days: number; visits: number; phone_visits: number; phone_pct: number | null; questions: number; answered: number;
  avg_rating: number | null; searches: number; missed: number; score: number; parts: Part[]; phone_checks: Check[];
  missed_terms: { term: string; count: number }[]; top_articles: { title: string; views: number }[];
};

const PERIODS = [7, 30, 90, 365];

export default function PortalOverview() {
  return <AppShell><Overview /></AppShell>;
}

function Overview() {
  const [days, setDays] = useState(30);
  const [r, setR] = useState<Report | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    setR(null);
    try { setR(await rpc<Report>('crm', 'cp_report', { p_days: days })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [days]);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head"><div>
      <h1>Customer portal</h1>
      <p className="muted">How customers use your portal: visits, searches, questions and ratings, with a simple score and the reason for each part.</p>
    </div></div>
  );
  if (error) return <div className="stack"><PortalNav />{head}<ErrorNotice title="The portal report didn’t load" message={error} onRetry={load} /></div>;
  if (!r) return <div className="stack"><PortalNav />{head}<SkeletonStats count={4} /></div>;

  return (
    <div className="stack">
      <PortalNav />
      {head}
      <label>Period{' '}
        <select value={days} onChange={(e) => setDays(Number(e.target.value))}>
          {PERIODS.map((d) => <option key={d} value={d}>Last {d} days</option>)}
        </select>
      </label>
      <section className="stats">
        <div className="card"><div className="muted small">Portal score</div><strong>{r.score} / 100</strong></div>
        <div className="card"><div className="muted small">Visits</div><strong>{r.visits}</strong>
          {r.phone_pct !== null && <div className="muted small">{r.phone_pct}% on phones</div>}</div>
        <div className="card"><div className="muted small">Questions answered</div><strong>{r.answered} of {r.questions}</strong></div>
        <div className="card"><div className="muted small">Average rating</div><strong>{r.avg_rating ?? '—'}</strong></div>
      </section>

      <section className="card">
        <h2>Why this score?</h2>
        <table className="table">
          <thead><tr><th>Part</th><th>Points</th><th>Why</th></tr></thead>
          <tbody>
            {r.parts.map((p) => (
              <tr key={p.part}><td>{p.part}</td><td>{p.got} / {p.max}</td><td className="muted">{p.why}</td></tr>
            ))}
          </tbody>
        </table>
      </section>

      <section className="card">
        <h2>Searches that found nothing</h2>
        {r.missed_terms.length === 0
          ? <EmptyState compact icon="search" title="Every search found an article" line="Words customers search for without a match will show here." />
          : <table className="table">
              <thead><tr><th>Customers searched for</th><th>Times</th></tr></thead>
              <tbody>{r.missed_terms.map((m) => <tr key={m.term}><td>{m.term}</td><td>{m.count}</td></tr>)}</tbody>
            </table>}
        {r.missed_terms.length > 0 && <p className="muted small">Write a help article for the top ones so the next customer finds an answer.</p>}
      </section>

      <section className="card">
        <h2>Most read help articles</h2>
        {r.top_articles.length === 0
          ? <EmptyState compact icon="menu_book" title="No published articles yet" action={{ label: 'Write one', href: '/dashboard/portal/help' }} />
          : <ul>{r.top_articles.map((a) => <li key={a.title}>{a.title} <span className="muted small">({a.views} views)</span></li>)}</ul>}
      </section>
    </div>
  );
}
