// ATOS Phase 1: Command Center Mobile Dashboard Component
// Real-time autonomous decisions summary

'use client';

import { useEffect, useState } from 'react';
import { RefreshCw, TrendingUp, AlertCircle, CheckCircle } from 'lucide-react';

interface CommandCenterData {
  today_decisions: number;
  today_auto_executed: number;
  pending_approval: number;
  failed_decisions: number;
  revenue_generated_today: number;
  cost_saved_today: number;
  categories: Record<string, number>;
  recent_decisions: Array<{
    id: string;
    type: string;
    category: string;
    confidence: number;
    status: string;
    reasoning: string;
    revenue_impact: number;
    cost_impact: number;
    created_at: string;
  }>;
}

export default function ATOSCommandCenter() {
  const [data, setData] = useState<CommandCenterData | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [refreshing, setRefreshing] = useState(false);

  const fetchCommandCenter = async () => {
    try {
      setRefreshing(true);
      const response = await fetch('/api/atos/command-center');

      if (!response.ok) {
        throw new Error(`Failed to fetch: ${response.status}`);
      }

      const result = await response.json();
      setData(result.data);
      setError(null);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Unknown error');
      console.error('Fetch error:', err);
    } finally {
      setLoading(false);
      setRefreshing(false);
    }
  };

  useEffect(() => {
    fetchCommandCenter();

    // Auto-refresh every 5 minutes
    const interval = setInterval(fetchCommandCenter, 5 * 60 * 1000);
    return () => clearInterval(interval);
  }, []);

  if (loading) {
    return (
      <div className="flex items-center justify-center h-screen bg-gradient-to-br from-blue-50 to-indigo-100">
        <div className="text-center">
          <div className="animate-spin rounded-full h-16 w-16 border-b-4 border-indigo-600 mx-auto mb-4"></div>
          <p className="text-gray-700 font-medium">Loading Autonomous Command Center...</p>
        </div>
      </div>
    );
  }

  if (error || !data) {
    return (
      <div className="p-4 bg-red-50 border border-red-200 rounded-lg">
        <div className="flex gap-3">
          <AlertCircle className="w-5 h-5 text-red-600 flex-shrink-0" />
          <div>
            <p className="font-semibold text-red-900">Error Loading Dashboard</p>
            <p className="text-red-700 text-sm">{error || 'Failed to load data'}</p>
            <button
              onClick={fetchCommandCenter}
              className="mt-2 px-3 py-1 bg-red-600 text-white rounded text-sm hover:bg-red-700"
            >
              Retry
            </button>
          </div>
        </div>
      </div>
    );
  }

  return (
    <div className="bg-gradient-to-br from-blue-50 via-purple-50 to-indigo-100 min-h-screen pb-20">
      {/* Header */}
      <div className="bg-gradient-to-r from-indigo-600 to-purple-600 text-white p-4 sticky top-0 z-10 shadow-lg">
        <div className="flex items-center justify-between mb-2">
          <h1 className="text-2xl font-bold">Autonomous Command Center</h1>
          <button
            onClick={fetchCommandCenter}
            disabled={refreshing}
            className="p-2 hover:bg-white/20 rounded-full transition-colors disabled:opacity-50"
          >
            <RefreshCw className={`w-5 h-5 ${refreshing ? 'animate-spin' : ''}`} />
          </button>
        </div>
        <p className="text-indigo-100 text-sm">What ATOS did for you today</p>
      </div>

      <div className="p-4 space-y-4">
        {/* KPI Cards */}
        <div className="grid grid-cols-2 gap-3">
          {/* Today's Decisions */}
          <div className="bg-white rounded-lg p-4 shadow-sm border border-gray-100">
            <div className="text-3xl font-bold text-indigo-600 mb-1">
              {data.today_decisions}
            </div>
            <p className="text-gray-600 text-xs font-medium">Decisions Today</p>
            <p className="text-green-600 text-xs mt-1">
              ✓ {data.today_auto_executed} auto-executed
            </p>
          </div>

          {/* Revenue Generated */}
          <div className="bg-white rounded-lg p-4 shadow-sm border border-gray-100">
            <div className="flex items-center gap-2 mb-1">
              <TrendingUp className="w-5 h-5 text-green-600" />
              <span className="text-2xl font-bold text-green-600">
                ${data.revenue_generated_today.toLocaleString()}
              </span>
            </div>
            <p className="text-gray-600 text-xs font-medium">Revenue Generated</p>
          </div>

          {/* Cost Saved */}
          <div className="bg-white rounded-lg p-4 shadow-sm border border-gray-100">
            <div className="text-2xl font-bold text-blue-600 mb-1">
              ${data.cost_saved_today.toLocaleString()}
            </div>
            <p className="text-gray-600 text-xs font-medium">Cost Saved</p>
          </div>

          {/* Pending Approval */}
          <div className="bg-white rounded-lg p-4 shadow-sm border border-yellow-100">
            <div className="text-3xl font-bold text-yellow-600 mb-1">
              {data.pending_approval}
            </div>
            <p className="text-gray-600 text-xs font-medium">Need Your Approval</p>
            {data.pending_approval > 0 && (
              <p className="text-yellow-600 text-xs mt-1 font-semibold">Action needed</p>
            )}
          </div>
        </div>

        {/* Category Breakdown */}
        <div className="bg-white rounded-lg p-4 shadow-sm border border-gray-100">
          <h3 className="font-semibold text-gray-900 mb-3 text-sm">By Category</h3>
          <div className="space-y-2">
            {Object.entries(data.categories).map(([category, count]) => (
              <div key={category} className="flex items-center justify-between">
                <span className="text-sm text-gray-600 capitalize">{category}</span>
                <span className="font-semibold text-indigo-600">{count}</span>
              </div>
            ))}
          </div>
        </div>

        {/* Recent Decisions */}
        <div className="bg-white rounded-lg shadow-sm border border-gray-100 overflow-hidden">
          <div className="p-4 border-b border-gray-100">
            <h3 className="font-semibold text-gray-900 text-sm">Recent Actions</h3>
          </div>

          {data.recent_decisions.length > 0 ? (
            <div className="divide-y divide-gray-100">
              {data.recent_decisions.slice(0, 5).map((decision) => (
                <div key={decision.id} className="p-3 hover:bg-gray-50 transition-colors">
                  <div className="flex items-start justify-between mb-1">
                    <div className="flex-1">
                      <p className="font-medium text-sm text-gray-900 capitalize">
                        {decision.type.replace(/_/g, ' ')}
                      </p>
                      <p className="text-xs text-gray-500 mt-0.5">
                        {new Date(decision.created_at).toLocaleTimeString()}
                      </p>
                    </div>
                    <div className="flex items-center gap-1">
                      {decision.status === 'executed' ? (
                        <CheckCircle className="w-4 h-4 text-green-600" />
                      ) : (
                        <AlertCircle className="w-4 h-4 text-yellow-600" />
                      )}
                      <span className="text-xs font-semibold text-gray-600 capitalize px-2 py-0.5 bg-gray-100 rounded">
                        {decision.status}
                      </span>
                    </div>
                  </div>

                  <p className="text-xs text-gray-600 mb-2 line-clamp-2">
                    {decision.reasoning}
                  </p>

                  <div className="flex justify-between items-center text-xs">
                    <div className="flex gap-3">
                      {decision.revenue_impact > 0 && (
                        <span className="text-green-600 font-medium">
                          +${decision.revenue_impact.toLocaleString()}
                        </span>
                      )}
                      {decision.cost_impact > 0 && (
                        <span className="text-blue-600 font-medium">
                          -${decision.cost_impact.toLocaleString()}
                        </span>
                      )}
                    </div>
                    <div className="text-gray-500">
                      {(decision.confidence * 100).toFixed(0)}% confident
                    </div>
                  </div>
                </div>
              ))}
            </div>
          ) : (
            <div className="p-6 text-center text-gray-500 text-sm">
              No decisions yet today. ATOS is monitoring...
            </div>
          )}
        </div>

        {/* Footer */}
        <div className="p-3 bg-indigo-50 rounded-lg border border-indigo-100 text-xs text-gray-600">
          <p className="font-medium text-indigo-900 mb-1">💡 ATOS is working 24/7</p>
          <p>Monitoring your business, making autonomous decisions, and executing them automatically within your preferences.</p>
        </div>
      </div>
    </div>
  );
}
