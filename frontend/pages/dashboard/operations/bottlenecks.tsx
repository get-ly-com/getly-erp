import { useEffect, useState, useCallback } from 'react';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Skeleton from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import s from '@/styles/dashboards.module.css';

type Bottleneck = {
  id: string;
  workflow_name: string;
  step_name: string;
  avg_wait_time_ms: number;
  p95_wait_time_ms: number;
  stuck_count: number;
  common_blocker: string;
  rework_rate_pct: number;
  priority_score: number;
  is_bottleneck: boolean;
};

export default function Bottlenecks() {
  return <AppShell><BottlenecksApp /></AppShell>;
}

function BottlenecksApp() {
  const [bottlenecks, setBottlenecks] = useState<Bottleneck[] | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);
  const [sortBy, setSortBy] = useState<'priority' | 'wait_time' | 'stuck_count'>('priority');

  const loadBottlenecks = useCallback(async () => {
    try {
      setLoading(true);
      const data = await rpc<Bottleneck[]>('operations', 'list_process_bottlenecks');
      setBottlenecks(data);
      setError('');
    } catch (err: any) {
      setError(err.message || 'Failed to load bottlenecks');
      setBottlenecks([]);
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    loadBottlenecks();
  }, [loadBottlenecks]);

  const sorted = bottlenecks ? [...bottlenecks].sort((a, b) => {
    switch (sortBy) {
      case 'priority':
        return (b.priority_score || 0) - (a.priority_score || 0);
      case 'wait_time':
        return (b.avg_wait_time_ms || 0) - (a.avg_wait_time_ms || 0);
      case 'stuck_count':
        return (b.stuck_count || 0) - (a.stuck_count || 0);
      default:
        return 0;
    }
  }) : null;

  return (
    <div className={`stack ${s.touch}`}>
      <div className="page-head">
        <div>
          <h1>Workflow Bottlenecks</h1>
          <p className="muted">Identify steps where tasks get stuck and processing slows down.</p>
        </div>
        <div className="row-actions">
          <Link href="/dashboard/operations/process-discovery" className="button">Process discovery</Link>
          <Link href="/dashboard/operations/recommendations" className="button primary">Get recommendations</Link>
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={loadBottlenecks} />}

      {!loading && bottlenecks && bottlenecks.length === 0 ? (
        <div className="card">
          <EmptyState
            icon="alert"
            title="No bottlenecks detected"
            line="Your workflows are running smoothly. Run more processes to gather analysis data."
          />
        </div>
      ) : loading ? (
        <div className={s.list} aria-busy="true">
          {[0, 1, 2].map((n) => <Skeleton key={n} height={120} radius={12} />)}
        </div>
      ) : (
        <>
          <div style={{ display: 'flex', gap: '1rem', marginBottom: '1rem' }}>
            <label>Sort by:</label>
            <select value={sortBy} onChange={(e) => setSortBy(e.target.value as any)}>
              <option value="priority">Priority</option>
              <option value="wait_time">Wait time</option>
              <option value="stuck_count">Stuck count</option>
            </select>
          </div>

          <div className={s.list}>
            {sorted?.map((b) => (
              <div key={b.id} className={s.card} style={{
                borderLeft: `4px solid ${b.priority_score && b.priority_score > 70 ? '#dc3545' : b.priority_score && b.priority_score > 40 ? '#ff9800' : '#28a745'}`
              }}>
                <div>
                  <strong>{b.workflow_name} → {b.step_name}</strong>
                  {b.is_bottleneck && <span className="badge" style={{ marginLeft: '0.5rem', background: '#dc3545' }}>Bottleneck</span>}
                </div>

                <div style={{
                  display: 'grid',
                  gridTemplateColumns: '1fr 1fr 1fr',
                  gap: '1rem',
                  marginTop: '1rem',
                  fontSize: '0.9rem'
                }}>
                  <div>
                    <div className="muted small">Avg wait</div>
                    <strong>{formatDuration(b.avg_wait_time_ms)}</strong>
                    <div className="muted small">P95: {formatDuration(b.p95_wait_time_ms)}</div>
                  </div>
                  <div>
                    <div className="muted small">Stuck tasks</div>
                    <strong>{b.stuck_count}</strong>
                    <div className="muted small">Rework: {b.rework_rate_pct?.toFixed(1)}%</div>
                  </div>
                  <div>
                    <div className="muted small">Common blocker</div>
                    <strong>{b.common_blocker || 'Unknown'}</strong>
                    <div className="muted small">Priority: {b.priority_score?.toFixed(0)}/100</div>
                  </div>
                </div>

                <div style={{ marginTop: '1rem' }}>
                  <div
                    style={{
                      background: 'var(--color-bg-secondary)',
                      height: '20px',
                      borderRadius: '4px',
                      overflow: 'hidden',
                      position: 'relative'
                    }}
                  >
                    <div
                      style={{
                        background: 'var(--color-primary)',
                        height: '100%',
                        width: `${Math.min((b.priority_score || 0) / 100 * 100, 100)}%`,
                        borderRadius: '4px',
                        transition: 'width 0.3s ease'
                      }}
                    />
                    <span style={{
                      position: 'absolute',
                      left: '0.5rem',
                      top: '50%',
                      transform: 'translateY(-50%)',
                      fontSize: '0.75rem',
                      color: 'var(--color-text)',
                      fontWeight: 'bold'
                    }}>
                      Priority: {b.priority_score?.toFixed(0) || 0}
                    </span>
                  </div>
                </div>
              </div>
            ))}
          </div>
        </>
      )}
    </div>
  );
}

function formatDuration(ms: number | null | undefined): string {
  if (!ms) return '—';
  if (ms < 1000) return `${Math.round(ms)}ms`;
  if (ms < 60000) return `${(ms / 1000).toFixed(1)}s`;
  if (ms < 3600000) return `${(ms / 60000).toFixed(1)}m`;
  if (ms < 86400000) return `${(ms / 3600000).toFixed(1)}h`;
  return `${(ms / 86400000).toFixed(1)}d`;
}
