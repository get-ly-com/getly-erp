import React, { useState, useEffect } from 'react';

export default function RevenueIntelligence() {
  const [tenantId, setTenantId] = useState<string>('');
  const [activeTab, setActiveTab] = useState<'pipeline' | 'forecast' | 'competitive' | 'commission' | 'coaching'>('pipeline');
  const [data, setData] = useState<any>(null);
  const [loading, setLoading] = useState(false);

  useEffect(() => {
    if (tenantId) loadData();
  }, [tenantId, activeTab]);

  async function loadData() {
    setLoading(true);
    try {
      let response;
      switch (activeTab) {
        case 'pipeline':
          response = await fetch(`/api/revenue/pipeline?tenantId=${tenantId}&summary=true`);
          break;
        case 'forecast':
          response = await fetch(`/api/revenue/forecasting?tenantId=${tenantId}`);
          break;
        case 'competitive':
          response = await fetch(`/api/revenue/competitive?tenantId=${tenantId}&winloss=true`);
          break;
        default:
          response = await fetch(`/api/revenue/pipeline?tenantId=${tenantId}&summary=true`);
      }
      const result = await response.json();
      setData(result);
    } catch (error) {
      console.error('Failed to load data:', error);
    } finally {
      setLoading(false);
    }
  }

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800 p-6">
      <div className="max-w-7xl mx-auto">
        {/* Header */}
        <div className="mb-8">
          <h1 className="text-4xl font-bold text-white mb-2">Revenue Intelligence</h1>
          <p className="text-slate-300">AI-powered pipeline, forecasting, competition, commissions & churn prevention</p>
        </div>

        {/* Tab Navigation */}
        <div className="flex gap-2 mb-6 border-b border-slate-700">
          {[
            { key: 'pipeline', label: '📊 Pipeline', icon: '🎯' },
            { key: 'forecast', label: '📈 Forecasting', icon: '🔮' },
            { key: 'competitive', label: '🏆 Competitive', icon: '⚔️' },
            { key: 'commission', label: '💰 Commission', icon: '💸' },
            { key: 'coaching', label: '🎓 Coaching', icon: '👨‍🏫' },
          ].map(tab => (
            <button
              key={tab.key}
              onClick={() => setActiveTab(tab.key as typeof activeTab)}
              className={`px-4 py-3 font-semibold transition-all ${
                activeTab === tab.key
                  ? 'text-blue-400 border-b-2 border-blue-400'
                  : 'text-slate-400 hover:text-slate-300'
              }`}
            >
              {tab.icon} {tab.label}
            </button>
          ))}
        </div>

        {/* Content */}
        <div className="bg-slate-800 rounded-lg shadow-xl border border-slate-700 p-6">
          {loading ? (
            <div className="text-center py-12 text-slate-300">Loading...</div>
          ) : (
            <>
              {activeTab === 'pipeline' && (
                <div className="space-y-6">
                  <div className="grid grid-cols-4 gap-4">
                    <div className="bg-blue-900/30 p-4 rounded-lg border border-blue-700/30">
                      <div className="text-sm text-blue-200">Total Pipeline</div>
                      <div className="text-3xl font-bold text-blue-100 mt-2">
                        ${(data?.total_pipeline / 1000).toFixed(1)}K
                      </div>
                    </div>
                    <div className="bg-purple-900/30 p-4 rounded-lg border border-purple-700/30">
                      <div className="text-sm text-purple-200">Weighted Forecast</div>
                      <div className="text-3xl font-bold text-purple-100 mt-2">
                        ${(data?.weighted_forecast / 1000).toFixed(1)}K
                      </div>
                    </div>
                    <div className="bg-green-900/30 p-4 rounded-lg border border-green-700/30">
                      <div className="text-sm text-green-200">Avg Win Prob</div>
                      <div className="text-3xl font-bold text-green-100 mt-2">
                        {(data?.avg_win_probability * 100).toFixed(0)}%
                      </div>
                    </div>
                    <div className="bg-red-900/30 p-4 rounded-lg border border-red-700/30">
                      <div className="text-sm text-red-200">Deals At Risk</div>
                      <div className="text-3xl font-bold text-red-100 mt-2">{data?.deals_at_risk || 0}</div>
                    </div>
                  </div>
                </div>
              )}

              {activeTab === 'forecast' && (
                <div className="space-y-4">
                  <h3 className="text-lg font-bold text-white">Revenue Forecast</h3>
                  <p className="text-slate-300">AI-generated forecasts by quarter with confidence scoring</p>
                </div>
              )}

              {activeTab === 'competitive' && (
                <div className="space-y-4">
                  <h3 className="text-lg font-bold text-white">Competitive Analysis</h3>
                  <div className="grid grid-cols-3 gap-4">
                    <div className="bg-slate-700/50 p-4 rounded-lg">
                      <div className="text-sm text-slate-300">Win Rate</div>
                      <div className="text-2xl font-bold text-white mt-2">
                        {data?.win_rate?.toFixed(1)}%
                      </div>
                    </div>
                    <div className="bg-slate-700/50 p-4 rounded-lg">
                      <div className="text-sm text-slate-300">Top Competitor</div>
                      <div className="text-lg font-bold text-white mt-2">{data?.top_competitor}</div>
                    </div>
                    <div className="bg-slate-700/50 p-4 rounded-lg">
                      <div className="text-sm text-slate-300">Top Loss Reason</div>
                      <div className="text-sm font-bold text-white mt-2">{data?.top_loss_reason}</div>
                    </div>
                  </div>
                </div>
              )}

              {activeTab === 'commission' && (
                <div className="space-y-4">
                  <h3 className="text-lg font-bold text-white">Commission Management</h3>
                  <p className="text-slate-300">Automated commission calculations, payouts, and revenue recognition</p>
                </div>
              )}

              {activeTab === 'coaching' && (
                <div className="space-y-4">
                  <h3 className="text-lg font-bold text-white">Sales Coaching & Churn Prevention</h3>
                  <p className="text-slate-300">AI-powered coaching recommendations and customer health scoring</p>
                </div>
              )}
            </>
          )}
        </div>

        {/* Quick Stats Footer */}
        <div className="grid grid-cols-5 gap-4 mt-6">
          <div className="bg-slate-700/50 p-4 rounded-lg border border-slate-600">
            <div className="text-sm text-slate-400">Pipeline Health</div>
            <div className="text-2xl font-bold text-green-400 mt-1">📈 Strong</div>
          </div>
          <div className="bg-slate-700/50 p-4 rounded-lg border border-slate-600">
            <div className="text-sm text-slate-400">Forecast Accuracy</div>
            <div className="text-2xl font-bold text-blue-400 mt-1">87%</div>
          </div>
          <div className="bg-slate-700/50 p-4 rounded-lg border border-slate-600">
            <div className="text-sm text-slate-400">Rep Performance</div>
            <div className="text-2xl font-bold text-purple-400 mt-1">12/15</div>
          </div>
          <div className="bg-slate-700/50 p-4 rounded-lg border border-slate-600">
            <div className="text-sm text-slate-400">Churn Risk</div>
            <div className="text-2xl font-bold text-yellow-400 mt-1">3 Accts</div>
          </div>
          <div className="bg-slate-700/50 p-4 rounded-lg border border-slate-600">
            <div className="text-sm text-slate-400">Commissions Ready</div>
            <div className="text-2xl font-bold text-green-400 mt-1">$850K</div>
          </div>
        </div>
      </div>
    </div>
  );
}
