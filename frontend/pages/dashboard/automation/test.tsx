import { useState, useCallback, useEffect } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { rpc } from '@/lib/db';
import { toast } from 'react-hot-toast';

interface Workflow {
  id: number;
  nl_description_id: number;
  trigger_event: string;
  conditions_json: any;
  actions_json: any;
  status: string;
}

interface TestScenario {
  scenario: string;
  name: string;
  description: string;
  test_data: any;
  expected_outcome: any;
}

interface TestResult {
  id: number;
  test_name: string;
  result_status: string;
  passed: boolean;
  simulated_actions_json: any;
  error_message?: string;
}

export default function AutomationTestPage() {
  return <AppShell><AutomationTest /></AppShell>;
}

function AutomationTest() {
  const account = useAccount();
  const [workflows, setWorkflows] = useState<Workflow[]>([]);
  const [selectedWorkflow, setSelectedWorkflow] = useState<Workflow | null>(null);
  const [testResults, setTestResults] = useState<TestResult[]>([]);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const [step, setStep] = useState<'select' | 'configure' | 'results'>('select');

  const testScenarios: TestScenario[] = [
    {
      scenario: 'happy_path',
      name: 'Happy Path',
      description: 'Normal execution with all conditions met',
      test_data: { invoice_id: 1, days_overdue: 35, customer_email: 'customer@example.com' },
      expected_outcome: { email_sent: true, task_created: true },
    },
    {
      scenario: 'edge_case',
      name: 'Edge Case',
      description: 'Exactly at threshold',
      test_data: { invoice_id: 2, days_overdue: 30, customer_email: 'customer@example.com' },
      expected_outcome: { email_sent: true, task_created: true },
    },
    {
      scenario: 'boundary_condition',
      name: 'Boundary Condition',
      description: 'Just before threshold',
      test_data: { invoice_id: 3, days_overdue: 29, customer_email: 'customer@example.com' },
      expected_outcome: { email_sent: false, task_created: false },
    },
    {
      scenario: 'error_handling',
      name: 'Error Handling',
      description: 'Invalid email address',
      test_data: { invoice_id: 4, days_overdue: 35, customer_email: 'invalid-email' },
      expected_outcome: { email_sent: false, error: true },
    },
  ];

  useEffect(() => {
    loadWorkflows();
  }, [account?.tenantId]);

  const loadWorkflows = useCallback(async () => {
    try {
      const result = await rpc<Workflow[]>('automation', 'list_workflows_for_testing');
      setWorkflows(result || []);
      setError('');
    } catch (err: any) {
      setError(err.message || 'Failed to load workflows');
      setWorkflows([]);
    }
  }, []);

  const handleSelectWorkflow = (workflow: Workflow) => {
    setSelectedWorkflow(workflow);
    setStep('configure');
  };

  const handleRunTests = useCallback(async () => {
    if (!selectedWorkflow) return;

    setLoading(true);
    setError('');
    setTestResults([]);

    try {
      const results = [];
      for (const scenario of testScenarios) {
        const result = await rpc<TestResult>('automation', 'run_workflow_test', {
          workflow_id: selectedWorkflow.id,
          test_scenario: scenario.scenario,
          test_data: scenario.test_data,
          expected_outcome: scenario.expected_outcome,
        });
        results.push(result);
      }
      setTestResults(results);
      setStep('results');
      toast.success(`Completed ${results.length} test scenarios`);
    } catch (err: any) {
      setError(err.message || 'Failed to run tests');
    } finally {
      setLoading(false);
    }
  }, [selectedWorkflow, testScenarios]);

  const handleApproveWorkflow = useCallback(async () => {
    if (!selectedWorkflow) return;

    setLoading(true);
    try {
      await rpc('automation', 'approve_workflow', {
        workflow_id: selectedWorkflow.id,
      });
      toast.success('Workflow approved and ready for activation');
      setStep('select');
      loadWorkflows();
    } catch (err: any) {
      setError(err.message || 'Failed to approve workflow');
    } finally {
      setLoading(false);
    }
  }, [selectedWorkflow]);

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Test Automations</h1>
          <p className="muted">Test workflows with sample data before production activation</p>
        </div>
      </div>

      {error && <ErrorNotice message={error} />}

      {step === 'select' && (
        <div>
          {workflows.length === 0 ? (
            <EmptyState
              icon="play"
              title="No workflows to test"
              line="Create an automation in the Builder first"
            />
          ) : (
            <div className="card">
              <div className="card-body">
                <h3>Select Workflow to Test</h3>
                <div className="list">
                  {workflows.map((wf) => (
                    <div
                      key={wf.id}
                      className="list-item clickable"
                      onClick={() => handleSelectWorkflow(wf)}
                    >
                      <div>
                        <strong>Workflow {wf.id}</strong>
                        <p className="muted">{wf.trigger_event}</p>
                      </div>
                      <span className={`badge badge-${wf.status}`}>{wf.status}</span>
                    </div>
                  ))}
                </div>
              </div>
            </div>
          )}
        </div>
      )}

      {step === 'configure' && selectedWorkflow && (
        <div className="card">
          <div className="card-body">
            <h3>Test Configuration</h3>
            <p className="muted">Will run {testScenarios.length} test scenarios</p>

            <div className="list">
              {testScenarios.map((scenario) => (
                <div key={scenario.scenario} className="list-item">
                  <div>
                    <strong>{scenario.name}</strong>
                    <p className="muted">{scenario.description}</p>
                  </div>
                </div>
              ))}
            </div>

            <div className="button-group">
              <button
                onClick={() => setStep('select')}
                className="btn btn-secondary"
              >
                Back
              </button>
              <button
                onClick={handleRunTests}
                disabled={loading}
                className="btn btn-primary"
              >
                {loading ? 'Running Tests...' : 'Run All Tests'}
              </button>
            </div>
          </div>
        </div>
      )}

      {step === 'results' && (
        <div className="card">
          <div className="card-body">
            <h3>Test Results</h3>
            <div className="list">
              {testResults.map((result) => (
                <div key={result.id} className="list-item">
                  <div>
                    <strong>{result.test_name}</strong>
                    {result.error_message && (
                      <p className="muted error">{result.error_message}</p>
                    )}
                  </div>
                  <span className={`badge ${result.passed ? 'badge-success' : 'badge-error'}`}>
                    {result.passed ? '✓ Passed' : '✗ Failed'}
                  </span>
                </div>
              ))}
            </div>

            {testResults.every((r) => r.passed) && (
              <div className="button-group">
                <button
                  onClick={() => setStep('select')}
                  className="btn btn-secondary"
                >
                  Run More Tests
                </button>
                <button
                  onClick={handleApproveWorkflow}
                  disabled={loading}
                  className="btn btn-primary"
                >
                  {loading ? 'Approving...' : 'Approve Workflow'}
                </button>
              </div>
            )}

            {!testResults.every((r) => r.passed) && (
              <div className="button-group">
                <button
                  onClick={() => setStep('select')}
                  className="btn btn-secondary"
                >
                  Back to Select
                </button>
              </div>
            )}
          </div>
        </div>
      )}
    </div>
  );
}
