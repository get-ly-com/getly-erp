import React, { useState, useEffect } from 'react';

export default function InsuranceBenchmarking({ tenantId }: { tenantId: string }) {
  const [poolHealth, setPoolHealth] = useState<any>(null);
  const [comparison, setComparison] = useState<any>(null);
  const [trends, setTrends] = useState<any[]>([]);
  const [loading, setLoading] = useState(false);

  useEffect(() => {
    loadAnalytics();
  }, [tenantId]);

  async function loadAnalytics() {
    setLoading(true);
    try {
      // Load pool health
      const poolRes = await fetch(`/api/inventory/insurance-analytics?tenantId=${tenantId}&pool=true`);
      const poolData = await poolRes.json();
      setPoolHealth(poolData.pool);

      // Load benchmark comparison
      const compRes = await fetch('/api/inventory/insurance-analytics', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          tenantId,
          action: 'benchmark_comparison',
          tradeId: 1,
          region: 'US-East',
        }),
      });
      const compData = await compRes.json();
      setComparison(compData.comparison);

      // Detect trends
      const trendRes = await fetch('/api/inventory/insurance-analytics', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          tenantId,
          action: 'detect_trends',
          tradeId: 1,
        }),
      });
      const trendData = await trendRes.json();
      setTrends(trendData.trends || []);
    } catch (error) {
      console.error('Failed to load analytics:', error);
    } finally {
      setLoading(false);
    }
  }

  async function enrollInsurance(itemId: string) {
    setLoading(true);
    try {
      const response = await fetch('/api/inventory/insurance-analytics', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          tenantId,
          action: 'enroll_insurance',
          inventoryItemId: itemId,
          avgInventoryValue: 50000,
        }),
      });
      const data = await response.json();
      alert(`✅ Insurance enrolled! Annual premium: $${(data.insurance.annual_premium / 1000).toFixed(1)}K`);
    } catch (error) {
      console.error('Failed to enroll:', error);
    } finally {
      setLoading(false);
    }
  }

  return (
    <div className="p-6">
      <h2 className="text-2xl font-bold text-white mb-6">🛡️ Insurance & Benchmarking</h2>

      {/* Insurance Pool Health */}
      {poolHealth && (
        <div className="bg-gradient-to-br from-purple-900/30 to-indigo-900/30 border border-purple-700/50 rounded-lg p-6 mb-6">
          <h3 className="text-lg font-bold text-purple-200 mb-4">💰 Insurance Pool Health</h3>
          <div className="grid grid-cols-5 gap-4">
            <div>
              <div className="text-sm text-slate-400">Annual Premiums</div>
              <div className="text-2xl font-bold text-purple-300 mt-1">${(poolHealth.total_premium_annual / 1000).toFixed(1)}K</div>
            </div>
            <div>
              <div className="text-sm text-slate-400">Total Coverage</div>
              <div className="text-2xl font-bold text-indigo-300 mt-1">${(poolHealth.total_coverage_limit / 1000).toFixed(1)}K</div>
            </div>
            <div>
              <div className="text-sm text-slate-400">Active Policies</div>
              <div className="text-2xl font-bold text-blue-300 mt-1">{poolHealth.active_policies}</div>
            </div>
            <div>
              <div className="text-sm text-slate-400">Claims Paid</div>
              <div className="text-2xl font-bold text-green-300 mt-1">${(poolHealth.claims_paid / 1000).toFixed(1)}K</div>
            </div>
            <div>
              <div className="text-sm text-slate-400">Pool Solvency</div>
              <div className={`text-2xl font-bold mt-1 ${
                poolHealth.pool_solvency_ratio > 0.8 ? 'text-green-400' :
                poolHealth.pool_solvency_ratio > 0.5 ? 'text-yellow-400' :
                'text-red-400'
              }`}>
                {(poolHealth.pool_solvency_ratio * 100).toFixed(0)}%
              </div>
            </div>
          </div>
          <div className="mt-4 p-3 bg-slate-800/50 rounded text-sm text-slate-300">
            📊 {poolHealth.recommendation}
          </div>
        </div>
      )}

      {/* Benchmark Comparison */}
      {comparison && (
        <div className="bg-gradient-to-br from-blue-900/30 to-cyan-900/30 border border-blue-700/50 rounded-lg p-6 mb-6">
          <h3 className="text-lg font-bold text-blue-200 mb-4">📊 Benchmark Comparison vs Competitors</h3>
          <div className="grid grid-cols-2 gap-6">
            <div>
              <div className="text-sm text-slate-400 mb-2">Your Inventory Days</div>
              <div className="text-4xl font-bold text-blue-300">{comparison.your_inventory_days}</div>
              <div className="text-xs text-slate-400 mt-1">days of inventory</div>
            </div>
            <div>
              <div className="text-sm text-slate-400 mb-2">Competitor Average</div>
              <div className="text-4xl font-bold text-slate-400">{comparison.benchmark_days}</div>
              <div className="text-xs text-slate-400 mt-1">industry benchmark</div>
            </div>
          </div>

          <div className={`mt-6 p-4 rounded-lg ${
            comparison.gap_days > 20 ? 'bg-red-900/40 border border-red-600' :
            comparison.gap_days > 10 ? 'bg-yellow-900/40 border border-yellow-600' :
            'bg-green-900/40 border border-green-600'
          }`}>
            <div className="font-bold text-white mb-2">
              {comparison.gap_days > 0 ? '⚠️' : '✅'} You're {Math.abs(comparison.gap_days)} days {comparison.gap_days > 0 ? 'behind' : 'ahead'}
            </div>
            <div className="text-sm text-slate-300">
              Opportunity cost: <span className="font-bold text-white">${(comparison.opportunity_loss / 1000).toFixed(1)}K/year</span>
            </div>
            <div className="text-sm text-slate-300 mt-2">{comparison.improvement_recommendation}</div>
          </div>
        </div>
      )}

      {/* Demand Arbitrage Trends */}
      {trends.length > 0 && (
        <div className="mb-6">
          <h3 className="text-lg font-bold text-white mb-4">🎯 Demand Trend Arbitrage Opportunities</h3>
          <div className="space-y-3">
            {trends.map((trend, idx) => (
              <div key={idx} className="bg-slate-900/50 border border-slate-700 rounded-lg p-4">
                <div className="flex items-start justify-between mb-2">
                  <div>
                    <div className="font-semibold text-white">{trend.signal_type} Trend: {trend.sku}</div>
                    <div className="text-sm text-slate-400 mt-1">Strength: {(trend.signal_strength * 100).toFixed(0)}%</div>
                  </div>
                  <div className="text-right">
                    <div className="text-lg font-bold text-green-400">+${trend.potential_profit.toFixed(0)}</div>
                    <div className="text-xs text-slate-400">potential profit</div>
                  </div>
                </div>
                <div className="text-sm text-slate-300">
                  Effect in {trend.days_to_effect} days • Target: {trend.target_regions?.join(', ') || 'Multiple regions'}
                </div>
              </div>
            ))}
          </div>
        </div>
      )}

      {/* Insurance Enrollment CTA */}
      <div className="bg-gradient-to-r from-green-900/30 to-emerald-900/30 border border-green-700/50 rounded-lg p-6">
        <h3 className="text-lg font-bold text-green-200 mb-3">🛡️ Zero-Stockout Insurance</h3>
        <p className="text-slate-300 mb-4">Enroll your high-value items and get reimbursed if they stockout</p>
        <button
          onClick={() => enrollInsurance('sample-id')}
          disabled={loading}
          className="bg-gradient-to-r from-green-600 to-emerald-600 hover:from-green-500 hover:to-emerald-500 text-white font-bold py-2 px-4 rounded-lg transition disabled:opacity-50"
        >
          {loading ? 'Processing...' : '✨ Enroll Insurance Now'}
        </button>
      </div>
    </div>
  );
}
