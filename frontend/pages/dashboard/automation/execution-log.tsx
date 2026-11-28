import { useState, useCallback, useEffect } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { rpc } from '@/lib/db';

interface Execution {
  id: number;
  workflow_id: number;
  trigger_event: string;
  status: string;
  triggered_at: string;
  completed_at?: string;
  total_duration_ms?: number;
  actions_succeeded: number;
  actions_failed: number;
  error_occurred: boolean;
  error_message?: string;
  retry_count: number;
}

interface ExecutionDetail {
  id: number;
  trigger_data_json: any;
  conditions_met: boolean;
  actions_executed_json: any;
  error_type?: string;
  error_details_json?: any;
  rollback_executed: boolean;
}

export default function AutomationExecutionLogPage() {
  return <AppShell><AutomationExecutionLog /></AppShell>;
}

function AutomationExecutionLog() {
  const account = useAccount();
  const [executions, setExecutions] = useState<Execution[]>([]);
  const [selectedExecution, setSelectedExecution] = useState<ExecutionDetail | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const [filters, setFilters] = useState({
    status: '',
    error_only: false,
    days: 7,
  });

  useEffect(() => {
    loadExecutions();
  }, [account?.tenantId, filters]);

  const loadExecutions = useCallback(async () => {
    setLoading(true);
    try {
      const result = await rpc<Execution[]>('automation', 'list_executions', {
        status_filter: filters.status || null,
        error_only: filters.error_only,
        days_back: filters.days,
      });
      setExecutions(result || []);
      setError('');
    } catch (err: any) {
      setError(err.message || 'Failed to load execution log');
      setExecutions([]);
    } finally {
      setLoading(false);
    }
  }, [filters]);

  const handleSelectExecution = useCallback(async (executionId: number) => {
    try {
      const result = await rpc<ExecutionDetail>('automation', 'get_execution_detail', {
        execution_id: executionId,
      });
      setSelectedExecution(result);
    } catch (err: any) {
      setError(err.message || 'Failed to load execution detail');
    }
  }, []);

  const getStatusColor = (status: string) => {
    if (status.includes('success')) return 'success';
    if (status.includes('failed') || status.includes('error')) return 'error';
    if (status.includes('progress')) return 'warning';
    return 'info';
  };

  const formatDuration = (ms?: number) => {
    if (!ms) return '-';
    if (ms < 1000) return `${ms}ms`;
    return `${(ms / 1000).toFixed(1)}s`;
  };

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Execution Log</h1>
          <p className="muted">View history of all workflow executions</p>
        </div>
      </div>

      {error && <ErrorNotice message={error} />}

      <div className="card">
        <div className="card-body">
          <h3>Filters</h3>
          <div className="form-row">
            <div className="form-group">
              <label>Status</label>
              <select
                value={filters.status}
                onChange={(e) =>
                  setFilters({ ...filters, status: e.target.value })
                }
                className="form-control"
              >
                <option value="">All</option>
                <option value="completed_success">Success</option>
                <option value="failed">Failed</option>
                <option value="failed_retrying">Retrying</option>
                <option value="in_progress">In Progress</option>
              </select>
            </div>
            <div className="form-group">
              <label>Time Period</label>
              <select
                value={filters.days}
                onChange={(e) =>
                  setFilters({ ...filters, days: parseInt(e.target.value) })
                }
                className="form-control"
              >
                <option value={1}>Last 24 hours</option>
                <option value={7}>Last 7 days</option>
                <option value={30}>Last 30 days</option>
                <option value={90}>Last 90 days</option>
              </select>
            </div>
            <div className="form-group">
              <label>
                <input
                  type="checkbox"
                  checked={filters.error_only}
                  onChange={(e) =>
                    setFilters({ ...filters, error_only: e.target.checked })
                  }
                />
                Errors only
              </label>
            </div>
          </div>
        </div>
      </div>

      {executions.length === 0 ? (
        <EmptyState
          icon="history"
          title="No executions"
          line="Workflow executions will appear here as they run"
        />
      ) : (
        <div className="card">
          <div className="card-body">
            <h3>Executions ({executions.length})</h3>
            <div className="list">
              {executions.map((exec) => (
                <div
                  key={exec.id}
                  className="list-item clickable"
                  onClick={() => handleSelectExecution(exec.id)}
                >
                  <div className="flex-1">
                    <strong>{exec.trigger_event}</strong>
                    <p className="muted small">
                      {new Date(exec.triggered_at).toLocaleString()}
                      {exec.completed_at &&
                        ` - Completed in ${formatDuration(exec.total_duration_ms)}`}
                    </p>
                    {exec.retry_count > 0 && (
                      <p className="muted small">
                        Retried {exec.retry_count} time{exec.retry_count > 1 ? 's' : ''}
                      </p>
                    )}
                  </div>
                  <div>
                    <span className={`badge badge-${getStatusColor(exec.status)}`}>
                      {exec.status}
                    </span>
                    {exec.error_occurred && (
                      <span className="badge badge-error ml-2">Error</span>
                    )}
                  </div>
                </div>
              ))}
            </div>
          </div>
        </div>
      )}

      {selectedExecution && (
        <div className="card">
          <div className="card-body">
            <h3>Execution Details</h3>

            <div className="panel">
              <div className="panel-row">
                <strong>Trigger Data:</strong>
                <pre className="muted small">
                  {JSON.stringify(selectedExecution.trigger_data_json, null, 2)}
                </pre>
              </div>

              <div className="panel-row">
                <strong>Conditions Met:</strong>
                <span className={selectedExecution.conditions_met ? 'success' : 'error'}>
                  {selectedExecution.conditions_met ? 'Yes' : 'No'}
                </span>
              </div>

              <div className="panel-row">
                <strong>Actions Executed:</strong>
                <div>
                  {selectedExecution.actions_executed_json?.map(
                    (action: any, i: number) => (
                      <div key={i} className="muted small">
                        {i + 1}. {action.type}: {action.status}
                        {action.error && ` - ${action.error}`}
                      </div>
                    )
                  )}
                </div>
              </div>

              {selectedExecution.error_occurred && (
                <>
                  <div className="panel-row">
                    <strong>Error Type:</strong>
                    <span className="error">{selectedExecution.error_type}</span>
                  </div>
                  <div className="panel-row">
                    <strong>Error Details:</strong>
                    <pre className="error small">
                      {JSON.stringify(
                        selectedExecution.error_details_json,
                        null,
                        2
                      )}
                    </pre>
                  </div>
                </>
              )}

              {selectedExecution.rollback_executed && (
                <div className="panel-row">
                  <strong>Rollback:</strong>
                  <span className="warning">Executed</span>
                </div>
              )}
            </div>

            <button
              onClick={() => setSelectedExecution(null)}
              className="btn btn-secondary"
            >
              Close Details
            </button>
          </div>
        </div>
      )}
    </div>
  );
}
