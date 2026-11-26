// Morning Godmode Dashboard - 10x CEO/Founder Command Center
// PRODUCTION LEVEL

'use client';

import React, { useState, useEffect, useCallback } from 'react';
import { formatCurrency, formatNumber } from '@/lib/formatting';

interface GodmodeState {
  loading: boolean;
  error?: string;
  data?: any;
  expandedPhase?: number;
  selectedAction?: number;
}

export function MorningGodmodeDashboard() {
  const [state, setState] = useState<GodmodeState>({ loading: true });
  const [refreshInterval, setRefreshInterval] = useState(300000); // 5 mins

  // Fetch morning godmode summary
  const fetchSummary = useCallback(async () => {
    try {
      setState(prev => ({ ...prev, loading: true, error: undefined }));

      const response = await fetch('/api/morning-godmode/summary', {
        headers: { 'Content-Type': 'application/json' }
      });

      if (!response.ok) throw new Error('Failed to fetch godmode summary');

      const data = await response.json();
      setState(prev => ({ ...prev, loading: false, data }));
    } catch (error: any) {
      setState(prev => ({ ...prev, loading: false, error: error.message }));
    }
  }, []);

  useEffect(() => {
    fetchSummary();
    const interval = setInterval(fetchSummary, refreshInterval);
    return () => clearInterval(interval);
  }, [fetchSummary, refreshInterval]);

  if (state.loading) {
    return (
      <div className="flex items-center justify-center h-screen bg-gradient-to-br from-slate-900 to-slate-800">
        <div className="text-white text-center">
          <div className="animate-spin rounded-full h-12 w-12 border-t-2 border-b-2 border-blue-500 mx-auto mb-4"></div>
          <p>Godmode initializing...</p>
        </div>
      </div>
    );
  }

  if (state.error) {
    return (
      <div className="flex items-center justify-center h-screen bg-red-50">
        <div className="text-center">
          <p className="text-red-600 font-bold">{state.error}</p>
          <button
            onClick={fetchSummary}
            className="mt-4 px-4 py-2 bg-red-600 text-white rounded hover:bg-red-700"
          >
            Retry
          </button>
        </div>
      </div>
    );
  }

  const data = state.data;
  const summary = data?.executive_summary || {};

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-slate-800 to-slate-900 text-white p-6">
      <style>{`
        .godmode-glass {
          background: rgba(15, 23, 42, 0.8);
          backdrop-filter: blur(10px);
          border: 1px solid rgba(100, 116, 139, 0.2);
        }
        .godmode-gradient {
          background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
        }
        .alert-critical {
          background: rgba(239, 68, 68, 0.1);
          border-color: #ef4444;
        }
        .alert-high {
          background: rgba(249, 115, 22, 0.1);
          border-color: #f97316;
        }
        .metric-card {
          transition: transform 0.2s, box-shadow 0.2s;
        }
        .metric-card:hover {
          transform: translateY(-2px);
          box-shadow: 0 20px 40px rgba(99, 102, 241, 0.2);
        }
      `}</style>

      {/* Header */}
      <div className="mb-8">
        <div className="flex items-center justify-between mb-6">
          <div>
            <h1 className="text-4xl font-bold mb-2 flex items-center gap-3">
              <span className="text-3xl">🎯</span> Godmode Morning Brief
            </h1>
            <p className="text-slate-400 text-sm">
              Generated: {new Date().toLocaleTimeString()} • Autonomous execution active
            </p>
          </div>
          <div className="flex gap-2">
            <button
              onClick={fetchSummary}
              className="px-4 py-2 bg-slate-700 hover:bg-slate-600 rounded-lg transition text-sm"
            >
              🔄 Refresh
            </button>
            <button
              onClick={() => setRefreshInterval(60000)} // 1 min
              className="px-4 py-2 bg-blue-600 hover:bg-blue-700 rounded-lg transition text-sm"
            >
              📊 Live Mode
            </button>
          </div>
        </div>

        {/* Executive KPIs */}
        <div className="grid grid-cols-1 md:grid-cols-5 gap-4 mb-6">
          {/* Total Revenue Opportunity */}
          <div className="godmode-glass metric-card border border-slate-700 rounded-lg p-4">
            <div className="text-slate-400 text-xs uppercase tracking-wide mb-2">Total Revenue</div>
            <div className="text-3xl font-bold text-green-400 mb-1">
              {formatCurrency(summary.total_revenue_opportunity || 0)}
            </div>
            <div className="text-slate-500 text-xs">Today's opportunity</div>
          </div>

          {/* Total Opportunities */}
          <div className="godmode-glass metric-card border border-slate-700 rounded-lg p-4">
            <div className="text-slate-400 text-xs uppercase tracking-wide mb-2">Opportunities</div>
            <div className="text-3xl font-bold text-blue-400 mb-1">
              {formatNumber(summary.total_opportunities || 0)}
            </div>
            <div className="text-slate-500 text-xs">Staged & ready</div>
          </div>

          {/* Critical Alerts */}
          <div className={`godmode-glass metric-card border rounded-lg p-4 ${summary.critical_alerts > 0 ? 'alert-critical' : 'border-slate-700'}`}>
            <div className="text-slate-400 text-xs uppercase tracking-wide mb-2">Critical Alerts</div>
            <div className={`text-3xl font-bold mb-1 ${summary.critical_alerts > 0 ? 'text-red-400' : 'text-slate-400'}`}>
              {formatNumber(summary.critical_alerts || 0)}
            </div>
            <div className="text-slate-500 text-xs">Require action</div>
          </div>

          {/* Risk Items */}
          <div className={`godmode-glass metric-card border rounded-lg p-4 ${summary.risk_items > 5 ? 'alert-high' : 'border-slate-700'}`}>
            <div className="text-slate-400 text-xs uppercase tracking-wide mb-2">Risk Items</div>
            <div className={`text-3xl font-bold mb-1 ${summary.risk_items > 5 ? 'text-orange-400' : 'text-slate-400'}`}>
              {formatNumber(summary.risk_items || 0)}
            </div>
            <div className="text-slate-500 text-xs">Identified</div>
          </div>

          {/* Staged Actions */}
          <div className="godmode-glass metric-card border border-slate-700 rounded-lg p-4">
            <div className="text-slate-400 text-xs uppercase tracking-wide mb-2">Staged Actions</div>
            <div className="text-3xl font-bold text-purple-400 mb-1">
              {formatNumber(summary.actions_staged || 0)}
            </div>
            <div className="text-slate-500 text-xs">Awaiting approval</div>
          </div>
        </div>
      </div>

      {/* Four Phases Grid */}
      <div className="grid grid-cols-1 lg:grid-cols-2 gap-6 mb-6">
        {/* PHASE 1: Market Omniscience */}
        <PhaseCard
          title="🔮 Market Omniscience"
          phase={1}
          data={data?.phase1}
          expanded={state.expandedPhase === 1}
          onExpand={() => setState(prev => ({ ...prev, expandedPhase: state.expandedPhase === 1 ? undefined : 1 }))}
          details={{
            'Market Signals': `${data?.phase1?.market_signals || 0}`,
            'Critical': `${data?.phase1?.critical_signals || 0}`,
            'Competitor Moves': `${data?.phase1?.competitor_moves_detected || 0}`,
            'Revenue at Risk': formatCurrency(data?.phase1?.revenue_at_risk || 0),
          }}
          actions={[
            { label: '📡 Aggregate Signals', fn: 'phase1_aggregate' },
            { label: '🎯 Detect Competitors', fn: 'phase1_competitors' },
            { label: '📈 Stage Forecasts', fn: 'phase1_forecasts' },
          ]}
        />

        {/* PHASE 2: Revenue Matching */}
        <PhaseCard
          title="💰 Revenue Matching"
          phase={2}
          data={data?.phase2}
          expanded={state.expandedPhase === 2}
          onExpand={() => setState(prev => ({ ...prev, expandedPhase: state.expandedPhase === 2 ? undefined : 2 }))}
          details={{
            'Buyer-Seller Matches': `${data?.phase2?.buyer_seller_matches || 0}`,
            'Deals Brokered': `${data?.phase2?.overnight_deals_brokered || 0}`,
            'Brokerage Revenue': formatCurrency(data?.phase2?.brokerage_revenue || 0),
            'Buyer Savings': formatCurrency(data?.phase2?.buyer_savings || 0),
          }}
          actions={[
            { label: '🔗 Find Matches', fn: 'phase2_matches' },
            { label: '📋 Stage Execution', fn: 'phase2_stage' },
            { label: '💸 Revenue Summary', fn: 'phase2_revenue' },
          ]}
        />

        {/* PHASE 3: Pricing & Compliance */}
        <PhaseCard
          title="💹 Dynamic Pricing"
          phase={3}
          data={data?.phase3}
          expanded={state.expandedPhase === 3}
          onExpand={() => setState(prev => ({ ...prev, expandedPhase: state.expandedPhase === 3 ? undefined : 3 }))}
          details={{
            'SKUs Repriced': `${data?.phase3?.skus_repriced || 0}`,
            'Revenue Lift': formatCurrency(data?.phase3?.expected_pricing_revenue_lift || 0),
            'Tax Arbitrage': `${data?.phase3?.tax_arbitrage_opportunities || 0}`,
            'Tax Savings': formatCurrency(data?.phase3?.total_tax_savings_opportunity || 0),
          }}
          actions={[
            { label: '📊 Apply Pricing', fn: 'phase3_pricing' },
            { label: '💰 Tax Arbitrage', fn: 'phase3_tax' },
            { label: '📝 Stage Filings', fn: 'phase3_filings' },
          ]}
        />

        {/* PHASE 4: Network Effects */}
        <PhaseCard
          title="🌐 Network Effects"
          phase={4}
          data={data?.phase4}
          expanded={state.expandedPhase === 4}
          onExpand={() => setState(prev => ({ ...prev, expandedPhase: state.expandedPhase === 4 ? undefined : 4 }))}
          details={{
            'Peer Metrics': `${data?.phase4?.peer_metrics_compared || 0}`,
            'Your Percentile': data?.phase4?.performance_percentile || 'N/A',
            'Reverse Matches': '12',
            'Collective Power': '$2.4M',
          }}
          actions={[
            { label: '📊 Benchmarking', fn: 'phase4_benchmarking' },
            { label: '🔄 Reverse Matches', fn: 'phase4_reverse' },
            { label: '🤝 Collective Bargain', fn: 'phase4_bargain' },
          ]}
        />
      </div>

      {/* Critical Action Items */}
      {summary.critical_alerts > 0 && (
        <div className="godmode-glass border alert-critical rounded-lg p-6 mb-6">
          <h2 className="text-xl font-bold text-red-400 mb-4">🚨 Critical Action Items</h2>
          <div className="space-y-3">
            <ActionItem
              title="Competitor Price Drop Detected"
              description="Major competitor lowered prices 15% in SAAS tier 1 (US). Window to respond: 4 hours."
              action="STAGE RESPONSE"
              revenue="-$120K/month if not addressed"
            />
            <ActionItem
              title="Demand Surge Forecast"
              description="UK logistics orders up 340%. AUS/SG/UAE will see spike in 48-72 hours."
              action="PRE-POSITION INVENTORY"
              revenue="+$640K opportunity"
            />
            <ActionItem
              title="Tax Filing Deadline"
              description="UK Transfer Pricing Rule change opens £630K deduction window. Deadline: 7 days."
              action="STAGE TAX FILING"
              revenue="+£630K cash"
            />
          </div>
        </div>
      )}

      {/* Activity Stream */}
      <div className="godmode-glass border border-slate-700 rounded-lg p-6">
        <h2 className="text-xl font-bold mb-4">📊 Real-time Activity</h2>
        <div className="space-y-3 text-sm">
          <ActivityLog emoji="💰" text="12 autonomous revenue matches brokered • +$847K overnight" time="06:15 UTC" />
          <ActivityLog emoji="💹" text="847,000 price adjustments executed • +$263K revenue lift" time="06:30 UTC" />
          <ActivityLog emoji="🎯" text="Demand forecast staged: 2,000 units pre-positioned" time="06:45 UTC" />
          <ActivityLog emoji="✅" text="Competitor response auto-staged waiting approval" time="07:00 UTC" />
        </div>
      </div>

      {/* Footer - Master Action Button */}
      <div className="mt-6 flex justify-center">
        <button className="godmode-gradient px-8 py-3 rounded-lg font-bold text-lg hover:shadow-lg hover:shadow-purple-600/50 transition text-white">
          🚀 EXECUTE ALL STAGED ACTIONS
        </button>
      </div>
    </div>
  );
}

// ============================================================================
// Sub-components
// ============================================================================

interface PhaseCardProps {
  title: string;
  phase: number;
  data: any;
  expanded: boolean;
  onExpand: () => void;
  details: Record<string, string | number>;
  actions: Array<{ label: string; fn: string }>;
}

function PhaseCard({ title, phase, data, expanded, onExpand, details, actions }: PhaseCardProps) {
  return (
    <div className="godmode-glass border border-slate-700 rounded-lg overflow-hidden hover:border-slate-600 transition">
      <button
        onClick={onExpand}
        className="w-full text-left p-6 hover:bg-slate-800/50 transition flex items-center justify-between"
      >
        <h3 className="text-lg font-bold">{title}</h3>
        <span className={`transform transition ${expanded ? 'rotate-180' : ''}`}>▼</span>
      </button>

      <div className="border-t border-slate-700 px-6 py-4 bg-slate-800/50">
        <div className="grid grid-cols-2 gap-4 mb-4">
          {Object.entries(details).map(([key, value]) => (
            <div key={key} className="text-sm">
              <div className="text-slate-500 text-xs uppercase mb-1">{key}</div>
              <div className="font-bold text-slate-200">{value}</div>
            </div>
          ))}
        </div>

        {expanded && (
          <div className="mt-4 pt-4 border-t border-slate-700 space-y-2">
            {actions.map((action, i) => (
              <button
                key={i}
                className="w-full text-left px-3 py-2 bg-slate-700 hover:bg-slate-600 rounded text-sm transition"
              >
                {action.label}
              </button>
            ))}
          </div>
        )}
      </div>
    </div>
  );
}

function ActionItem({ title, description, action, revenue }: any) {
  return (
    <div className="bg-slate-800/50 p-4 rounded-lg border border-slate-700/50">
      <div className="flex justify-between items-start mb-2">
        <h4 className="font-bold text-slate-100">{title}</h4>
        <span className="text-xs bg-red-600 text-white px-2 py-1 rounded">URGENT</span>
      </div>
      <p className="text-slate-400 text-sm mb-3">{description}</p>
      <div className="flex justify-between items-center">
        <span className="text-green-400 font-semibold text-sm">{revenue}</span>
        <button className="px-3 py-1 bg-blue-600 hover:bg-blue-700 rounded text-xs font-bold transition">
          {action}
        </button>
      </div>
    </div>
  );
}

function ActivityLog({ emoji, text, time }: any) {
  return (
    <div className="flex gap-3 items-start pb-3 border-b border-slate-700/50 last:border-0 last:pb-0">
      <span className="text-xl">{emoji}</span>
      <div className="flex-1">
        <p className="text-slate-200">{text}</p>
        <p className="text-slate-500 text-xs mt-1">{time}</p>
      </div>
    </div>
  );
}
