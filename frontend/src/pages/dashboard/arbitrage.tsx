import React, { useState, useEffect } from 'react';
import {
  BarChart,
  Bar,
  LineChart,
  Line,
  PieChart,
  Pie,
  Cell,
  XAxis,
  YAxis,
  CartesianGrid,
  Tooltip,
  Legend,
  ResponsiveContainer,
} from 'recharts';
import { useAuth } from '@/lib/auth';
import { useQuery } from '@tanstack/react-query';

interface DashboardSummary {
  totalTransactionsRouted: number;
  totalSavingsGenerated: number;
  avgSavingsPerTransaction: number;
  getlyRevenueTotal: number;
  topRoutingCountry: string;
  topSavingsOpportunity: number;
  confidenceScoreAvg: number;
}

interface RoutingRecord {
  transaction_id: string;
  routed_through: string;
  original_amount: number;
  total_savings: number;
  created_at: string;
}

interface RoutePerformance {
  source_country: string;
  destination_country: string;
  transactions_routed: number;
  avg_transaction_savings: number;
  optimal_score: number;
}

export default function ArbitrageDashboard() {
  const { user } = useAuth();
  const [timeframe, setTimeframe] = useState<'24h' | '7d' | '30d' | '90d'>('30d');

  // Fetch dashboard summary
  const { data: summary, isLoading: summaryLoading } = useQuery({
    queryKey: ['arbitrage-summary', user?.id],
    queryFn: async () => {
      const response = await fetch(`/api/arbitrage/summary/${user?.id}`);
      if (!response.ok) throw new Error('Failed to fetch summary');
      const data = await response.json();
      return data.summary as DashboardSummary;
    },
    enabled: !!user?.id,
  });

  // Fetch routing history
  const { data: history, isLoading: historyLoading } = useQuery({
    queryKey: ['arbitrage-history', user?.id, timeframe],
    queryFn: async () => {
      const response = await fetch(
        `/api/arbitrage/history/${user?.id}?limit=100`
      );
      if (!response.ok) throw new Error('Failed to fetch history');
      const data = await response.json();
      return data.history as RoutingRecord[];
    },
    enabled: !!user?.id,
  });

  // Fetch top routes
  const { data: topRoutes } = useQuery({
    queryKey: ['arbitrage-top-routes'],
    queryFn: async () => {
      const response = await fetch('/api/arbitrage/top-routes?limit=10');
      if (!response.ok) throw new Error('Failed to fetch routes');
      const data = await response.json();
      return data.routes as RoutePerformance[];
    },
  });

  // Prepare chart data for savings over time
  const savingsChartData = history
    ? history
        .reduce(
          (acc: any[], record: RoutingRecord) => {
            const date = new Date(record.created_at).toLocaleDateString();
            const existing = acc.find((item) => item.date === date);
            if (existing) {
              existing.savings += record.total_savings;
              existing.transactions += 1;
            } else {
              acc.push({
                date,
                savings: record.total_savings,
                transactions: 1,
              });
            }
            return acc;
          },
          []
        )
        .slice(-30)
    : [];

  // Prepare chart data for routing destinations
  const routingDestinationData = history
    ? Object.entries(
        history.reduce(
          (acc: { [key: string]: number }, record: RoutingRecord) => {
            acc[record.routed_through] =
              (acc[record.routed_through] || 0) + 1;
            return acc;
          },
          {}
        )
      ).map(([country, count]) => ({
        name: country,
        value: count as number,
      }))
    : [];

  const COLORS = [
    '#3b82f6',
    '#10b981',
    '#f59e0b',
    '#ef4444',
    '#8b5cf6',
    '#ec4899',
    '#14b8a6',
    '#f97316',
  ];

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-50 to-slate-100 p-8">
      <div className="max-w-7xl mx-auto">
        {/* Header */}
        <div className="mb-8">
          <h1 className="text-4xl font-bold text-slate-900 mb-2">
            Arbitrage Dashboard
          </h1>
          <p className="text-slate-600">
            Real-time Regulatory Arbitrage Optimization
          </p>
        </div>

        {/* Key Metrics */}
        {summary && (
          <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-4 gap-6 mb-8">
            <MetricCard
              label="Total Savings Generated"
              value={`$${(summary.totalSavingsGenerated / 1000).toFixed(0)}K`}
              change="+12.5%"
              icon="📈"
            />
            <MetricCard
              label="Transactions Routed"
              value={summary.totalTransactionsRouted.toString()}
              change="+8.3%"
              icon="🌍"
            />
            <MetricCard
              label="Avg Savings/Transaction"
              value={`$${summary.avgSavingsPerTransaction.toFixed(0)}`}
              change="+5.2%"
              icon="💰"
            />
            <MetricCard
              label="Getly Revenue"
              value={`$${(summary.getlyRevenueTotal / 1000).toFixed(1)}K`}
              change="+10% (10% of savings)"
              icon="🎯"
            />
          </div>
        )}

        {/* Charts Grid */}
        <div className="grid grid-cols-1 lg:grid-cols-3 gap-6 mb-8">
          {/* Savings Over Time */}
          <div className="lg:col-span-2 bg-white rounded-xl shadow-sm p-6">
            <h2 className="text-xl font-semibold text-slate-900 mb-4">
              Savings Trend
            </h2>
            <ResponsiveContainer width="100%" height={300}>
              <LineChart data={savingsChartData}>
                <CartesianGrid strokeDasharray="3 3" />
                <XAxis dataKey="date" />
                <YAxis />
                <Tooltip
                  formatter={(value) => `$${value.toFixed(0)}`}
                  contentStyle={{
                    backgroundColor: '#f8fafc',
                    border: '1px solid #e2e8f0',
                  }}
                />
                <Legend />
                <Line
                  type="monotone"
                  dataKey="savings"
                  stroke="#3b82f6"
                  strokeWidth={2}
                  name="Daily Savings ($)"
                  dot={false}
                />
              </LineChart>
            </ResponsiveContainer>
          </div>

          {/* Routing Destinations */}
          <div className="bg-white rounded-xl shadow-sm p-6">
            <h2 className="text-xl font-semibold text-slate-900 mb-4">
              Top Routes
            </h2>
            <ResponsiveContainer width="100%" height={300}>
              <PieChart>
                <Pie
                  data={routingDestinationData}
                  cx="50%"
                  cy="50%"
                  labelLine={false}
                  label={(entry) =>
                    `${entry.name} (${entry.value})`
                  }
                  outerRadius={80}
                  fill="#8884d8"
                  dataKey="value"
                >
                  {routingDestinationData.map((entry, index) => (
                    <Cell
                      key={`cell-${index}`}
                      fill={COLORS[index % COLORS.length]}
                    />
                  ))}
                </Pie>
                <Tooltip formatter={(value) => `${value} transactions`} />
              </PieChart>
            </ResponsiveContainer>
          </div>
        </div>

        {/* Top Routes Performance */}
        {topRoutes && (
          <div className="bg-white rounded-xl shadow-sm p-6 mb-8">
            <h2 className="text-xl font-semibold text-slate-900 mb-4">
              Best Performing Routes
            </h2>
            <div className="overflow-x-auto">
              <table className="w-full text-sm">
                <thead>
                  <tr className="border-b border-slate-200">
                    <th className="text-left py-3 px-4 font-semibold text-slate-700">
                      Route
                    </th>
                    <th className="text-right py-3 px-4 font-semibold text-slate-700">
                      Efficiency Score
                    </th>
                    <th className="text-right py-3 px-4 font-semibold text-slate-700">
                      Transactions
                    </th>
                    <th className="text-right py-3 px-4 font-semibold text-slate-700">
                      Avg Savings
                    </th>
                  </tr>
                </thead>
                <tbody>
                  {topRoutes.map((route, idx) => (
                    <tr key={idx} className="border-b border-slate-100 hover:bg-slate-50">
                      <td className="py-3 px-4 font-medium text-slate-900">
                        {route.source_country} → {route.destination_country}
                      </td>
                      <td className="text-right py-3 px-4">
                        <div className="flex items-center justify-end">
                          <div className="w-16 bg-slate-200 rounded-full h-2 mr-2">
                            <div
                              className="bg-gradient-to-r from-green-400 to-blue-500 h-2 rounded-full"
                              style={{
                                width: `${Math.min(route.optimal_score, 100)}%`,
                              }}
                            />
                          </div>
                          <span className="font-semibold">
                            {route.optimal_score.toFixed(1)}
                          </span>
                        </div>
                      </td>
                      <td className="text-right py-3 px-4 text-slate-600">
                        {route.transactions_routed}
                      </td>
                      <td className="text-right py-3 px-4 font-semibold text-green-600">
                        ${route.avg_transaction_savings.toFixed(0)}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>
        )}

        {/* Route Optimizer */}
        <div className="bg-white rounded-xl shadow-sm p-6">
          <h2 className="text-xl font-semibold text-slate-900 mb-4">
            Route Optimizer
          </h2>
          <RouteOptimizerForm />
        </div>
      </div>
    </div>
  );
}

function MetricCard({
  label,
  value,
  change,
  icon,
}: {
  label: string;
  value: string;
  change: string;
  icon: string;
}) {
  return (
    <div className="bg-white rounded-xl shadow-sm p-6 hover:shadow-md transition-shadow">
      <div className="flex items-center justify-between">
        <div>
          <p className="text-slate-600 text-sm font-medium">{label}</p>
          <p className="text-2xl font-bold text-slate-900 mt-2">{value}</p>
          <p className="text-sm text-green-600 mt-1">{change}</p>
        </div>
        <div className="text-4xl">{icon}</div>
      </div>
    </div>
  );
}

function RouteOptimizerForm() {
  const [formData, setFormData] = useState({
    amount: 100000,
    sourceCountry: 'US',
    targetCountry: 'GB',
    industry: 'general',
  });
  const [result, setResult] = useState<any>(null);
  const [loading, setLoading] = useState(false);

  const handleAnalyze = async () => {
    setLoading(true);
    try {
      const response = await fetch('/api/arbitrage/analyze-route', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(formData),
      });
      const data = await response.json();
      setResult(data.decision);
    } catch (error) {
      console.error('Error analyzing route:', error);
    } finally {
      setLoading(false);
    }
  };

  return (
    <div className="space-y-6">
      <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-4 gap-4">
        <div>
          <label className="block text-sm font-medium text-slate-700 mb-2">
            Amount
          </label>
          <input
            type="number"
            value={formData.amount}
            onChange={(e) =>
              setFormData({ ...formData, amount: parseInt(e.target.value) })
            }
            className="w-full px-4 py-2 border border-slate-300 rounded-lg focus:outline-none focus:ring-2 focus:ring-blue-500"
          />
        </div>
        <div>
          <label className="block text-sm font-medium text-slate-700 mb-2">
            Source Country
          </label>
          <input
            type="text"
            value={formData.sourceCountry}
            onChange={(e) =>
              setFormData({ ...formData, sourceCountry: e.target.value })
            }
            className="w-full px-4 py-2 border border-slate-300 rounded-lg focus:outline-none focus:ring-2 focus:ring-blue-500"
            maxLength="3"
          />
        </div>
        <div>
          <label className="block text-sm font-medium text-slate-700 mb-2">
            Target Country
          </label>
          <input
            type="text"
            value={formData.targetCountry}
            onChange={(e) =>
              setFormData({ ...formData, targetCountry: e.target.value })
            }
            className="w-full px-4 py-2 border border-slate-300 rounded-lg focus:outline-none focus:ring-2 focus:ring-blue-500"
            maxLength="3"
          />
        </div>
        <div>
          <label className="block text-sm font-medium text-slate-700 mb-2">
            Industry
          </label>
          <input
            type="text"
            value={formData.industry}
            onChange={(e) =>
              setFormData({ ...formData, industry: e.target.value })
            }
            className="w-full px-4 py-2 border border-slate-300 rounded-lg focus:outline-none focus:ring-2 focus:ring-blue-500"
          />
        </div>
      </div>

      <button
        onClick={handleAnalyze}
        disabled={loading}
        className="bg-blue-600 hover:bg-blue-700 text-white font-semibold py-2 px-6 rounded-lg disabled:bg-slate-400 transition-colors"
      >
        {loading ? 'Analyzing...' : 'Analyze Route'}
      </button>

      {result && (
        <div className="bg-gradient-to-r from-blue-50 to-indigo-50 rounded-lg p-6 border border-blue-200">
          <h3 className="font-semibold text-slate-900 mb-4">Route Analysis Result</h3>
          <div className="grid grid-cols-2 md:grid-cols-4 gap-4">
            <div>
              <p className="text-sm text-slate-600">Optimal Route</p>
              <p className="text-lg font-bold text-slate-900">
                {result.optimalRoute}
              </p>
            </div>
            <div>
              <p className="text-sm text-slate-600">Total Savings</p>
              <p className="text-lg font-bold text-green-600">
                ${result.totalEstimatedSavings.toFixed(0)}
              </p>
            </div>
            <div>
              <p className="text-sm text-slate-600">Confidence</p>
              <p className="text-lg font-bold text-slate-900">
                {(result.confidenceScore * 100).toFixed(0)}%
              </p>
            </div>
            <div>
              <p className="text-sm text-slate-600">ROI Months</p>
              <p className="text-lg font-bold text-slate-900">
                {result.roiMonths === 999 ? 'N/A' : result.roiMonths}
              </p>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}
