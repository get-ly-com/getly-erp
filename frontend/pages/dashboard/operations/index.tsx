import { useEffect, useState, useCallback } from 'react';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { rpc } from '@/lib/db';
import s from '@/styles/dashboards.module.css';

type Dashboard = {
  total_workflows: number;
  workflows_in_test: number;
  critical_bottlenecks: number;
  pending_recommendations: number;
  avg_cycle_time_ms: number;
  avg_error_rate_pct: number;
};

export default function OperationsDashboard() {
  return <AppShell><OperationsDashboardApp /></AppShell>;
}

function OperationsDashboardApp() {
  const [dashboard, setDashboard] = useState<Dashboard | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);

  const loadDashboard = useCallback(async () => {
    try {
      setLoading(true);
      const data = await rpc<Dashboard>('operations', 'get_operations_dashboard_summary');
      setDashboard(data);
      setError('');
    } catch (err: any) {
      setError(err.message || 'Failed to load dashboard');
      setDashboard(null);
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    loadDashboard();
  }, [loadDashboard]);

  if (error && !dashboard) {
    return (
      <div className={`stack ${s.touch}`}>
        <div className="page-head">
          <h1>Operations Dashboard</h1>
        </div>
        <ErrorNotice message={error} onRetry={loadDashboard} />
      </div>
    );
  }

  return (
    <div className={`stack ${s.touch}`}>
      <div className="page-head">
        <div>
          <h1>Operations Dashboard</h1>
          <p className="muted">Business process intelligence, workflow optimization, and performance tracking.</p>
        </div>
      </div>

      <div style={{
        display: 'grid',
        gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))',
        gap: '1rem',
        marginBottom: '2rem'
      }}>
        <MetricCard
          title="Workflows Being Analyzed"
          value={dashboard?.total_workflows || 0}
          subtitle="active processes"
          link="/dashboard/operations/process-discovery"
        />
        <MetricCard
          title="In A/B Tests"
          value={dashboard?.workflows_in_test || 0}
          subtitle="testing new versions"
          link="/dashboard/operations/workflow-ab-test"
        />
        <MetricCard
          title="Critical Bottlenecks"
          value={dashboard?.critical_bottlenecks || 0}
          subtitle="need attention"
          highlight={dashboard?.critical_bottlenecks || 0 > 0}
          link="/dashboard/operations/bottlenecks"
        />
        <MetricCard
          title="Pending Recommendations"
          value={dashboard?.pending_recommendations || 0}
          subtitle="improvement suggestions"
          link="/dashboard/operations/recommendations"
        />
      </div>

      <div style={{
        display: 'grid',
        gridTemplateColumns: 'repeat(auto-fit, minmax(250px, 1fr))',
        gap: '1rem',
        marginBottom: '2rem'
      }}>
        <div className="card">
          <h3 style={{ margin: '0 0 1rem 0' }}>Average Cycle Time</h3>
          <div style={{ fontSize: '1.8rem', fontWeight: 'bold', color: 'var(--color-primary)' }}>
            {dashboard?.avg_cycle_time_ms ? formatDuration(dashboard.avg_cycle_time_ms) : '—'}
          </div>
          <div className="muted small" style={{ marginTop: '0.5rem' }}>across all workflows</div>
        </div>

        <div className="card">
          <h3 style={{ margin: '0 0 1rem 0' }}>Average Error Rate</h3>
          <div style={{
            fontSize: '1.8rem',
            fontWeight: 'bold',
            color: (dashboard?.avg_error_rate_pct || 0) > 5 ? '#dc3545' : (dashboard?.avg_error_rate_pct || 0) > 2 ? '#ff9800' : '#28a745'
          }}>
            {dashboard?.avg_error_rate_pct?.toFixed(1) || '0'}%
          </div>
          <div className="muted small" style={{ marginTop: '0.5rem' }}>instances with errors</div>
        </div>
      </div>

      <div className="card">
        <h2>Quick Links</h2>
        <div style={{
          display: 'grid',
          gridTemplateColumns: 'repeat(auto-fit, minmax(150px, 1fr))',
          gap: '1rem',
          marginTop: '1rem'
        }}>
          <Link href="/dashboard/operations/process-discovery" className="button">
            Process Discovery
          </Link>
          <Link href="/dashboard/operations/bottlenecks" className="button">
            Bottlenecks
          </Link>
          <Link href="/dashboard/operations/process-performance" className="button">
            Performance
          </Link>
          <Link href="/dashboard/operations/recommendations" className="button">
            Recommendations
          </Link>
          <Link href="/dashboard/operations/workflow-ab-test" className="button">
            A/B Testing
          </Link>
        </div>
      </div>

      {!loading && (!dashboard || dashboard.total_workflows === 0) && (
        <div className="card">
          <EmptyState
            icon="chart"
            title="No workflows to analyze yet"
            line="Start using your business processes to generate event logs. We'll auto-analyze them here."
          />
        </div>
      )}
    </div>
  );
}

function MetricCard({
  title,
  value,
  subtitle,
  highlight,
  link
}: {
  title: string;
  value: number | string;
  subtitle: string;
  highlight?: boolean;
  link?: string;
}) {
  const content = (
    <div className="card" style={{
      background: highlight ? 'var(--color-bg-warning)' : 'var(--color-bg-secondary)',
      cursor: link ? 'pointer' : 'default',
      transition: link ? 'transform 0.2s' : 'none'
    }}
    onMouseEnter={(e) => {
      if (link) (e.currentTarget as HTMLElement).style.transform = 'scale(1.02)';
    }}
    onMouseLeave={(e) => {
      if (link) (e.currentTarget as HTMLElement).style.transform = 'scale(1)';
    }}
    >
      <h3 style={{ margin: '0 0 0.5rem 0', fontSize: '0.9rem' }}>{title}</h3>
      <div style={{
        fontSize: '2rem',
        fontWeight: 'bold',
        color: highlight ? '#dc3545' : 'var(--color-primary)'
      }}>
        {value}
      </div>
      <div className="muted small" style={{ marginTop: '0.5rem' }}>{subtitle}</div>
    </div>
  );

  return link ? <Link href={link}>{content}</Link> : content;
}

function formatDuration(ms: number | null | undefined): string {
  if (!ms) return '—';
  if (ms < 1000) return `${Math.round(ms)}ms`;
  if (ms < 60000) return `${(ms / 1000).toFixed(1)}s`;
  if (ms < 3600000) return `${(ms / 60000).toFixed(1)}m`;
  if (ms < 86400000) return `${(ms / 3600000).toFixed(1)}h`;
  return `${(ms / 86400000).toFixed(1)}d`;
}
