'use client';

import { useEffect, useState } from 'react';
import { supabase } from '@/lib/supabase';
import { BarChart, Bar, XAxis, YAxis, CartesianGrid, Tooltip, Legend, ResponsiveContainer } from 'recharts';

interface AutonomousJob {
  id: string;
  job_type: string;
  confidence_score: number;
  next_run_time: string;
  last_result: string;
  status: 'green' | 'yellow' | 'red';
  last_run_time: string;
  override_reason?: string;
  override_by?: string;
}

interface ExecutionEvent {
  id: string;
  timestamp: string;
  job_type: string;
  action: string;
  impact: string;
  amount: number;
}

interface ImpactSummary {
  total_cash_saved: number;
  total_arr_generated: number;
  jobs_completed: number;
  jobs_pending: number;
  override_count: number;
}

interface PageExecutionState {
  jobs: AutonomousJob[];
  history: ExecutionEvent[];
  impact: ImpactSummary;
  overrideModal: { visible: boolean; jobId: string | null; reason: string };
  loading: boolean;
  error: string | null;
}

export default function PageExecution() {
  const [state, setState] = useState<PageExecutionState>({
    jobs: [],
    history: [],
    impact: { total_cash_saved: 0, total_arr_generated: 0, jobs_completed: 0, jobs_pending: 0, override_count: 0 },
    overrideModal: { visible: false, jobId: null, reason: '' },
    loading: true,
    error: null,
  });

  const fetchExecutionData = async () => {
    try {
      const { data: jobsData, error: jobsError } = await supabase.rpc('get_autonomous_jobs', { p_limit: 50 });
      if (jobsError) throw jobsError;

      const { data: historyData, error: historyError } = await supabase.rpc('get_execution_history', { p_days: 7 });
      if (historyError) throw historyError;

      const { data: impactData, error: impactError } = await supabase.rpc('get_autonomous_impact', { p_days: 30 });
      if (impactError) throw impactError;

      setState(prev => ({
        ...prev,
        jobs: jobsData || [],
        history: historyData || [],
        impact: impactData || { total_cash_saved: 0, total_arr_generated: 0, jobs_completed: 0, jobs_pending: 0, override_count: 0 },
        loading: false,
      }));
    } catch (err) {
      setState(prev => ({
        ...prev,
        error: err instanceof Error ? err.message : 'Failed to fetch execution data',
        loading: false,
      }));
    }
  };

  useEffect(() => {
    fetchExecutionData();

    // Real-time subscription
    const channel = supabase
      .channel('execution-updates')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'autonomous_jobs' }, fetchExecutionData)
      .subscribe();

    return () => {
      channel.unsubscribe();
    };
  }, []);

  const handleOverride = async (jobId: string) => {
    try {
      const { error } = await supabase.rpc('override_autonomous_job', {
        p_job_id: jobId,
        p_reason: state.overrideModal.reason,
      });

      if (error) throw error;

      setState(prev => ({
        ...prev,
        overrideModal: { visible: false, jobId: null, reason: '' },
      }));

      fetchExecutionData();
    } catch (err) {
      setState(prev => ({
        ...prev,
        error: err instanceof Error ? err.message : 'Failed to override job',
      }));
    }
  };

  if (state.loading) {
    return (
      <div className="min-h-screen bg-gradient-to-br from-slate-900 via-slate-800 to-slate-900 dark:bg-slate-950 p-6 flex items-center justify-center">
        <div className="animate-pulse text-slate-400">Loading execution data...</div>
      </div>
    );
  }

  // Prepare impact chart data
  const impactChartData = [
    { name: 'Cash Saved', value: state.impact.total_cash_saved / 1000, fill: '#10b981' },
    { name: 'ARR Generated', value: state.impact.total_arr_generated / 1000, fill: '#06b6d4' },
  ];

  // Prepare history chart data - aggregate by job type
  const historyByType = state.history.reduce((acc: any, event) => {
    const existing = acc.find((h: any) => h.name === event.job_type);
    if (existing) {
      existing.value += event.amount;
    } else {
      acc.push({ name: event.job_type, value: event.amount });
    }
    return acc;
  }, []);

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-slate-800 to-slate-900 dark:bg-slate-950 p-6">
      <div className="max-w-7xl mx-auto space-y-6">
        {/* Header */}
        <div>
          <h1 className="text-4xl font-bold text-white mb-2">Autonomous Execution</h1>
          <p className="text-slate-400">Real-time job monitoring and execution history</p>
        </div>

        {/* Error Alert */}
        {state.error && (
          <div className="bg-red-500/10 border border-red-500/50 text-red-200 p-4 rounded-lg">
            {state.error}
          </div>
        )}

        {/* Impact Summary Cards */}
        <div className="grid grid-cols-2 lg:grid-cols-4 gap-4">
          <div className="bg-gradient-to-br from-green-500/10 to-green-500/5 border border-green-500/30 rounded-lg p-6 backdrop-blur">
            <p className="text-green-400 text-sm font-semibold mb-1">Cash Saved</p>
            <p className="text-3xl font-bold text-white">${(state.impact.total_cash_saved / 1000).toFixed(1)}K</p>
            <p className="text-xs text-slate-400 mt-2">This month</p>
          </div>

          <div className="bg-gradient-to-br from-cyan-500/10 to-cyan-500/5 border border-cyan-500/30 rounded-lg p-6 backdrop-blur">
            <p className="text-cyan-400 text-sm font-semibold mb-1">ARR Generated</p>
            <p className="text-3xl font-bold text-white">${(state.impact.total_arr_generated / 1000).toFixed(1)}K</p>
            <p className="text-xs text-slate-400 mt-2">Monthly run rate</p>
          </div>

          <div className="bg-gradient-to-br from-purple-500/10 to-purple-500/5 border border-purple-500/30 rounded-lg p-6 backdrop-blur">
            <p className="text-purple-400 text-sm font-semibold mb-1">Jobs Completed</p>
            <p className="text-3xl font-bold text-white">{state.impact.jobs_completed}</p>
            <p className="text-xs text-slate-400 mt-2">Last 7 days</p>
          </div>

          <div className="bg-gradient-to-br from-amber-500/10 to-amber-500/5 border border-amber-500/30 rounded-lg p-6 backdrop-blur">
            <p className="text-amber-400 text-sm font-semibold mb-1">Pending Review</p>
            <p className="text-3xl font-bold text-white">{state.impact.jobs_pending}</p>
            <p className="text-xs text-slate-400 mt-2">Override requests</p>
          </div>
        </div>

        {/* Impact Charts */}
        <div className="grid grid-cols-1 lg:grid-cols-2 gap-6">
          <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
            <h2 className="text-xl font-bold text-white mb-4">Monthly Impact</h2>
            <div className="h-64">
              <ResponsiveContainer width="100%" height="100%">
                <BarChart data={impactChartData}>
                  <CartesianGrid strokeDasharray="3 3" stroke="rgba(148, 163, 184, 0.2)" />
                  <XAxis dataKey="name" stroke="rgba(148, 163, 184, 0.5)" />
                  <YAxis stroke="rgba(148, 163, 184, 0.5)" label={{ value: 'Amount ($1000s)', angle: -90, position: 'insideLeft' }} />
                  <Tooltip contentStyle={{ backgroundColor: 'rgba(15, 23, 42, 0.95)', border: '1px solid rgba(148, 163, 184, 0.3)', borderRadius: '8px' }} />
                  <Bar dataKey="value" fill="#10b981" radius={[8, 8, 0, 0]} />
                </BarChart>
              </ResponsiveContainer>
            </div>
          </div>

          <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
            <h2 className="text-xl font-bold text-white mb-4">Impact by Job Type</h2>
            <div className="h-64">
              <ResponsiveContainer width="100%" height="100%">
                <BarChart data={historyByType}>
                  <CartesianGrid strokeDasharray="3 3" stroke="rgba(148, 163, 184, 0.2)" />
                  <XAxis dataKey="name" stroke="rgba(148, 163, 184, 0.5)" angle={-45} textAnchor="end" height={80} />
                  <YAxis stroke="rgba(148, 163, 184, 0.5)" />
                  <Tooltip contentStyle={{ backgroundColor: 'rgba(15, 23, 42, 0.95)', border: '1px solid rgba(148, 163, 184, 0.3)', borderRadius: '8px' }} />
                  <Bar dataKey="value" fill="#06b6d4" radius={[8, 8, 0, 0]} />
                </BarChart>
              </ResponsiveContainer>
            </div>
          </div>
        </div>

        {/* Active Jobs Table */}
        <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
          <h2 className="text-xl font-bold text-white mb-4">Active Autonomous Jobs</h2>
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead>
                <tr className="border-b border-slate-700/50">
                  <th className="text-left py-3 px-4 text-slate-300 font-semibold">Job Type</th>
                  <th className="text-left py-3 px-4 text-slate-300 font-semibold">Confidence</th>
                  <th className="text-left py-3 px-4 text-slate-300 font-semibold">Status</th>
                  <th className="text-left py-3 px-4 text-slate-300 font-semibold">Last Run</th>
                  <th className="text-left py-3 px-4 text-slate-300 font-semibold">Next Run</th>
                  <th className="text-left py-3 px-4 text-slate-300 font-semibold">Result</th>
                  <th className="text-left py-3 px-4 text-slate-300 font-semibold">Action</th>
                </tr>
              </thead>
              <tbody>
                {state.jobs.map((job) => (
                  <tr key={job.id} className="border-b border-slate-700/30 hover:bg-slate-700/20 transition">
                    <td className="py-3 px-4 text-white font-medium">{job.job_type}</td>
                    <td className="py-3 px-4">
                      <div className="flex items-center gap-2">
                        <span className="text-white font-semibold">{(job.confidence_score * 100).toFixed(0)}%</span>
                        <div className="w-16 bg-slate-600/50 rounded-full h-2">
                          <div
                            className={`h-2 rounded-full ${
                              job.confidence_score > 0.8 ? 'bg-green-500' :
                              job.confidence_score > 0.5 ? 'bg-amber-500' :
                              'bg-red-500'
                            }`}
                            style={{ width: `${job.confidence_score * 100}%` }}
                          />
                        </div>
                      </div>
                    </td>
                    <td className="py-3 px-4">
                      <span className={`inline-block px-2 py-1 rounded-md text-xs font-semibold ${
                        job.status === 'green' ? 'bg-green-500/20 text-green-300' :
                        job.status === 'yellow' ? 'bg-amber-500/20 text-amber-300' :
                        'bg-red-500/20 text-red-300'
                      }`}>
                        {job.status === 'green' ? '✓ Confident' : job.status === 'yellow' ? '⚠ Risky' : '✕ Overridden'}
                      </span>
                    </td>
                    <td className="py-3 px-4 text-slate-300 text-xs">{new Date(job.last_run_time).toLocaleString()}</td>
                    <td className="py-3 px-4 text-slate-300 text-xs">{new Date(job.next_run_time).toLocaleString()}</td>
                    <td className="py-3 px-4 text-slate-300 text-xs">{job.last_result}</td>
                    <td className="py-3 px-4">
                      {job.status !== 'red' && (
                        <button
                          onClick={() => setState(prev => ({
                            ...prev,
                            overrideModal: { visible: true, jobId: job.id, reason: '' }
                          }))}
                          className="px-3 py-1 bg-orange-500/20 text-orange-300 hover:bg-orange-500/30 rounded-md text-xs font-semibold transition"
                        >
                          Override
                        </button>
                      )}
                      {job.status === 'red' && (
                        <span className="text-slate-400 text-xs italic">Overridden by {job.override_by}</span>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>

        {/* Execution History */}
        <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
          <h2 className="text-xl font-bold text-white mb-4">Execution History (Last 7 Days)</h2>
          <div className="space-y-2 max-h-96 overflow-y-auto">
            {state.history.length === 0 ? (
              <p className="text-slate-400 text-center py-4">No execution history yet</p>
            ) : (
              state.history.map((event) => (
                <div key={event.id} className="flex items-start gap-4 p-3 bg-slate-700/20 rounded-lg border border-slate-700/50">
                  <div className="flex-shrink-0 w-2 h-2 mt-1.5 rounded-full bg-green-500" />
                  <div className="flex-1 min-w-0">
                    <div className="flex items-center gap-2">
                      <span className="font-semibold text-white">{event.job_type}</span>
                      <span className="text-xs text-slate-400">{new Date(event.timestamp).toLocaleString()}</span>
                    </div>
                    <p className="text-slate-300 text-sm mt-1">{event.action}</p>
                    <div className="flex items-center gap-2 mt-2">
                      <span className="text-xs text-slate-400">Impact:</span>
                      <span className="text-xs font-semibold text-cyan-400">{event.impact}</span>
                      <span className="text-xs font-semibold text-green-400">${(event.amount / 1000).toFixed(1)}K</span>
                    </div>
                  </div>
                </div>
              ))
            )}
          </div>
        </div>

        {/* Override Modal */}
        {state.overrideModal.visible && (
          <div className="fixed inset-0 bg-black/50 flex items-center justify-center z-50 backdrop-blur-sm">
            <div className="bg-slate-800 rounded-lg border border-slate-700 p-6 max-w-md w-full mx-4">
              <h3 className="text-xl font-bold text-white mb-4">Override Autonomous Decision</h3>
              <div className="mb-4">
                <label className="block text-sm font-semibold text-slate-300 mb-2">Reason for Override</label>
                <textarea
                  value={state.overrideModal.reason}
                  onChange={(e) => setState(prev => ({
                    ...prev,
                    overrideModal: { ...prev.overrideModal, reason: e.target.value }
                  }))}
                  className="w-full px-3 py-2 bg-slate-700/50 border border-slate-600 rounded-lg text-white placeholder-slate-400 focus:outline-none focus:border-cyan-500 focus:ring-1 focus:ring-cyan-500"
                  placeholder="Explain why this decision should be overridden..."
                  rows={4}
                />
              </div>
              <div className="flex gap-3">
                <button
                  onClick={() => setState(prev => ({
                    ...prev,
                    overrideModal: { visible: false, jobId: null, reason: '' }
                  }))}
                  className="flex-1 px-4 py-2 bg-slate-700/50 hover:bg-slate-700 text-white rounded-lg font-semibold transition"
                >
                  Cancel
                </button>
                <button
                  onClick={() => {
                    if (state.overrideModal.jobId) {
                      handleOverride(state.overrideModal.jobId);
                    }
                  }}
                  disabled={!state.overrideModal.reason.trim()}
                  className="flex-1 px-4 py-2 bg-orange-500 hover:bg-orange-600 disabled:opacity-50 text-white rounded-lg font-semibold transition"
                >
                  Confirm Override
                </button>
              </div>
              <div className="mt-4 p-3 bg-blue-500/10 border border-blue-500/30 rounded-lg">
                <p className="text-xs text-blue-300">
                  Your override reason will be logged in the audit trail and reviewed by compliance.
                </p>
              </div>
            </div>
          </div>
        )}
      </div>
    </div>
  );
}
