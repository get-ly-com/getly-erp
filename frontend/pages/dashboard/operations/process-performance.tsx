import { useEffect, useState, useCallback } from 'react';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Skeleton from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';
import s from '@/styles/dashboards.module.css';

type PerformanceMetrics = {
  id: string;
  workflow_name: string;
  workflow_key: string;
  time_period: string;
  avg_cycle_time_ms: number;
  cycle_time_trend: string;
  error_rate_pct: number;
  throughput_per_week: number;
  rework_rate_pct: number;
};

export default function ProcessPerformance() {
  return <AppShell><ProcessPerformanceApp /></AppShell>;
}

function ProcessPerformanceApp() {
  const [metrics, setMetrics] = useState<PerformanceMetrics[] | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);
  const [timeWindow, setTimeWindow] = useState<'7' | '30' | '90'>('30');

  const loadMetrics = useCallback(async () => {
    try {
      setLoading(true);
      const data = await rpc<PerformanceMetrics[]>('operations', 'get_process_performance_metrics', {
        p_days: parseInt(timeWindow)
      });
      setMetrics(data);
      setError('');
    } catch (err: any) {
      setError(err.message || 'Failed to load performance metrics');
      setMetrics([]);
    } finally {
      setLoading(false);
    }
  }, [timeWindow]);

  useEffect(() => {
    loadMetrics();
  }, [loadMetrics]);

  return (
    <div className={`stack ${s.touch}`}>
      <div className="page-head">
        <div>
          <h1>Process Performance</h1>
          <p className="muted">Track workflow metrics over time: cycle time, errors, and throughput.</p>
        </div>
        <div className="row-actions">
          <Link href="/dashboard/operations/process-discovery" className="button">Process discovery</Link>
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={loadMetrics} />}

      {!loading && metrics && metrics.length === 0 ? (
        <div className="card">
          <EmptyState
            icon="chart"
            title="No performance data yet"
            line="Run your business processes to collect performance metrics."
          />
        </div>
      ) : loading ? (
        <div className={s.list} aria-busy="true">
          {[0, 1, 2].map((n) => <Skeleton key={n} height={120} radius={12} />)}
        </div>
      ) : (
        <>
          <div style={{ marginBottom: '1rem' }}>
            <Segmented
              label="Time window"
              value={timeWindow}
              onChange={setTimeWindow}
              options={[
                { value: '7', label: '7 days' },
                { value: '30', label: '30 days' },
                { value: '90', label: '90 days' }
              ]}
            />
          </div>

          <div className={s.list}>
            {metrics?.map((m) => (
              <div key={`${m.workflow_key}-${m.time_period}`} className={s.card}>
                <strong>{m.workflow_name}</strong>
                <div className="muted small" style={{ marginTop: '0.25rem' }}>Period: {m.time_period}</div>

                <div style={{
                  display: 'grid',
                  gridTemplateColumns: '1fr 1fr 1fr',
                  gap: '1rem',
                  marginTop: '1rem'
                }}>
                  <div>
                    <div className="muted small">Avg cycle time</div>
                    <strong style={{ fontSize: '1.2rem' }}>{formatDuration(m.avg_cycle_time_ms)}</strong>
                    <div className={`muted small ${m.cycle_time_trend === 'improving' ? 'success' : m.cycle_time_trend === 'degrading' ? 'danger' : ''}`}>
                      ↓ {m.cycle_time_trend}
                    </div>
                  </div>
                  <div>
                    <div className="muted small">Error rate</div>
                    <strong style={{
                      fontSize: '1.2rem',
                      color: m.error_rate_pct > 5 ? '#dc3545' : m.error_rate_pct > 2 ? '#ff9800' : 'inherit'
                    }}>
                      {m.error_rate_pct?.toFixed(1)}%
                    </strong>
                    <div className="muted small">of instances</div>
                  </div>
                  <div>
                    <div className="muted small">Throughput</div>
                    <strong style={{ fontSize: '1.2rem' }}>{Math.round(m.throughput_per_week)}</strong>
                    <div className="muted small">instances/week</div>
                  </div>
                </div>

                <div style={{ marginTop: '1rem' }}>
                  <div className="muted small">Rework rate</div>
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
                        background: m.rework_rate_pct > 15 ? '#dc3545' : m.rework_rate_pct > 8 ? '#ff9800' : '#28a745',
                        height: '100%',
                        width: `${Math.min(m.rework_rate_pct, 100)}%`,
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
                      {m.rework_rate_pct?.toFixed(1)}%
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
