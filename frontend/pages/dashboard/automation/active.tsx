import { useState, useCallback, useEffect } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { rpc } from '@/lib/db';
import { toast } from 'react-hot-toast';

interface ActiveWorkflow {
  id: number;
  description_text: string;
  trigger_event: string;
  status: string;
  activated_at: string;
  activated_by: string;
  total_executions: number;
  successful_executions: number;
  failed_executions: number;
  success_rate: number;
  avg_duration_ms: number;
  errors_last_24h: number;
}

export default function AutomationActivePage() {
  return <AppShell><AutomationActive /></AppShell>;
}

function AutomationActive() {
  const account = useAccount();
  const [activeWorkflows, setActiveWorkflows] = useState<ActiveWorkflow[]>([]);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const [selectedWorkflow, setSelectedWorkflow] = useState<ActiveWorkflow | null>(null);

  useEffect(() => {
    loadActiveWorkflows();
  }, [account?.tenantId]);

  const loadActiveWorkflows = useCallback(async () => {
    setLoading(true);
    try {
      const result = await rpc<ActiveWorkflow[]>(
        'automation',
        'list_active_workflows_with_stats'
      );
      setActiveWorkflows(result || []);
      setError('');
    } catch (err: any) {
      setError(err.message || 'Failed to load active workflows');
      setActiveWorkflows([]);
    } finally {
      setLoading(false);
    }
  }, []);

  const handlePause = useCallback(async (workflowId: number) => {
    try {
      await rpc('automation', 'pause_workflow', {
        workflow_id: workflowId,
      });
      toast.success('Workflow paused');
      loadActiveWorkflows();
    } catch (err: any) {
      toast.error(err.message || 'Failed to pause workflow');
    }
  }, []);

  const handleResume = useCallback(async (workflowId: number) => {
    try {
      await rpc('automation', 'resume_workflow', {
        workflow_id: workflowId,
      });
      toast.success('Workflow resumed');
      loadActiveWorkflows();
    } catch (err: any) {
      toast.error(err.message || 'Failed to resume workflow');
    }
  }, []);

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Active Automations</h1>
          <p className="muted">Monitor and manage your active workflows</p>
        </div>
        <button
          onClick={loadActiveWorkflows}
          disabled={loading}
          className="btn btn-secondary"
        >
          {loading ? 'Loading...' : 'Refresh'}
        </button>
      </div>

      {error && <ErrorNotice message={error} />}

      {activeWorkflows.length === 0 ? (
        <EmptyState
          icon="done_all"
          title="No active workflows"
          line="Once you create and approve workflows, they'll appear here"
        />
      ) : (
        <div className="card">
          <div className="card-body">
            <div className="list">
              {activeWorkflows.map((wf) => (
                <div
                  key={wf.id}
                  className="list-item"
                  onClick={() => setSelectedWorkflow(wf)}
                >
                  <div className="flex-1">
                    <strong>{wf.description_text}</strong>
                    <p className="muted small">
                      Trigger: {wf.trigger_event} | Status: {wf.status}
                    </p>
                    <div className="stats-row">
                      <div>
                        <span className="stat-value">{wf.total_executions}</span>
                        <span className="stat-label">Total Executions</span>
                      </div>
                      <div>
                        <span className="stat-value">{Math.round(wf.success_rate * 100)}%</span>
                        <span className="stat-label">Success Rate</span>
                      </div>
                      {wf.errors_last_24h > 0 && (
                        <div>
                          <span className="stat-value error">{wf.errors_last_24h}</span>
                          <span className="stat-label">Errors Last 24h</span>
                        </div>
                      )}
                    </div>
                  </div>
                  <div className="actions">
                    {wf.status === 'active' ? (
                      <button
                        onClick={(e) => {
                          e.stopPropagation();
                          handlePause(wf.id);
                        }}
                        className="btn btn-sm btn-secondary"
                      >
                        Pause
                      </button>
                    ) : (
                      <button
                        onClick={(e) => {
                          e.stopPropagation();
                          handleResume(wf.id);
                        }}
                        className="btn btn-sm btn-primary"
                      >
                        Resume
                      </button>
                    )}
                  </div>
                </div>
              ))}
            </div>
          </div>
        </div>
      )}

      {selectedWorkflow && (
        <div className="card">
          <div className="card-body">
            <h3>Workflow Details</h3>
            <div className="panel">
              <div className="panel-row">
                <strong>Description:</strong>
                <p>{selectedWorkflow.description_text}</p>
              </div>
              <div className="panel-row">
                <strong>Status:</strong>
                <span className={`badge badge-${selectedWorkflow.status}`}>
                  {selectedWorkflow.status}
                </span>
              </div>
              <div className="panel-row">
                <strong>Activated:</strong>
                <p>{new Date(selectedWorkflow.activated_at).toLocaleString()}</p>
              </div>
              <div className="panel-row">
                <strong>Execution Statistics:</strong>
                <div className="stats-grid">
                  <div>
                    <strong>{selectedWorkflow.total_executions}</strong>
                    <p className="muted">Total Executions</p>
                  </div>
                  <div>
                    <strong className="success">{selectedWorkflow.successful_executions}</strong>
                    <p className="muted">Successful</p>
                  </div>
                  <div>
                    <strong className="error">{selectedWorkflow.failed_executions}</strong>
                    <p className="muted">Failed</p>
                  </div>
                  <div>
                    <strong>{Math.round(selectedWorkflow.success_rate * 100)}%</strong>
                    <p className="muted">Success Rate</p>
                  </div>
                  <div>
                    <strong>{selectedWorkflow.avg_duration_ms}ms</strong>
                    <p className="muted">Avg Duration</p>
                  </div>
                  {selectedWorkflow.errors_last_24h > 0 && (
                    <div>
                      <strong className="error">{selectedWorkflow.errors_last_24h}</strong>
                      <p className="muted">Errors Last 24h</p>
                    </div>
                  )}
                </div>
              </div>
            </div>
            <button
              onClick={() => setSelectedWorkflow(null)}
              className="btn btn-secondary"
            >
              Close
            </button>
          </div>
        </div>
      )}
    </div>
  );
}
