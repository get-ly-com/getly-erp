// Key checks (migration 1601): what needs doing with each active API key. Rules only, no AI.
// Hides itself if the check cannot run (for example before the migration is applied).
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

type Finding = { level: 'stopped' | 'warning' | 'tip'; text: string };
type Health = { active: number; stopped: number; warnings: number; tips: number; keys: { id: string; name: string; prefix: string; findings: Finding[] }[] };

const LABEL: Record<Finding['level'], { text: string; badge: string }> = {
  stopped: { text: 'Not working', badge: 'failed' },
  warning: { text: 'Check', badge: 'pending' },
  tip: { text: 'Tip', badge: 'info' }
};

// refreshKey changes when keys are created or revoked, so the checks run again
export default function ApiKeyChecks({ refreshKey }: { refreshKey: string }) {
  const [health, setHealth] = useState<Health | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Health>('integrations', 'api_key_health')
      .then((data) => { if (live) setHealth(data && Array.isArray(data.keys) ? data : null); })
      .catch(() => { if (live) setHealth(null); });
    return () => { live = false; };
  }, [refreshKey]);

  if (!health || !health.active) return null;

  if (!health.keys.length) {
    return (
      <div className="card" style={{ padding: 16 }}>
        <strong>Key checks</strong>
        <p className="muted" style={{ margin: '4px 0 0' }}>
          {health.active === 1 ? 'Your active key looks fine.' : `All ${health.active} active keys look fine.`} Nothing expired, unused or mostly refused.
        </p>
      </div>
    );
  }

  const parts = [
    health.stopped && `${health.stopped} not working`,
    health.warnings && `${health.warnings} to check`,
    health.tips && `${health.tips} ${health.tips === 1 ? 'tip' : 'tips'}`
  ].filter(Boolean).join(', ');

  return (
    <div className="card" style={{ padding: 16 }}>
      <strong>Key checks</strong>
      <p className="muted" style={{ margin: '4px 0 12px' }}>{parts}. Checked against expiry dates, who made each key, and the last 30 days of calls.</p>
      <ul className="stack" style={{ listStyle: 'none', margin: 0, padding: 0 }}>
        {health.keys.map((key) => (
          <li key={key.id}>
            <div><strong>{key.name}</strong> <code className="muted">{key.prefix}…</code></div>
            {key.findings.map((finding, i) => (
              <div key={i} style={{ display: 'flex', gap: 8, alignItems: 'baseline', marginTop: 4 }}>
                <span className={`badge ${LABEL[finding.level]?.badge || 'info'}`}>{LABEL[finding.level]?.text || 'Note'}</span>
                <span>{finding.text}</span>
              </div>
            ))}
          </li>
        ))}
      </ul>
      <p className="muted small" style={{ margin: '12px 0 0' }}>
        Request details for each key are in the <Link href="/dashboard/integrations/keys">request log</Link>.
      </p>
    </div>
  );
}
