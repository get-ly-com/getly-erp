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

type Recommendation = {
  id: string;
  workflow_key: string;
  pattern_detected: string;
  recommendation_title: string;
  improvement_suggestion: string;
  cycle_time_improvement_hours?: number;
  estimated_annual_savings_usd?: number;
  difficulty_score: number;
  confidence_score: number;
  status: string;
  can_ab_test: boolean;
};

export default function Recommendations() {
  return <AppShell><RecommendationsApp /></AppShell>;
}

function RecommendationsApp() {
  const [recommendations, setRecommendations] = useState<Recommendation[] | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);
  const [filterStatus, setFilterStatus] = useState<'all' | 'suggested' | 'in_progress' | 'implemented'>('suggested');
  const [selectedRec, setSelectedRec] = useState<Recommendation | null>(null);

  const loadRecommendations = useCallback(async () => {
    try {
      setLoading(true);
      const data = await rpc<Recommendation[]>('operations', 'list_process_recommendations', { p_status: filterStatus !== 'all' ? filterStatus : null });
      setRecommendations(data);
      setError('');
    } catch (err: any) {
      setError(err.message || 'Failed to load recommendations');
      setRecommendations([]);
    } finally {
      setLoading(false);
    }
  }, [filterStatus]);

  useEffect(() => {
    loadRecommendations();
  }, [loadRecommendations]);

  const totalSavings = recommendations?.reduce((sum, r) => sum + (r.estimated_annual_savings_usd || 0), 0) || 0;
  const impactfulRecs = recommendations?.filter(r => (r.estimated_annual_savings_usd || 0) > 20000) || [];

  return (
    <div className={`stack ${s.touch}`}>
      <div className="page-head">
        <div>
          <h1>Process Recommendations</h1>
          <p className="muted">AI-generated improvement suggestions based on detected patterns.</p>
          {totalSavings > 0 && (
            <p style={{ marginTop: '0.5rem', color: 'var(--color-success)' }}>
              <strong>${(totalSavings / 1000).toFixed(0)}K potential annual savings</strong>
            </p>
          )}
        </div>
        <div className="row-actions">
          <Link href="/dashboard/operations/bottlenecks" className="button">View bottlenecks</Link>
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={loadRecommendations} />}

      {!loading && recommendations && recommendations.length === 0 ? (
        <div className="card">
          <EmptyState
            icon="lightbulb"
            title="No recommendations yet"
            line="Run your business processes and analyze bottlenecks to generate improvement recommendations."
            action={{ label: 'View bottlenecks', href: '/dashboard/operations/bottlenecks' }}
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
              <option value="suggested">Suggested</option>
              <option value="in_progress">In Progress</option>
              <option value="implemented">Implemented</option>
            </select>
          </div>

          <div className={s.list}>
            {recommendations?.filter(r => filterStatus === 'all' || r.status === filterStatus).map((rec) => (
              <div
                key={rec.id}
                className={s.card}
                style={{
                  borderLeft: `4px solid ${rec.status === 'implemented' ? '#28a745' : rec.status === 'in_progress' ? '#ff9800' : '#007bff'}`,
                  cursor: 'pointer'
                }}
                onClick={() => setSelectedRec(rec)}
              >
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'flex-start' }}>
                  <div>
                    <strong>{rec.recommendation_title}</strong>
                    <div className="muted small" style={{ marginTop: '0.25rem' }}>
                      {rec.workflow_key} · {rec.pattern_detected}
                    </div>
                  </div>
                  <span className={`badge ${rec.status === 'implemented' ? 'active' : ''}`} style={{
                    background: rec.status === 'implemented' ? '#28a745' : rec.status === 'in_progress' ? '#ff9800' : '#007bff'
                  }}>
                    {rec.status}
                  </span>
                </div>

                <p style={{ marginTop: '0.75rem', marginBottom: '0.75rem', fontSize: '0.95rem' }}>
                  {rec.improvement_suggestion.substring(0, 150)}...
                </p>

                <div style={{
                  display: 'grid',
                  gridTemplateColumns: '1fr 1fr 1fr 1fr',
                  gap: '1rem',
                  marginTop: '1rem',
                  fontSize: '0.85rem'
                }}>
                  <div>
                    <div className="muted small">Time saved/instance</div>
                    <strong>{rec.cycle_time_improvement_hours || 0}h</strong>
                  </div>
                  <div>
                    <div className="muted small">Annual savings</div>
                    <strong style={{ color: '#28a745' }}>
                      ${rec.estimated_annual_savings_usd ? (rec.estimated_annual_savings_usd / 1000).toFixed(0) : 0}K
                    </strong>
                  </div>
                  <div>
                    <div className="muted small">Difficulty</div>
                    <strong>{rec.difficulty_score}/10</strong>
                  </div>
                  <div>
                    <div className="muted small">Confidence</div>
                    <strong>{rec.confidence_score?.toFixed(0) || 0}%</strong>
                  </div>
                </div>
              </div>
            ))}
          </div>
        </>
      )}

      {selectedRec && (
        <RecommendationDetail
          recommendation={selectedRec}
          onClose={() => setSelectedRec(null)}
          onStatusChange={() => {
            setSelectedRec(null);
            loadRecommendations();
          }}
        />
      )}
    </div>
  );
}

function RecommendationDetail({
  recommendation,
  onClose,
  onStatusChange
}: {
  recommendation: Recommendation;
  onClose: () => void;
  onStatusChange: () => void;
}) {
  const [newStatus, setNewStatus] = useState(recommendation.status);
  const { busy, run } = useSubmit();

  const handleStatusChange = async () => {
    try {
      await run(async () => {
        await rpc('operations', 'update_recommendation_status', {
          p_recommendation_id: recommendation.id,
          p_status: newStatus
        });
        toast.success('Recommendation status updated');
        onStatusChange();
      });
    } catch (err: any) {
      toast.error('Failed to update status', { detail: err.message });
    }
  };

  return (
    <Modal title={recommendation.recommendation_title} onClose={onClose}>
      <div style={{ display: 'flex', flexDirection: 'column', gap: '1rem' }}>
        <div>
          <h3 style={{ margin: '0 0 0.5rem 0' }}>Improvement Suggestion</h3>
          <p>{recommendation.improvement_suggestion}</p>
        </div>

        <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: '1rem' }}>
          <div>
            <div className="muted small">Pattern Detected</div>
            <strong>{recommendation.pattern_detected}</strong>
          </div>
          <div>
            <div className="muted small">Workflow</div>
            <strong>{recommendation.workflow_key}</strong>
          </div>
          <div>
            <div className="muted small">Cycle time saved per instance</div>
            <strong>{recommendation.cycle_time_improvement_hours}h</strong>
          </div>
          <div>
            <div className="muted small">Estimated annual savings</div>
            <strong style={{ color: '#28a745' }}>${(recommendation.estimated_annual_savings_usd || 0) / 1000}K</strong>
          </div>
          <div>
            <div className="muted small">Implementation difficulty</div>
            <strong>{recommendation.difficulty_score}/10</strong>
          </div>
          <div>
            <div className="muted small">Confidence score</div>
            <strong>{recommendation.confidence_score?.toFixed(0)}%</strong>
          </div>
        </div>

        <div>
          <label>Status:
            <select value={newStatus} onChange={(e) => setNewStatus(e.target.value)}>
              <option value="suggested">Suggested</option>
              <option value="in_progress">In Progress</option>
              <option value="implemented">Implemented</option>
              <option value="dismissed">Dismissed</option>
            </select>
          </label>
        </div>

        {recommendation.can_ab_test && (
          <div style={{ background: 'var(--color-bg-secondary)', padding: '1rem', borderRadius: '8px' }}>
            <strong>A/B Testing Available</strong>
            <p className="muted small" style={{ marginTop: '0.5rem' }}>
              You can test this change on a subset of your workflows before rolling out to all.
            </p>
            <Link href="/dashboard/operations/workflow-ab-test" className="button" style={{ marginTop: '0.5rem' }}>
              Set up A/B test
            </Link>
          </div>
        )}

        <div style={{ display: 'flex', gap: '1rem', justifyContent: 'flex-end', marginTop: '1rem' }}>
          <button className="button" onClick={onClose}>Close</button>
          <button className="primary" disabled={busy || newStatus === recommendation.status} onClick={handleStatusChange}>
            {busy ? 'Saving...' : 'Update status'}
          </button>
        </div>
      </div>
    </Modal>
  );
}
