import { useCallback, useEffect, useMemo, useState } from 'react';
import { useRouter } from 'next/router';
import AppShell, { useAccount } from '@/components/AppShell';
import { toast } from '@/components/Toast';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import ErrorNotice from '@/components/ErrorNotice';
import { api, queryId } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/supply-chain.module.css';

export default function OrchestrationPage() {
  return <AppShell><Orchestration /></AppShell>;
}

type OrchestrationJob = {
  id: string;
  rfq_request_id: string;
  job_status: string;
  progress_percent: number;
  current_stage: string;
  route_id?: string;
  started_at?: string;
  completed_at?: string;
  error_message?: string;
};

type Route = {
  id: string;
  total_cost: number;
  total_lead_time_days: number;
  quality_score: number;
  route_path: any[];
  assignments: any;
  status: string;
};

type OrderAssignment = {
  id: string;
  tier_level: number;
  supplier_id: string;
  quantity_assigned: number;
  unit_price: number;
  total_price: number;
  lead_time_days: number;
  assignment_status: string;
};

function Orchestration() {
  const router = useRouter();
  const { id } = router.query;
  const [job, setJob] = useState<OrchestrationJob | null>(null);
  const [route, setRoute] = useState<Route | null>(null);
  const [assignments, setAssignments] = useState<OrderAssignment[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [autoRefresh, setAutoRefresh] = useState(true);

  const { submit } = useSubmit();

  // Fetch orchestration status
  const fetchStatus = useCallback(async () => {
    if (!id) return;

    try {
      const response = await api.post('/api/supply-chain/orchestration/status', {
        job_id: id
      });

      setJob(response.data);

      // If job is completed, fetch route and assignments
      if (response.data?.job_status === 'completed' && response.data?.route_id) {
        const routeRes = await api.get(`/api/supply-chain/routes/${response.data.route_id}`);
        setRoute(routeRes.data);

        const assignmentsRes = await api.get(`/api/supply-chain/assignments?route_id=${response.data.route_id}`);
        setAssignments(assignmentsRes.data || []);
      }

      setError(null);
    } catch (err) {
      setError('Failed to load orchestration status');
      console.error(err);
    } finally {
      setLoading(false);
    }
  }, [id]);

  // Auto-refresh while running
  useEffect(() => {
    fetchStatus();

    if (autoRefresh && job?.job_status === 'running') {
      const interval = setInterval(() => {
        fetchStatus();
      }, 2000);

      return () => clearInterval(interval);
    }
  }, [job?.job_status, autoRefresh, fetchStatus]);

  const handleCancel = useCallback(async () => {
    if (!id || !confirm('Cancel this orchestration job?')) return;

    await submit(async () => {
      await api.post('/api/supply-chain/orchestration/cancel', { job_id: id });
      toast.success('Orchestration cancelled');
      fetchStatus();
    });
  }, [id, submit, fetchStatus]);

  const handleFinalize = useCallback(async () => {
    if (!route?.id || !confirm('Finalize these supplier assignments?')) return;

    await submit(async () => {
      await api.post('/api/supply-chain/orchestration/finalize', { route_id: route.id });
      toast.success('Orchestration finalized - orders ready to send');
      fetchStatus();
    });
  }, [route?.id, submit, fetchStatus]);

  const statusColor = {
    'pending': 'gray',
    'running': 'blue',
    'completed': 'green',
    'failed': 'red',
    'cancelled': 'gray'
  }[job?.job_status || 'pending'];

  const stageLabels = {
    'rfq_generation': 'RFQ Generation',
    'proposal_collection': 'Proposal Collection',
    'scoring': 'Supplier Scoring',
    'optimization': 'Route Optimization',
    'finalization': 'Finalization'
  };

  const totalCost = useMemo(() => {
    return assignments.reduce((sum, a) => sum + (a.total_price || 0), 0);
  }, [assignments]);

  const totalLeadTime = useMemo(() => {
    return Math.max(...assignments.map(a => a.lead_time_days || 0), 0);
  }, [assignments]);

  if (loading) return <Skeleton />;

  return (
    <div className={s.container}>
      <div className={s.header}>
        <h1>Supply Chain Orchestration</h1>
        <p>Job ID: {id}</p>
      </div>

      {error && <ErrorNotice message={error} />}

      {job && (
        <>
          {/* Status Overview */}
          <div className={s.statusCard}>
            <div className={s.statusMain}>
              <div className={s.statusBadge} data-status={statusColor}>
                {job.job_status.toUpperCase()}
              </div>
              <div className={s.statusText}>
                <h2>{stageLabels[job.current_stage as keyof typeof stageLabels] || job.current_stage}</h2>
                <p>Progress: {job.progress_percent}%</p>
              </div>
            </div>

            {/* Progress Bar */}
            <div className={s.progressBar}>
              <div className={s.progressFill} style={{ width: `${job.progress_percent}%` }} />
            </div>

            {/* Timeline */}
            {job.started_at && (
              <div className={s.timeline}>
                <div className={s.timelineItem}>
                  <Icon name="calendar" size="sm" />
                  <span>Started: {new Date(job.started_at).toLocaleString()}</span>
                </div>
                {job.completed_at && (
                  <div className={s.timelineItem}>
                    <Icon name="check-circle" size="sm" />
                    <span>Completed: {new Date(job.completed_at).toLocaleString()}</span>
                  </div>
                )}
              </div>
            )}

            {/* Error Message */}
            {job.error_message && (
              <div className={s.errorBox}>
                <Icon name="alert-circle" size="sm" />
                <span>{job.error_message}</span>
              </div>
            )}

            {/* Action Buttons */}
            <div className={s.actionButtons}>
              {job.job_status === 'running' && (
                <button
                  onClick={handleCancel}
                  className={s.buttonDanger}
                >
                  <Icon name="x" size="sm" />
                  Cancel Job
                </button>
              )}
              {job.job_status === 'completed' && route?.status === 'optimized' && (
                <button
                  onClick={handleFinalize}
                  className={s.buttonPrimary}
                >
                  <Icon name="check" size="sm" />
                  Finalize Orders
                </button>
              )}
              <button
                onClick={fetchStatus}
                className={s.buttonSecondary}
              >
                <Icon name="refresh-cw" size="sm" />
                Refresh
              </button>
            </div>
          </div>

          {/* Route Summary */}
          {route && (
            <div className={s.routeSummary}>
              <h3>Optimized Route Summary</h3>
              <div className={s.metrics}>
                <div className={s.metric}>
                  <span>Total Cost</span>
                  <span className={s.value}>${totalCost.toFixed(2)}</span>
                </div>
                <div className={s.metric}>
                  <span>Total Lead Time</span>
                  <span className={s.value}>{totalLeadTime} days</span>
                </div>
                <div className={s.metric}>
                  <span>Suppliers Engaged</span>
                  <span className={s.value}>{assignments.length}</span>
                </div>
                <div className={s.metric}>
                  <span>Optimization Strategy</span>
                  <span className={s.value}>{route.optimization_strategy}</span>
                </div>
              </div>
            </div>
          )}

          {/* Supplier Assignments Table */}
          {assignments.length > 0 && (
            <div className={s.assignmentsTable}>
              <h3>Supplier Assignments by Tier</h3>
              <table>
                <thead>
                  <tr>
                    <th>Tier</th>
                    <th>Supplier</th>
                    <th>Quantity</th>
                    <th>Unit Price</th>
                    <th>Total Price</th>
                    <th>Lead Time</th>
                    <th>Status</th>
                  </tr>
                </thead>
                <tbody>
                  {assignments.sort((a, b) => a.tier_level - b.tier_level).map(a => (
                    <tr key={a.id}>
                      <td><strong>Tier {a.tier_level}</strong></td>
                      <td>{a.supplier_id.substring(0, 8)}...</td>
                      <td>{a.quantity_assigned}</td>
                      <td>${a.unit_price.toFixed(2)}</td>
                      <td>${a.total_price.toFixed(2)}</td>
                      <td>{a.lead_time_days} days</td>
                      <td>
                        <span className={`${s.badge} ${s[`status_${a.assignment_status}`]}`}>
                          {a.assignment_status}
                        </span>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}

          {/* Back Button */}
          <div className={s.footer}>
            <button
              onClick={() => router.push('/dashboard/supply-chain/request-new')}
              className={s.buttonLink}
            >
              ← Create New Request
            </button>
          </div>
        </>
      )}
    </div>
  );
}
