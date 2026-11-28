import Link from 'next/link';
import { useEffect, useState, useCallback } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { rpc } from '@/lib/db';

interface AutomationStats {
  total_workflows: number;
  active_workflows: number;
  pending_approval: number;
  failed_executions_24h: number;
  success_rate: number;
}

export default function AutomationIndexPage() {
  return <AppShell><AutomationIndex /></AppShell>;
}

function AutomationIndex() {
  const account = useAccount();
  const [stats, setStats] = useState<AutomationStats | null>(null);

  useEffect(() => {
    loadStats();
  }, [account?.tenantId]);

  const loadStats = useCallback(async () => {
    try {
      const result = await rpc<AutomationStats>(
        'automation',
        'get_automation_stats'
      );
      setStats(result);
    } catch (err: any) {
      console.error('Failed to load automation stats:', err);
    }
  }, []);

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Workflow Automation</h1>
          <p className="muted">
            Create intelligent automations using natural language. The system parses your description into a structured workflow,
            tests it safely, and requires approval before activation.
          </p>
        </div>
      </div>

      {stats && (
        <div className="stats-grid">
          <div className="card stat-card">
            <div className="card-body">
              <strong className="stat-value">{stats.total_workflows}</strong>
              <p className="muted">Total Workflows</p>
            </div>
          </div>
          <div className="card stat-card">
            <div className="card-body">
              <strong className="stat-value success">{stats.active_workflows}</strong>
              <p className="muted">Active Workflows</p>
            </div>
          </div>
          <div className="card stat-card">
            <div className="card-body">
              <strong className="stat-value warning">{stats.pending_approval}</strong>
              <p className="muted">Pending Approval</p>
            </div>
          </div>
          <div className="card stat-card">
            <div className="card-body">
              <strong className="stat-value">{Math.round(stats.success_rate * 100)}%</strong>
              <p className="muted">Success Rate</p>
            </div>
          </div>
        </div>
      )}

      <div className="grid grid-2">
        <Link href="/dashboard/automation/builder">
          <div className="card clickable">
            <div className="card-body">
              <div className="icon-box">🤖</div>
              <h3>Build Automation</h3>
              <p className="muted">
                Describe your automation in plain English and let AI convert it to a structured workflow.
              </p>
              <div className="cta">Create New →</div>
            </div>
          </div>
        </Link>

        <Link href="/dashboard/automation/test">
          <div className="card clickable">
            <div className="card-body">
              <div className="icon-box">🧪</div>
              <h3>Test Workflows</h3>
              <p className="muted">
                Test your workflows with sample data before deploying to production.
              </p>
              <div className="cta">Run Tests →</div>
            </div>
          </div>
        </Link>

        <Link href="/dashboard/automation/approval">
          <div className="card clickable">
            <div className="card-body">
              <div className="icon-box">✅</div>
              <h3>Approve Workflows</h3>
              <p className="muted">
                Review and approve workflows before they go live. Human approval is required.
              </p>
              <div className="cta">Review ({stats?.pending_approval || 0}) →</div>
            </div>
          </div>
        </Link>

        <Link href="/dashboard/automation/active">
          <div className="card clickable">
            <div className="card-body">
              <div className="icon-box">▶️</div>
              <h3>Active Automations</h3>
              <p className="muted">
                Monitor your active workflows and view execution statistics.
              </p>
              <div className="cta">View ({stats?.active_workflows || 0}) →</div>
            </div>
          </div>
        </Link>

        <Link href="/dashboard/automation/execution-log">
          <div className="card clickable">
            <div className="card-body">
              <div className="icon-box">📋</div>
              <h3>Execution Log</h3>
              <p className="muted">
                View complete history of all workflow executions with detailed error tracking.
              </p>
              <div className="cta">View Log →</div>
            </div>
          </div>
        </Link>

        <div className="card">
          <div className="card-body">
            <div className="icon-box">📚</div>
            <h3>How It Works</h3>
            <p className="muted">
              1. Describe automation in English
              2. AI parses to structured workflow
              3. Test with sample data
              4. Human approval required
              5. Activate and monitor
            </p>
            <div className="cta muted">Learn More</div>
          </div>
        </div>
      </div>

      <div className="card">
        <div className="card-body">
          <h3>Example Automations</h3>
          <div className="list">
            <div className="list-item">
              <strong>Invoice Reminders</strong>
              <p className="muted">
                "When invoice is overdue 30 days, send reminder email and assign to collections team"
              </p>
            </div>
            <div className="list-item">
              <strong>Payment Processing</strong>
              <p className="muted">
                "When payment received, update invoice status and send thank you email"
              </p>
            </div>
            <div className="list-item">
              <strong>Automated Notifications</strong>
              <p className="muted">
                "Send SMS reminder 5 days before order due date to customer"
              </p>
            </div>
            <div className="list-item">
              <strong>Task Assignment</strong>
              <p className="muted">
                "Create task and assign to manager when order value exceeds $50,000"
              </p>
            </div>
          </div>
        </div>
      </div>

      <div className="card info">
        <div className="card-body">
          <h3>Safety & Control</h3>
          <ul>
            <li>All automations start as drafts</li>
            <li>Parsing confidence displayed for every automation</li>
            <li>Test with synthetic data before production</li>
            <li>Human approval required before activation</li>
            <li>Complete audit trail of all changes</li>
            <li>Automatic retries with error alerts</li>
            <li>Rollback capability for failed executions</li>
            <li>Rate limiting and execution windows</li>
          </ul>
        </div>
      </div>
    </div>
  );
}
