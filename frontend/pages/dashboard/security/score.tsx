import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import SecurityNav from '@/components/SecurityNav';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { PageHead } from '@/components/AccountingKit';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

// Security score (migration 8670): one number from 0 to 100 and a short checklist, each line with a fix.
// Owners, admins and compliance officers only (the database refuses everyone else).
export default function SecurityScorePage() {
  return <AppShell><SecurityScoreApp /></AppShell>;
}

type ScoreCheck = {
  key: string; weight: number; status: 'pass' | 'fail' | 'skip';
  title: string; detail: string; why: string; fix_label: string; fix_link: string;
};
type SecurityScore = {
  score: number; passed: number; failed: number; checked_at: string;
  checks: ScoreCheck[]; trend: { day: string; score: number }[];
};

const GOOD = 80;
const FAIR = 50;
const scoreWord = (n: number) => (n >= GOOD ? 'Good' : n >= FAIR ? 'Needs work' : 'At risk');
const scoreBadge = (n: number) => (n >= GOOD ? 'paid' : n >= FAIR ? 'due' : 'overdue');
const STATUS: Record<ScoreCheck['status'], { label: string; badge: string }> = {
  fail: { label: 'Fix this', badge: 'overdue' },
  pass: { label: 'Passed', badge: 'paid' },
  skip: { label: 'Not scored', badge: 'inactive' }
};
const ORDER: Record<ScoreCheck['status'], number> = { fail: 0, pass: 1, skip: 2 };

function Trend({ points }: { points: SecurityScore['trend'] }) {
  if (points.length < 2) return <p className="muted">The trend appears once there are two days of scores. A new score is saved every night.</p>;
  const w = 600, h = 120, pad = 8;
  const x = (i: number) => pad + (i * (w - 2 * pad)) / (points.length - 1);
  const y = (s: number) => h - pad - (s * (h - 2 * pad)) / 100;
  const line = points.map((p, i) => `${i ? 'L' : 'M'}${x(i).toFixed(1)},${y(p.score).toFixed(1)}`).join(' ');
  const first = points[0], last = points[points.length - 1];
  const change = last.score - first.score;
  return (
    <figure style={{ margin: 0 }}>
      <svg viewBox={`0 0 ${w} ${h}`} width="100%" height={h} role="img"
        aria-label={`Score went from ${first.score} on ${formatDate(first.day)} to ${last.score} on ${formatDate(last.day)}`}>
        <line x1={pad} x2={w - pad} y1={y(GOOD)} y2={y(GOOD)} stroke="currentColor" strokeOpacity={0.15} strokeDasharray="4 4" />
        <path d={line} fill="none" stroke="var(--accent, #2563eb)" strokeWidth={2} />
      </svg>
      <figcaption className="muted">
        {change === 0 ? 'No change' : change > 0 ? `Up ${change} points` : `Down ${-change} points`} since {formatDate(first.day)}. The dotted line is {GOOD}, a good score.
      </figcaption>
    </figure>
  );
}

function SecurityScoreApp() {
  const [data, setData] = useState<SecurityScore | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(() => {
    setError('');
    return rpc<SecurityScore>('public', 'security_score')
      .then(setData).catch((e) => setError(e.message || 'The security score did not load.'));
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = (
    <>
      <PageHead title="Security score" line="How well your company is protected, from 0 to 100, and what to fix first." />
      <SecurityNav />
    </>
  );

  if (error && !data) return <div className="stack">{head}<ErrorNotice title="The security score didn't load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" role="status" aria-label="Loading security score">{head}<SkeletonStats count={3} /><Skeleton height={240} /></div>;

  const checks = [...data.checks].sort((p, q) => ORDER[p.status] - ORDER[q.status] || q.weight - p.weight);
  return (
    <div className="stack">
      {head}
      <div className="stats">
        <div className="card">
          <div className="stat-label">Your score</div>
          <div className="stat-value">{data.score}<span className="muted" style={{ fontSize: '0.5em' }}> / 100</span></div>
          <span className={`badge ${scoreBadge(data.score)}`}>{scoreWord(data.score)}</span>
        </div>
        <div className="card"><div className="stat-label">Checks to fix</div><div className="stat-value">{data.failed}</div></div>
        <div className="card"><div className="stat-label">Checks passed</div><div className="stat-value">{data.passed}</div></div>
      </div>

      <section className="card stack" aria-labelledby="score-checks">
        <h2 id="score-checks">Checklist</h2>
        <p className="muted">Bigger points matter more. Checks marked “Not scored” do not apply to your company yet and do not count.</p>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Check</th><th>Points</th><th>Result</th><th>Why it matters</th><th></th></tr></thead>
            <tbody>
              {checks.map((c) => (
                <tr key={c.key}>
                  <td><strong>{c.title}</strong><div className="muted">{c.detail}</div></td>
                  <td>{c.weight}</td>
                  <td><span className={`badge ${STATUS[c.status].badge}`}>{STATUS[c.status].label}</span></td>
                  <td className="muted">{c.why}</td>
                  <td>{c.status !== 'pass' && <Link href={c.fix_link} className={`btn small ${c.status === 'fail' ? 'primary' : 'ghost'}`}>{c.fix_label}</Link>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <p className="muted">Checked {formatDate(data.checked_at)}.</p>
      </section>

      <section className="card stack" aria-labelledby="score-trend">
        <h2 id="score-trend">Last 90 days</h2>
        <Trend points={data.trend} />
      </section>
    </div>
  );
}
