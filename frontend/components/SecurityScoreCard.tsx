import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// Small card with the company's security score (8670). Shows nothing when the score cannot be loaded,
// for example before the migration is applied or for people who are not owners or admins.
export default function SecurityScoreCard() {
  const [score, setScore] = useState<{ score: number; failed: number } | null>(null);
  useEffect(() => {
    rpc<{ score: number; failed: number }>('public', 'security_score').then(setScore).catch(() => setScore(null));
  }, []);
  if (!score) return null;
  return (
    <div className="card" style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap' }}>
      <div>
        <div className="stat-label">Security score</div>
        <div className="stat-value">{score.score}<span className="muted" style={{ fontSize: '0.5em' }}> / 100</span></div>
        <div className="muted">{score.failed === 0 ? 'Nothing to fix right now.' : `${score.failed} check(s) to fix.`}</div>
      </div>
      <Link href="/dashboard/security/score" className="btn small ghost">See the checklist</Link>
    </div>
  );
}
