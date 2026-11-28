import { useEffect, useState, useCallback } from 'react';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Skeleton from '@/components/Skeleton';
import Modal from '@/components/Modal';
import { rpc } from '@/lib/db';
import { toast } from '@/components/Toast';
import s from '@/styles/dashboards.module.css';
import useSubmit from '@/lib/useSubmit';

type ABTest = {
  id: string;
  workflow_key: string;
  workflow_name: string;
  version_label: string;
  ab_test_traffic_pct: number;
  status: string;
  change_summary: string;
  test_metrics_before: Record<string, any>;
  test_metrics_after: Record<string, any>;
  recommendation: string;
  success_confidence_pct: number;
  created_at: string;
};

export default function WorkflowABTest() {
  return <AppShell><WorkflowABTestApp /></AppShell>;
}

function WorkflowABTestApp() {
  const [tests, setTests] = useState<ABTest[] | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);
  const [filterStatus, setFilterStatus] = useState<'all' | 'in_test' | 'ready_for_rollout' | 'rolled_out'>('in_test');
  const [selectedTest, setSelectedTest] = useState<ABTest | null>(null);

  const loadTests = useCallback(async () => {
    try {
      setLoading(true);
      const data = await rpc<ABTest[]>('operations', 'list_ab_tests', {
        p_status: filterStatus !== 'all' ? filterStatus : null
      });
      setTests(data);
      setError('');
    } catch (err: any) {
      setError(err.message || 'Failed to load A/B tests');
      setTests([]);
    } finally {
      setLoading(false);
    }
  }, [filterStatus]);

  useEffect(() => {
    loadTests();
  }, [loadTests]);

  return (
    <div className={`stack ${s.touch}`}>
      <div className="page-head">
        <div>
          <h1>Workflow A/B Testing</h1>
          <p className="muted">Test new workflow versions on a subset of your processes before full rollout.</p>
        </div>
        <div className="row-actions">
          <Link href="/dashboard/operations/recommendations" className="button">View recommendations</Link>
          <button className="button primary" onClick={() => toast.info('Create a new workflow version first in process discovery')}>
            New test
          </button>
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={loadTests} />}

      {!loading && tests && tests.length === 0 ? (
        <div className="card">
          <EmptyState
            icon="flask"
            title="No A/B tests yet"
            line="Create a new workflow version and set it up for testing to compare against your current process."
            action={{ label: 'View recommendations', href: '/dashboard/operations/recommendations' }}
          />
        </div>
      ) : loading ? (
        <div className={s.list} aria-busy="true">
          {[0, 1, 2].map((n) => <Skeleton key={n} height={150} radius={12} />)}
        </div>
      ) : (
        <>
          <div style={{ display: 'flex', gap: '1rem', marginBottom: '1rem' }}>
            <label>Filter:</label>
            <select value={filterStatus} onChange={(e) => setFilterStatus(e.target.value as any)}>
              <option value="all">All</option>
              <option value="in_test">In Test</option>
              <option value="ready_for_rollout">Ready for Rollout</option>
              <option value="rolled_out">Rolled out</option>
            </select>
          </div>

          <div className={s.list}>
            {tests?.filter(t => filterStatus === 'all' || t.status === filterStatus).map((test) => (
              <div
                key={test.id}
                className={s.card}
                style={{
                  borderLeft: `4px solid ${test.status === 'rolled_out' ? '#28a745' : test.status === 'ready_for_rollout' ? '#007bff' : '#ff9800'}`,
                  cursor: 'pointer'
                }}
                onClick={() => setSelectedTest(test)}
              >
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'flex-start' }}>
                  <div>
                    <strong>{test.workflow_name}</strong>
                    <div className="muted small" style={{ marginTop: '0.25rem' }}>
                      Version: {test.version_label}
                    </div>
                  </div>
                  <div style={{ textAlign: 'right' }}>
                    <span className={`badge ${test.status === 'rolled_out' ? 'active' : ''}`} style={{
                      background: test.status === 'rolled_out' ? '#28a745' : test.status === 'ready_for_rollout' ? '#007bff' : '#ff9800'
                    }}>
                      {test.status}
                    </span>
                    <div className="muted small" style={{ marginTop: '0.5rem' }}>
                      Traffic: {test.ab_test_traffic_pct}%
                    </div>
                  </div>
                </div>

                <p style={{ marginTop: '0.75rem', marginBottom: '0.75rem', fontSize: '0.95rem' }}>
                  {test.change_summary}
                </p>

                <div style={{
                  display: 'grid',
                  gridTemplateColumns: '1fr 1fr 1fr',
                  gap: '1rem',
                  marginTop: '1rem',
                  fontSize: '0.85rem'
                }}>
                  <div>
                    <div className="muted small">Before (baseline)</div>
                    <strong>{test.test_metrics_before?.avg_cycle_time_ms ? `${(test.test_metrics_before.avg_cycle_time_ms / 3600000).toFixed(1)}h` : '—'}</strong>
                  </div>
                  <div>
                    <div className="muted small">After (test)</div>
                    <strong>{test.test_metrics_after?.avg_cycle_time_ms ? `${(test.test_metrics_after.avg_cycle_time_ms / 3600000).toFixed(1)}h` : '—'}</strong>
                  </div>
                  <div>
                    <div className="muted small">Confidence</div>
                    <strong style={{ color: test.success_confidence_pct > 70 ? '#28a745' : '#ff9800' }}>
                      {test.success_confidence_pct?.toFixed(0)}%
                    </strong>
                  </div>
                </div>
              </div>
            ))}
          </div>
        </>
      )}

      {selectedTest && (
        <ABTestDetail
          test={selectedTest}
          onClose={() => setSelectedTest(null)}
          onStatusChange={() => {
            setSelectedTest(null);
            loadTests();
          }}
        />
      )}
    </div>
  );
}

function ABTestDetail({
  test,
  onClose,
  onStatusChange
}: {
  test: ABTest;
  onClose: () => void;
  onStatusChange: () => void;
}) {
  const { busy: rolling_out, run: runRollout } = useSubmit();
  const { busy: rolling_back, run: runRollback } = useSubmit();

  const handleRollout = async () => {
    try {
      await runRollout(async () => {
        await rpc('operations', 'rollout_workflow_version', { p_version_id: test.id });
        toast.success('Workflow rolled out', { detail: 'New version is now active.' });
        onStatusChange();
      });
    } catch (err: any) {
      toast.error('Rollout failed', { detail: err.message });
    }
  };

  const handleRollback = async () => {
    try {
      await runRollback(async () => {
        await rpc('operations', 'rollback_workflow_version', {
          p_version_id: test.id,
          p_reason: 'Manual rollback from A/B test'
        });
        toast.success('Workflow rolled back', { detail: 'Reverted to previous version.' });
        onStatusChange();
      });
    } catch (err: any) {
      toast.error('Rollback failed', { detail: err.message });
    }
  };

  const cycleBefore = test.test_metrics_before?.avg_cycle_time_ms || 0;
  const cycleAfter = test.test_metrics_after?.avg_cycle_time_ms || 0;
  const improvement = cycleBefore > 0 ? ((cycleBefore - cycleAfter) / cycleBefore) * 100 : 0;

  return (
    <Modal title={`A/B Test: ${test.workflow_name}`} onClose={onClose}>
      <div style={{ display: 'flex', flexDirection: 'column', gap: '1rem' }}>
        <div>
          <h3 style={{ margin: '0 0 0.5rem 0' }}>Change Summary</h3>
          <p>{test.change_summary}</p>
        </div>

        <div style={{
          background: 'var(--color-bg-secondary)',
          padding: '1rem',
          borderRadius: '8px'
        }}>
          <div style={{
            display: 'grid',
            gridTemplateColumns: 'auto 1fr auto 1fr auto',
            gap: '2rem',
            alignItems: 'center'
          }}>
            <div>
              <div className="muted small">Before (baseline)</div>
              <strong style={{ fontSize: '1.1rem' }}>
                {cycleBefore ? `${(cycleBefore / 3600000).toFixed(1)}h` : '—'}
              </strong>
              <div className="muted small">cycle time</div>
            </div>

            <div style={{ textAlign: 'center' }}>
              <div style={{
                fontSize: '1.5rem',
                fontWeight: 'bold',
                color: improvement > 0 ? '#28a745' : improvement < 0 ? '#dc3545' : '#999'
              }}>
                {improvement > 0 ? '↓' : improvement < 0 ? '↑' : '→'}
              </div>
              <div className="muted small">{Math.abs(improvement).toFixed(1)}%</div>
            </div>

            <div>
              <div className="muted small">After (test)</div>
              <strong style={{ fontSize: '1.1rem' }}>
                {cycleAfter ? `${(cycleAfter / 3600000).toFixed(1)}h` : '—'}
              </strong>
              <div className="muted small">cycle time</div>
            </div>

            <div style={{ width: '1px', background: 'var(--color-border)', height: '60px' }} />

            <div>
              <div className="muted small">Confidence</div>
              <strong style={{
                fontSize: '1.1rem',
                color: test.success_confidence_pct > 70 ? '#28a745' : '#ff9800'
              }}>
                {test.success_confidence_pct?.toFixed(0)}%
              </strong>
              <div className="muted small">likelihood of success</div>
            </div>
          </div>
        </div>

        {test.recommendation && (
          <div>
            <h3 style={{ margin: '1rem 0 0.5rem 0' }}>Recommendation</h3>
            <p>{test.recommendation}</p>
          </div>
        )}

        <div style={{
          display: 'grid',
          gridTemplateColumns: '1fr 1fr',
          gap: '1rem',
          fontSize: '0.9rem'
        }}>
          <div>
            <div className="muted small">Version label</div>
            <strong>{test.version_label}</strong>
          </div>
          <div>
            <div className="muted small">Test traffic</div>
            <strong>{test.ab_test_traffic_pct}% of instances</strong>
          </div>
          <div>
            <div className="muted small">Status</div>
            <strong>{test.status}</strong>
          </div>
          <div>
            <div className="muted small">Created</div>
            <strong>{new Date(test.created_at).toLocaleDateString()}</strong>
          </div>
        </div>

        <div style={{ display: 'flex', gap: '1rem', justifyContent: 'flex-end', marginTop: '1rem' }}>
          <button className="button" onClick={onClose}>Close</button>
          {test.status === 'ready_for_rollout' && (
            <button
              className="primary"
              disabled={rolling_out}
              onClick={handleRollout}
              style={{
                background: improvement > 0 ? '#28a745' : '#ff9800'
              }}
            >
              {rolling_out ? 'Rolling out...' : `Rollout${improvement > 0 ? ' ✓' : ''}`}
            </button>
          )}
          {test.status === 'rolled_out' && (
            <button
              className="button"
              disabled={rolling_back}
              onClick={handleRollback}
              style={{ color: '#dc3545' }}
            >
              {rolling_back ? 'Rolling back...' : 'Rollback'}
            </button>
          )}
        </div>
      </div>
    </Modal>
  );
}
