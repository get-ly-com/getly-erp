import { useEffect, useState, useCallback } from 'react';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Skeleton from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';
import { toast } from '@/components/Toast';
import s from '@/styles/dashboards.module.css';

type WorkflowSummary = {
  id: string;
  workflow_name: string;
  workflow_key: string;
  step_count: number;
  total_instances: number;
  avg_cycle_time_ms: number;
  error_rate_pct: number;
};

type ProcessFlow = {
  id: string;
  workflow_name: string;
  workflow_key: string;
  steps: Array<{
    step_id: string;
    step_name: string;
    avg_duration_ms: number;
    p95_duration_ms: number;
    instance_count: number;
    error_rate_pct: number;
  }>;
  total_cycle_time_ms: number;
  avg_cycle_time_ms: number;
  total_instances: number;
};

export default function ProcessDiscovery() {
  return <AppShell><ProcessDiscoveryApp /></AppShell>;
}

function ProcessDiscoveryApp() {
  const [workflows, setWorkflows] = useState<WorkflowSummary[] | null>(null);
  const [selectedWorkflow, setSelectedWorkflow] = useState<ProcessFlow | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);

  const loadWorkflows = useCallback(async () => {
    try {
      setLoading(true);
      const data = await rpc<WorkflowSummary[]>('operations', 'list_process_workflows');
      setWorkflows(data);
      setError('');
    } catch (err: any) {
      setError(err.message || 'Failed to load workflows');
      setWorkflows([]);
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    loadWorkflows();
  }, [loadWorkflows]);

  const handleSelectWorkflow = useCallback(async (workflowId: string) => {
    try {
      const data = await rpc<ProcessFlow>('operations', 'analyze_process_discovery', { p_process_id: workflowId });
      setSelectedWorkflow(data);
    } catch (err: any) {
      toast.error('Failed to load workflow details', { detail: err.message });
    }
  }, []);

  if (selectedWorkflow) {
    return <ProcessFlowDetail flow={selectedWorkflow} onBack={() => setSelectedWorkflow(null)} />;
  }

  return (
    <div className={`stack ${s.touch}`}>
      <div className="page-head">
        <div>
          <h1>Process Discovery</h1>
          <p className="muted">Auto-analyze workflow patterns from your business process events. See how each step performs.</p>
        </div>
        <div className="row-actions">
          <Link href="/dashboard/operations/bottlenecks" className="button">View bottlenecks</Link>
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={loadWorkflows} />}

      {!loading && workflows && workflows.length === 0 ? (
        <div className="card">
          <EmptyState
            icon="workflow"
            title="No workflows discovered yet"
            line="Run your business processes to generate event logs. We'll auto-analyze them here."
            action={{ label: 'Go to bottlenecks', href: '/dashboard/operations/bottlenecks' }}
          />
        </div>
      ) : loading ? (
        <div className={s.list} aria-busy="true">
          {[0, 1, 2].map((n) => <Skeleton key={n} height={120} radius={12} />)}
        </div>
      ) : (
        <div className={s.list}>
          {workflows?.map((w) => (
            <button
              key={w.id}
              className={s.card}
              onClick={() => handleSelectWorkflow(w.id)}
              style={{ cursor: 'pointer' }}
            >
              <strong>{w.workflow_name}</strong>
              <div className="muted small" style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: '1rem', marginTop: '0.5rem' }}>
                <span>Steps: {w.step_count}</span>
                <span>Instances: {w.total_instances}</span>
                <span>Avg cycle: {formatDuration(w.avg_cycle_time_ms)}</span>
                <span>Error rate: {w.error_rate_pct.toFixed(1)}%</span>
              </div>
            </button>
          ))}
        </div>
      )}
    </div>
  );
}

function ProcessFlowDetail({ flow, onBack }: { flow: ProcessFlow; onBack: () => void }) {
  const totalTime = flow.steps.reduce((sum, s) => sum + s.avg_duration_ms, 0);

  return (
    <div className={`stack ${s.touch}`}>
      <div className="page-head">
        <div>
          <h1>{flow.workflow_name}</h1>
          <p className="muted">
            {flow.total_instances} instances · Avg cycle time: {formatDuration(flow.avg_cycle_time_ms)}
          </p>
        </div>
        <div className="row-actions">
          <button className="button" onClick={onBack}>Back</button>
          <Link href="/dashboard/operations/bottlenecks" className="button">Bottlenecks</Link>
        </div>
      </div>

      <div className="card">
        <h2>Process Steps</h2>
        <table style={{ width: '100%', marginTop: '1rem' }}>
          <thead>
            <tr>
              <th style={{ textAlign: 'left' }}>Step</th>
              <th style={{ textAlign: 'right' }}>Avg Duration</th>
              <th style={{ textAlign: 'right' }}>P95 Duration</th>
              <th style={{ textAlign: 'right' }}>Instances</th>
              <th style={{ textAlign: 'right' }}>Error Rate</th>
              <th style={{ textAlign: 'right' }}>% of Total</th>
            </tr>
          </thead>
          <tbody>
            {flow.steps.map((step) => {
              const pctOfTotal = (step.avg_duration_ms / totalTime) * 100;
              return (
                <tr key={step.step_id}>
                  <td>{step.step_name}</td>
                  <td style={{ textAlign: 'right' }}>{formatDuration(step.avg_duration_ms)}</td>
                  <td style={{ textAlign: 'right' }}>{formatDuration(step.p95_duration_ms)}</td>
                  <td style={{ textAlign: 'right' }}>{step.instance_count}</td>
                  <td style={{ textAlign: 'right' }}>
                    <span style={{
                      color: step.error_rate_pct > 5 ? '#dc3545' : step.error_rate_pct > 2 ? '#ff9800' : 'inherit'
                    }}>
                      {step.error_rate_pct.toFixed(1)}%
                    </span>
                  </td>
                  <td style={{ textAlign: 'right' }}>
                    <span style={{
                      display: 'inline-block',
                      width: `${pctOfTotal * 2}px`,
                      height: '20px',
                      background: 'var(--color-primary)',
                      borderRadius: '4px',
                      position: 'relative'
                    }}>
                      <span style={{
                        position: 'absolute',
                        right: '0.5rem',
                        top: '0.25rem',
                        fontSize: '0.8rem',
                        color: 'white'
                      }}>
                        {pctOfTotal.toFixed(0)}%
                      </span>
                    </span>
                  </td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>

      <div className="card">
        <h2>Process Timeline</h2>
        <div style={{ display: 'flex', gap: '0.5rem', marginTop: '1rem' }}>
          {flow.steps.map((step) => {
            const pctOfTotal = (step.avg_duration_ms / totalTime) * 100;
            return (
              <div
                key={step.step_id}
                title={`${step.step_name}: ${formatDuration(step.avg_duration_ms)}`}
                style={{
                  flex: `0 0 ${pctOfTotal}%`,
                  height: '40px',
                  background: 'var(--color-primary)',
                  borderRadius: '4px',
                  display: 'flex',
                  alignItems: 'center',
                  justifyContent: 'center',
                  fontSize: '0.75rem',
                  color: 'white',
                  overflow: 'hidden',
                  textOverflow: 'ellipsis',
                  whiteSpace: 'nowrap',
                  opacity: step.error_rate_pct > 5 ? 0.6 : 1
                }}
              >
                {pctOfTotal > 15 && step.step_name.split(' ')[0]}
              </div>
            );
          })}
        </div>
      </div>
    </div>
  );
}

function formatDuration(ms: number): string {
  if (ms < 1000) return `${Math.round(ms)}ms`;
  if (ms < 60000) return `${(ms / 1000).toFixed(1)}s`;
  if (ms < 3600000) return `${(ms / 60000).toFixed(1)}m`;
  if (ms < 86400000) return `${(ms / 3600000).toFixed(1)}h`;
  return `${(ms / 86400000).toFixed(1)}d`;
}
