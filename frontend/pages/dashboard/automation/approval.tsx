import { useState, useCallback, useEffect } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { rpc } from '@/lib/db';
import { toast } from 'react-hot-toast';

interface WorkflowForApproval {
  id: number;
  nl_description_id: number;
  description_text: string;
  trigger_event: string;
  conditions_json: any;
  actions_json: any;
  status: string;
  created_by: string;
  created_at: string;
}

export default function AutomationApprovalPage() {
  return <AppShell><AutomationApproval /></AppShell>;
}

function AutomationApproval() {
  const account = useAccount();
  const [pendingWorkflows, setPendingWorkflows] = useState<WorkflowForApproval[]>([]);
  const [selectedWorkflow, setSelectedWorkflow] = useState<WorkflowForApproval | null>(null);
  const [approvalNotes, setApprovalNotes] = useState('');
  const [rejectionReason, setRejectionReason] = useState('');
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const [step, setStep] = useState<'list' | 'review'>('list');

  useEffect(() => {
    loadPendingWorkflows();
  }, [account?.tenantId]);

  const loadPendingWorkflows = useCallback(async () => {
    try {
      const result = await rpc<WorkflowForApproval[]>(
        'automation',
        'list_workflows_pending_approval'
      );
      setPendingWorkflows(result || []);
      setError('');
    } catch (err: any) {
      setError(err.message || 'Failed to load pending workflows');
      setPendingWorkflows([]);
    }
  }, []);

  const handleSelectWorkflow = (workflow: WorkflowForApproval) => {
    setSelectedWorkflow(workflow);
    setApprovalNotes('');
    setRejectionReason('');
    setStep('review');
  };

  const handleApprove = useCallback(async () => {
    if (!selectedWorkflow) return;

    setLoading(true);
    setError('');

    try {
      await rpc('automation', 'approve_workflow_for_activation', {
        workflow_id: selectedWorkflow.id,
        approval_notes: approvalNotes.trim(),
      });

      toast.success('Workflow approved and activated');
      setStep('list');
      loadPendingWorkflows();
    } catch (err: any) {
      setError(err.message || 'Failed to approve workflow');
    } finally {
      setLoading(false);
    }
  }, [selectedWorkflow, approvalNotes]);

  const handleReject = useCallback(async () => {
    if (!selectedWorkflow || !rejectionReason.trim()) {
      setError('Please provide a rejection reason');
      return;
    }

    setLoading(true);
    setError('');

    try {
      await rpc('automation', 'reject_workflow', {
        workflow_id: selectedWorkflow.id,
        rejection_reason: rejectionReason.trim(),
      });

      toast.success('Workflow rejected and sent back for editing');
      setStep('list');
      loadPendingWorkflows();
    } catch (err: any) {
      setError(err.message || 'Failed to reject workflow');
    } finally {
      setLoading(false);
    }
  }, [selectedWorkflow, rejectionReason]);

  const renderCondition = (condition: any) => {
    if (!condition) return 'No conditions';
    return `${condition.field} ${condition.operator} ${condition.value}`;
  };

  const renderAction = (action: any) => {
    if (!action) return 'No action';
    return `${action.type}: ${action.template || action.recipient_field || ''}`;
  };

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Automation Approval</h1>
          <p className="muted">Review and approve workflows before they go live</p>
        </div>
      </div>

      {error && <ErrorNotice message={error} />}

      {step === 'list' && (
        <div>
          {pendingWorkflows.length === 0 ? (
            <EmptyState
              icon="thumb_up"
              title="All workflows approved"
              line="No pending workflows require approval"
            />
          ) : (
            <div className="card">
              <div className="card-body">
                <h3>Pending Approval ({pendingWorkflows.length})</h3>
                <div className="list">
                  {pendingWorkflows.map((wf) => (
                    <div
                      key={wf.id}
                      className="list-item clickable"
                      onClick={() => handleSelectWorkflow(wf)}
                    >
                      <div>
                        <strong>{wf.description_text}</strong>
                        <p className="muted small">
                          Trigger: {wf.trigger_event} | Status: {wf.status}
                        </p>
                        <p className="muted small">Created {new Date(wf.created_at).toLocaleDateString()}</p>
                      </div>
                    </div>
                  ))}
                </div>
              </div>
            </div>
          )}
        </div>
      )}

      {step === 'review' && selectedWorkflow && (
        <div className="card">
          <div className="card-body">
            <h3>Review Workflow</h3>

            <div className="panel">
              <div className="panel-row">
                <strong>Description:</strong>
                <p>{selectedWorkflow.description_text}</p>
              </div>

              <div className="panel-row">
                <strong>Trigger:</strong>
                <p>{selectedWorkflow.trigger_event}</p>
              </div>

              <div className="panel-row">
                <strong>Conditions:</strong>
                <div>
                  {selectedWorkflow.conditions_json?.map((cond: any, i: number) => (
                    <p key={i} className="muted">
                      {i > 0 && 'AND '} {renderCondition(cond)}
                    </p>
                  ))}
                  {(!selectedWorkflow.conditions_json || selectedWorkflow.conditions_json.length === 0) && (
                    <p className="muted">No conditions (will always execute)</p>
                  )}
                </div>
              </div>

              <div className="panel-row">
                <strong>Actions:</strong>
                <div>
                  {selectedWorkflow.actions_json?.map((action: any, i: number) => (
                    <p key={i} className="muted">
                      {i + 1}. {renderAction(action)}
                    </p>
                  ))}
                  {(!selectedWorkflow.actions_json || selectedWorkflow.actions_json.length === 0) && (
                    <p className="muted">No actions defined</p>
                  )}
                </div>
              </div>
            </div>

            <div className="form-group">
              <label>
                <strong>Approval Notes (optional)</strong>
              </label>
              <textarea
                value={approvalNotes}
                onChange={(e) => setApprovalNotes(e.target.value)}
                placeholder="Document why this workflow is approved..."
                rows={3}
                className="form-control"
              />
            </div>

            <div className="form-group">
              <label>
                <strong>Rejection Reason (if rejecting)</strong>
              </label>
              <textarea
                value={rejectionReason}
                onChange={(e) => setRejectionReason(e.target.value)}
                placeholder="Explain what needs to be changed..."
                rows={3}
                className="form-control"
              />
            </div>

            <div className="button-group">
              <button
                onClick={() => setStep('list')}
                className="btn btn-secondary"
                disabled={loading}
              >
                Back
              </button>
              <button
                onClick={handleReject}
                disabled={loading || !rejectionReason.trim()}
                className="btn btn-secondary"
              >
                {loading ? 'Processing...' : 'Reject & Send Back'}
              </button>
              <button
                onClick={handleApprove}
                disabled={loading}
                className="btn btn-primary"
              >
                {loading ? 'Approving...' : 'Approve & Activate'}
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}
