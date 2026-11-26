/**
 * Template Revenue OS - Main Dashboard
 * Production-grade frontend for all 4 tracks
 */

import React, { useEffect, useState } from 'react';
import { supabase } from '@/lib/supabase';
import {
  LineChart,
  Line,
  BarChart,
  Bar,
  XAxis,
  YAxis,
  CartesianGrid,
  Tooltip,
  Legend,
  ResponsiveContainer,
  PieChart,
  Pie,
  Cell,
} from 'recharts';

interface DashboardState {
  companyId: string;
  recommendations: any[];
  templatePerformance: any;
  clusterData: any;
  ecosystem: any;
  loading: boolean;
}

export const TemplateRevenueOSDashboard: React.FC<{ companyId: string }> = ({
  companyId,
}) => {
  const [state, setState] = useState<DashboardState>({
    companyId,
    recommendations: [],
    templatePerformance: null,
    clusterData: null,
    ecosystem: null,
    loading: true,
  });

  useEffect(() => {
    loadDashboardData();
    // Poll for updates every 30 seconds
    const interval = setInterval(loadDashboardData, 30000);
    return () => clearInterval(interval);
  }, [companyId]);

  const loadDashboardData = async () => {
    try {
      // Load recommendations
      const { data: recommendations } = await supabase
        .from('core.template_ecosystem_recommendations')
        .select('*')
        .eq('for_company_id', companyId)
        .eq('status', 'recommended')
        .order('confidence_score', { ascending: false })
        .limit(10);

      // Load template performance
      const { data: performance } = await supabase
        .from('core.template_revenue_tracking')
        .select('*')
        .eq('company_id', companyId)
        .order('date_period', { ascending: false })
        .limit(30);

      // Load ecosystem data
      const { data: ecosystem } = await supabase
        .from('core.template_ecosystem_deployments')
        .select('*')
        .eq('recipient_company_id', companyId)
        .eq('status', 'active');

      setState((s) => ({
        ...s,
        recommendations: recommendations || [],
        templatePerformance: performance,
        ecosystem,
        loading: false,
      }));
    } catch (error) {
      console.error('Failed to load dashboard:', error);
      setState((s) => ({ ...s, loading: false }));
    }
  };

  const adoptRecommendation = async (recommendationId: number) => {
    try {
      const { error } = await supabase
        .from('core.template_ecosystem_recommendations')
        .update({ status: 'adopted', adopted_at: new Date() })
        .eq('id', recommendationId);

      if (error) throw error;

      // Reload
      loadDashboardData();
    } catch (error) {
      console.error('Failed to adopt recommendation:', error);
    }
  };

  const shareTemplate = async (templateId: number) => {
    try {
      const response = await fetch('/api/template-revenue-os/share', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          sourceCompanyId: companyId,
          templateId,
          shareScope: 'industry',
        }),
      });

      if (!response.ok) throw new Error('Share failed');

      loadDashboardData();
    } catch (error) {
      console.error('Failed to share template:', error);
    }
  };

  if (state.loading) {
    return <div className="p-8 text-center">Loading Template Revenue OS...</div>;
  }

  return (
    <div className="p-8 space-y-8 bg-gradient-to-br from-slate-50 to-slate-100">
      {/* Header */}
      <div className="mb-8">
        <h1 className="text-4xl font-bold text-slate-900">Template Revenue OS</h1>
        <p className="text-slate-600 mt-2">
          Autonomous revenue-optimized templates across all industries
        </p>
      </div>

      {/* Key Metrics */}
      <div className="grid grid-cols-1 md:grid-cols-4 gap-4">
        <MetricCard
          title="Recommended Templates"
          value={state.recommendations.length}
          subtitle="Ready to adopt"
          color="bg-blue-500"
        />
        <MetricCard
          title="Avg Conversion"
          value={
            state.templatePerformance
              ? (
                  state.templatePerformance.reduce(
                    (sum: number, t: any) => sum + (t.conversion_rate || 0),
                    0
                  ) / state.templatePerformance.length
                ).toFixed(2) + '%'
              : '0%'
          }
          subtitle="Your templates"
          color="bg-green-500"
        />
        <MetricCard
          title="Network Lift"
          value={
            state.ecosystem
              ? (
                  state.ecosystem.reduce(
                    (sum: number, e: any) => sum + (e.recipient_revenue_lift || 0),
                    0
                  ) / state.ecosystem.length
                ).toFixed(1) + '%'
              : '0%'
          }
          subtitle="From shared templates"
          color="bg-purple-500"
        />
        <MetricCard
          title="Active Deployments"
          value={state.ecosystem?.length || 0}
          subtitle="Generating revenue"
          color="bg-orange-500"
        />
      </div>

      {/* Conversion Trend */}
      {state.templatePerformance && (
        <div className="bg-white rounded-lg shadow p-6">
          <h2 className="text-2xl font-bold text-slate-900 mb-4">
            Conversion Rate Trend
          </h2>
          <ResponsiveContainer width="100%" height={300}>
            <LineChart data={state.templatePerformance}>
              <CartesianGrid strokeDasharray="3 3" />
              <XAxis dataKey="date_period" />
              <YAxis />
              <Tooltip />
              <Legend />
              <Line
                type="monotone"
                dataKey="conversion_rate"
                stroke="#3b82f6"
                strokeWidth={2}
                dot={{ r: 4 }}
              />
              <Line
                type="monotone"
                dataKey="baseline_conversion_rate"
                stroke="#9ca3af"
                strokeDasharray="5 5"
                strokeWidth={1}
              />
            </LineChart>
          </ResponsiveContainer>
        </div>
      )}

      {/* Recommendations */}
      <div className="grid grid-cols-1 lg:grid-cols-2 gap-8">
        <div className="bg-white rounded-lg shadow p-6">
          <h2 className="text-2xl font-bold text-slate-900 mb-4">
            🎯 Recommended Templates
          </h2>
          <div className="space-y-3">
            {state.recommendations.length > 0 ? (
              state.recommendations.map((rec: any) => (
                <div
                  key={rec.id}
                  className="p-4 border border-slate-200 rounded-lg hover:border-blue-400 hover:shadow transition"
                >
                  <div className="flex justify-between items-start mb-2">
                    <div>
                      <h3 className="font-semibold text-slate-900">
                        {rec.recommendation_type.replace(/_/g, ' ')}
                      </h3>
                      <p className="text-sm text-slate-500">
                        From {rec.source_company_id}
                      </p>
                    </div>
                    <span className="bg-blue-100 text-blue-800 px-3 py-1 rounded-full text-sm font-medium">
                      +{rec.predicted_lift_pct}%
                    </span>
                  </div>
                  <p className="text-sm text-slate-600 mb-3">{rec.reasoning}</p>
                  <button
                    onClick={() => adoptRecommendation(rec.id)}
                    className="w-full bg-blue-500 hover:bg-blue-600 text-white font-semibold py-2 px-4 rounded transition"
                  >
                    Adopt Template
                  </button>
                </div>
              ))
            ) : (
              <p className="text-slate-500 text-center py-6">
                No recommendations yet. Keep building!
              </p>
            )}
          </div>
        </div>

        {/* Revenue Distribution */}
        <div className="bg-white rounded-lg shadow p-6">
          <h2 className="text-2xl font-bold text-slate-900 mb-4">
            💰 Revenue by Template
          </h2>
          {state.templatePerformance && state.templatePerformance.length > 0 ? (
            <ResponsiveContainer width="100%" height={300}>
              <PieChart>
                <Pie
                  data={state.templatePerformance.slice(0, 5).map((t: any) => ({
                    name: `Template ${t.template_id}`,
                    value: t.revenue_total,
                  }))}
                  cx="50%"
                  cy="50%"
                  labelLine={false}
                  label={({ name, percent }) =>
                    `${name} ${(percent * 100).toFixed(0)}%`
                  }
                  outerRadius={80}
                  fill="#8884d8"
                  dataKey="value"
                >
                  {['#3b82f6', '#10b981', '#f59e0b', '#ef4444', '#8b5cf6'].map(
                    (color, index) => (
                      <Cell key={`cell-${index}`} fill={color} />
                    )
                  )}
                </Pie>
                <Tooltip />
              </PieChart>
            </ResponsiveContainer>
          ) : (
            <p className="text-slate-500 text-center py-12">
              No revenue data yet
            </p>
          )}
        </div>
      </div>

      {/* Ecosystem Sharing */}
      <div className="bg-white rounded-lg shadow p-6">
        <h2 className="text-2xl font-bold text-slate-900 mb-4">
          🌐 Ecosystem Sharing
        </h2>
        <div className="space-y-3">
          {state.ecosystem && state.ecosystem.length > 0 ? (
            state.ecosystem.map((e: any) => (
              <div
                key={e.id}
                className="p-4 border border-slate-200 rounded-lg flex justify-between items-center"
              >
                <div>
                  <h3 className="font-semibold text-slate-900">
                    Template from {e.source_company_id}
                  </h3>
                  <p className="text-sm text-slate-500">
                    Deployed: {new Date(e.deployed_at).toLocaleDateString()} ·
                    {e.conversions} conversions
                  </p>
                </div>
                <div className="text-right">
                  <span className="text-lg font-bold text-green-600">
                    +{e.recipient_revenue_lift}%
                  </span>
                  <p className="text-sm text-slate-500">revenue lift</p>
                </div>
              </div>
            ))
          ) : (
            <p className="text-slate-500 text-center py-6">
              No shared templates active yet
            </p>
          )}
        </div>
      </div>

      {/* Quick Actions */}
      <div className="bg-gradient-to-r from-blue-600 to-purple-600 rounded-lg shadow p-8 text-white">
        <h2 className="text-2xl font-bold mb-4">🚀 Quick Actions</h2>
        <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
          <button className="bg-white bg-opacity-20 hover:bg-opacity-30 rounded-lg p-4 text-left transition">
            <div className="font-semibold">Share Your Best Template</div>
            <div className="text-sm text-blue-100">Earn network rewards</div>
          </button>
          <button className="bg-white bg-opacity-20 hover:bg-opacity-30 rounded-lg p-4 text-left transition">
            <div className="font-semibold">Generate New Variants</div>
            <div className="text-sm text-blue-100">For your industry</div>
          </button>
          <button className="bg-white bg-opacity-20 hover:bg-opacity-30 rounded-lg p-4 text-left transition">
            <div className="font-semibold">View Full Analytics</div>
            <div className="text-sm text-blue-100">Deep dive into metrics</div>
          </button>
        </div>
      </div>
    </div>
  );
};

interface MetricCardProps {
  title: string;
  value: string | number;
  subtitle: string;
  color: string;
}

const MetricCard: React.FC<MetricCardProps> = ({
  title,
  value,
  subtitle,
  color,
}) => (
  <div className="bg-white rounded-lg shadow p-6">
    <div className={`${color} h-1 w-12 rounded mb-3`}></div>
    <h3 className="text-slate-600 text-sm font-medium">{title}</h3>
    <div className="text-3xl font-bold text-slate-900 mt-2">{value}</div>
    <p className="text-slate-500 text-sm mt-1">{subtitle}</p>
  </div>
);

export default TemplateRevenueOSDashboard;
