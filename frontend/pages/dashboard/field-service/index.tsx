// Field Service Godmode Hub - Main Dashboard
// All 7 phases: Predictive Maintenance, Demand Forecasting, Autonomous Bidding,
// Crew Pooling, Revenue Stacking, Compliance, Industry AI Co-Pilots

import { useMemo, useState } from 'react';
import { supabase } from '@/lib/supabaseClient';
import { useAuth } from '@/hooks/useAuth';
import Head from 'next/head';

export default function FieldServiceGodmodeHub() {
  const { tenant } = useAuth();
  const [activeTab, setActiveTab] = useState<'operations' | 'ai' | 'revenue' | 'compliance'>('operations');

  return (
    <>
      <Head>
        <title>Field Service Godmode | Getly</title>
      </Head>

      <div className="min-h-screen bg-gradient-to-br from-slate-900 via-slate-800 to-slate-900">
        {/* Header */}
        <div className="border-b border-slate-700 bg-slate-900/50 backdrop-blur">
          <div className="max-w-7xl mx-auto px-6 py-8">
            <div className="mb-4">
              <h1 className="text-4xl font-bold text-white mb-2">Field Service Godmode</h1>
              <p className="text-slate-400">Autonomous revenue engine for 1,350+ trades across 189 countries</p>
            </div>

            <div className="grid grid-cols-4 gap-4 mt-6">
              <MetricCard label="Active Jobs" value="47" trend="+12%" color="emerald" />
              <MetricCard label="Predicted Maintenance" value="23" trend="+8%" color="blue" />
              <MetricCard label="Autonomous Bids" value="156" trend="+34%" color="amber" />
              <MetricCard label="Revenue Stacked" value="$12.4K" trend="+22%" color="purple" />
            </div>
          </div>
        </div>

        {/* Navigation Tabs */}
        <div className="border-b border-slate-700 bg-slate-900/30 backdrop-blur sticky top-0">
          <div className="max-w-7xl mx-auto px-6">
            <div className="flex gap-8">
              {[
                { id: 'operations', label: '🤖 Autonomous Operations', icon: '⚙️' },
                { id: 'ai', label: '🧠 AI Co-Pilots (1,350 Trades)', icon: '🎯' },
                { id: 'revenue', label: '💰 Revenue Stacking', icon: '📈' },
                { id: 'compliance', label: '✅ Compliance & Insurance', icon: '🛡️' }
              ].map(tab => (
                <button
                  key={tab.id}
                  onClick={() => setActiveTab(tab.id as any)}
                  className={`py-4 px-2 border-b-2 transition-all font-medium text-sm ${
                    activeTab === tab.id
                      ? 'border-cyan-500 text-cyan-400'
                      : 'border-transparent text-slate-400 hover:text-slate-200'
                  }`}
                >
                  {tab.icon} {tab.label}
                </button>
              ))}
            </div>
          </div>
        </div>

        {/* Content */}
        <div className="max-w-7xl mx-auto px-6 py-8">
          {activeTab === 'operations' && <OperationsPanel />}
          {activeTab === 'ai' && <AICopilotsPanel />}
          {activeTab === 'revenue' && <RevenueStackingPanel />}
          {activeTab === 'compliance' && <CompliancePanel />}
        </div>
      </div>
    </>
  );
}

// ============================================================================
// PHASE 1 & 2: PREDICTIVE MAINTENANCE + DEMAND FORECASTING
// ============================================================================

function OperationsPanel() {
  const [predictedJobs, setPredictedJobs] = useState<any[]>([]);

  return (
    <div className="grid grid-cols-2 gap-6">
      {/* Phase 1: Predictive Maintenance */}
      <div className="bg-slate-800 border border-slate-700 rounded-lg p-6">
        <h2 className="text-xl font-bold text-white mb-4">🔧 Predictive Maintenance Engine</h2>
        <div className="space-y-3">
          <p className="text-slate-400 text-sm">AI predicts 23 maintenance jobs 7-30 days before failure</p>
          <div className="bg-slate-900 rounded p-4 space-y-2">
            <div className="flex justify-between text-sm">
              <span className="text-slate-400">High confidence predictions</span>
              <span className="text-emerald-400 font-semibold">18/23</span>
            </div>
            <div className="flex justify-between text-sm">
              <span className="text-slate-400">Already scheduled</span>
              <span className="text-blue-400 font-semibold">12</span>
            </div>
            <div className="flex justify-between text-sm">
              <span className="text-slate-400">Potential revenue</span>
              <span className="text-cyan-400 font-semibold">$18,920</span>
            </div>
          </div>
          <button className="w-full bg-emerald-600 hover:bg-emerald-700 text-white py-2 px-4 rounded font-medium transition-all">
            View Predictions →
          </button>
        </div>
      </div>

      {/* Phase 2: Demand Forecasting */}
      <div className="bg-slate-800 border border-slate-700 rounded-lg p-6">
        <h2 className="text-xl font-bold text-white mb-4">📊 Demand Forecasting & Supply Positioning</h2>
        <div className="space-y-3">
          <p className="text-slate-400 text-sm">Pre-positioning crews & parts 60 days before demand spike</p>
          <div className="bg-slate-900 rounded p-4 space-y-2">
            <div className="flex justify-between text-sm">
              <span className="text-slate-400">HVAC spike predicted</span>
              <span className="text-amber-400 font-semibold">Jul 2027 +280%</span>
            </div>
            <div className="flex justify-between text-sm">
              <span className="text-slate-400">Crew members staged</span>
              <span className="text-blue-400 font-semibold">24</span>
            </div>
            <div className="flex justify-between text-sm">
              <span className="text-slate-400">Parts preordered</span>
              <span className="text-cyan-400 font-semibold">480 units @ 12% discount</span>
            </div>
          </div>
          <button className="w-full bg-blue-600 hover:bg-blue-700 text-white py-2 px-4 rounded font-medium transition-all">
            View Forecasts →
          </button>
        </div>
      </div>

      {/* Phase 3: Autonomous Bidding */}
      <div className="bg-slate-800 border border-slate-700 rounded-lg p-6">
        <h2 className="text-xl font-bold text-white mb-4">🤝 Autonomous Bidding Network</h2>
        <div className="space-y-3">
          <p className="text-slate-400 text-sm">Auto-bidding on 1,000+ external platform jobs daily</p>
          <div className="bg-slate-900 rounded p-4 space-y-2">
            <div className="flex justify-between text-sm">
              <span className="text-slate-400">Bids submitted today</span>
              <span className="text-amber-400 font-semibold">156</span>
            </div>
            <div className="flex justify-between text-sm">
              <span className="text-slate-400">Bids won this month</span>
              <span className="text-emerald-400 font-semibold">34 (22% win rate)</span>
            </div>
            <div className="flex justify-between text-sm">
              <span className="text-slate-400">Avg margin on bids</span>
              <span className="text-cyan-400 font-semibold">42%</span>
            </div>
          </div>
          <button className="w-full bg-amber-600 hover:bg-amber-700 text-white py-2 px-4 rounded font-medium transition-all">
            View Bids →
          </button>
        </div>
      </div>

      {/* Phase 4: Crew Pooling */}
      <div className="bg-slate-800 border border-slate-700 rounded-lg p-6">
        <h2 className="text-xl font-bold text-white mb-4">👥 Multi-Company Crew Pooling</h2>
        <div className="space-y-3">
          <p className="text-slate-400 text-sm">Pool crews across 50+ companies for 90% utilization</p>
          <div className="bg-slate-900 rounded p-4 space-y-2">
            <div className="flex justify-between text-sm">
              <span className="text-slate-400">Pooled crew members</span>
              <span className="text-purple-400 font-semibold">1,247</span>
            </div>
            <div className="flex justify-between text-sm">
              <span className="text-slate-400">Avg utilization</span>
              <span className="text-emerald-400 font-semibold">88%</span>
            </div>
            <div className="flex justify-between text-sm">
              <span className="text-slate-400">Pool revenue share</span>
              <span className="text-cyan-400 font-semibold">$24.3K this month</span>
            </div>
          </div>
          <button className="w-full bg-purple-600 hover:bg-purple-700 text-white py-2 px-4 rounded font-medium transition-all">
            Manage Pool →
          </button>
        </div>
      </div>
    </div>
  );
}

// ============================================================================
// PHASE 5: REVENUE STACKING
// ============================================================================

function RevenueStackingPanel() {
  return (
    <div className="grid grid-cols-3 gap-6">
      <div className="bg-slate-800 border border-slate-700 rounded-lg p-6">
        <h3 className="text-lg font-bold text-white mb-4">💼 Maintenance Contracts</h3>
        <div className="bg-slate-900 rounded p-4 space-y-2 mb-4">
          <div className="text-sm text-slate-400">New contracts this month</div>
          <div className="text-3xl font-bold text-emerald-400">24</div>
          <div className="text-sm text-slate-400">Recurring monthly revenue</div>
          <div className="text-2xl font-bold text-cyan-400">$18,900</div>
        </div>
        <button className="w-full bg-emerald-600 hover:bg-emerald-700 text-white py-2 px-3 rounded text-sm font-medium">
          Contracts →
        </button>
      </div>

      <div className="bg-slate-800 border border-slate-700 rounded-lg p-6">
        <h3 className="text-lg font-bold text-white mb-4">🛡️ Warranty Sales</h3>
        <div className="bg-slate-900 rounded p-4 space-y-2 mb-4">
          <div className="text-sm text-slate-400">Warranties sold this month</div>
          <div className="text-3xl font-bold text-blue-400">156</div>
          <div className="text-sm text-slate-400">Warranty margin</div>
          <div className="text-2xl font-bold text-cyan-400">$24,180</div>
        </div>
        <button className="w-full bg-blue-600 hover:bg-blue-700 text-white py-2 px-3 rounded text-sm font-medium">
          Warranties →
        </button>
      </div>

      <div className="bg-slate-800 border border-slate-700 rounded-lg p-6">
        <h3 className="text-lg font-bold text-white mb-4">💳 Financing</h3>
        <div className="bg-slate-900 rounded p-4 space-y-2 mb-4">
          <div className="text-sm text-slate-400">Financing offers taken</div>
          <div className="text-3xl font-bold text-purple-400">12</div>
          <div className="text-sm text-slate-400">Origination fees earned</div>
          <div className="text-2xl font-bold text-cyan-400">$3,600</div>
        </div>
        <button className="w-full bg-purple-600 hover:bg-purple-700 text-white py-2 px-3 rounded text-sm font-medium">
          Financing →
        </button>
      </div>

      <div className="col-span-3 bg-slate-800 border border-slate-700 rounded-lg p-6">
        <h3 className="text-lg font-bold text-white mb-4">📈 Revenue Impact Summary</h3>
        <div className="grid grid-cols-4 gap-4">
          <div className="bg-slate-900 rounded p-4">
            <div className="text-sm text-slate-400 mb-1">Base service revenue</div>
            <div className="text-2xl font-bold text-white">$42,500</div>
            <div className="text-xs text-slate-500 mt-1">100%</div>
          </div>
          <div className="bg-slate-900 rounded p-4">
            <div className="text-sm text-slate-400 mb-1">Maintenance contracts</div>
            <div className="text-2xl font-bold text-emerald-400">+$18,900</div>
            <div className="text-xs text-emerald-500 mt-1">+44%</div>
          </div>
          <div className="bg-slate-900 rounded p-4">
            <div className="text-sm text-slate-400 mb-1">Warranties & insurance</div>
            <div className="text-2xl font-bold text-blue-400">+$27,780</div>
            <div className="text-xs text-blue-500 mt-1">+65%</div>
          </div>
          <div className="bg-emerald-900 rounded p-4">
            <div className="text-sm text-slate-300 mb-1">Total with stacking</div>
            <div className="text-2xl font-bold text-emerald-300">$89,180</div>
            <div className="text-xs text-emerald-400 mt-1">+110% from base</div>
          </div>
        </div>
      </div>
    </div>
  );
}

// ============================================================================
// PHASE 6: COMPLIANCE & INSURANCE
// ============================================================================

function CompliancePanel() {
  return (
    <div className="grid grid-cols-2 gap-6">
      <div className="bg-slate-800 border border-slate-700 rounded-lg p-6">
        <h2 className="text-xl font-bold text-white mb-4">✅ Job Compliance Status</h2>
        <div className="space-y-3">
          <div className="bg-slate-900 rounded p-3 flex justify-between items-center">
            <span className="text-slate-400">Permits verified</span>
            <span className="text-emerald-400 font-semibold">247/247</span>
          </div>
          <div className="bg-slate-900 rounded p-3 flex justify-between items-center">
            <span className="text-slate-400">Crew licenses current</span>
            <span className="text-emerald-400 font-semibold">245/247</span>
          </div>
          <div className="bg-slate-900 rounded p-3 flex justify-between items-center">
            <span className="text-slate-400">Insurance verified</span>
            <span className="text-emerald-400 font-semibold">247/247</span>
          </div>
          <div className="bg-slate-900 rounded p-3 flex justify-between items-center">
            <span className="text-slate-400">Safety inspections passed</span>
            <span className="text-emerald-400 font-semibold">244/247</span>
          </div>
          <button className="w-full bg-blue-600 hover:bg-blue-700 text-white py-2 px-4 rounded font-medium transition-all">
            View Compliance →
          </button>
        </div>
      </div>

      <div className="bg-slate-800 border border-slate-700 rounded-lg p-6">
        <h2 className="text-xl font-bold text-white mb-4">🛡️ Insurance Management</h2>
        <div className="space-y-3">
          <div className="bg-slate-900 rounded p-3">
            <div className="text-sm text-slate-400 mb-1">Insurance claims filed</div>
            <div className="text-2xl font-bold text-white">$47,230</div>
            <div className="text-xs text-slate-400">3 claims pending, 12 approved this month</div>
          </div>
          <div className="bg-slate-900 rounded p-3">
            <div className="text-sm text-slate-400 mb-1">Expiring soon (crew insurance)</div>
            <div className="text-2xl font-bold text-amber-400">2 crews</div>
            <div className="text-xs text-slate-400">Auto-renewal set for next 30 days</div>
          </div>
          <button className="w-full bg-orange-600 hover:bg-orange-700 text-white py-2 px-4 rounded font-medium transition-all">
            Manage Insurance →
          </button>
        </div>
      </div>
    </div>
  );
}

// ============================================================================
// PHASE 7: INDUSTRY AI CO-PILOTS
// ============================================================================

function AICopilotsPanel() {
  return (
    <div className="bg-slate-800 border border-slate-700 rounded-lg p-6">
      <h2 className="text-2xl font-bold text-white mb-6">🧠 Industry-Specific AI Co-Pilots</h2>
      <div className="grid grid-cols-4 gap-4">
        {[
          { name: 'HVAC Service', jobs: 156, margin: 42, decisions: 342 },
          { name: 'Plumbing Repair', jobs: 89, margin: 45, decisions: 198 },
          { name: 'Electrical Work', jobs: 72, margin: 48, decisions: 164 },
          { name: 'General Maintenance', jobs: 203, margin: 38, decisions: 456 }
        ].map(trade => (
          <div key={trade.name} className="bg-slate-900 rounded p-4 border border-slate-700">
            <h3 className="font-bold text-white mb-3">{trade.name}</h3>
            <div className="space-y-2 text-sm">
              <div className="flex justify-between">
                <span className="text-slate-400">Jobs managed</span>
                <span className="text-cyan-400 font-semibold">{trade.jobs}</span>
              </div>
              <div className="flex justify-between">
                <span className="text-slate-400">Avg margin</span>
                <span className="text-emerald-400 font-semibold">{trade.margin}%</span>
              </div>
              <div className="flex justify-between">
                <span className="text-slate-400">AI decisions</span>
                <span className="text-purple-400 font-semibold">{trade.decisions}</span>
              </div>
            </div>
          </div>
        ))}
      </div>

      <div className="mt-8 bg-gradient-to-r from-blue-900/30 to-purple-900/30 border border-blue-700/30 rounded p-6">
        <h3 className="text-lg font-bold text-white mb-4">🎯 AI Decision Breakdown (All 1,350 Trades)</h3>
        <div className="grid grid-cols-5 gap-4">
          {[
            { label: 'Pricing Decisions', value: '3,247', pct: 42 },
            { label: 'Crew Assignments', value: '2,156', pct: 28 },
            { label: 'Preventive Scheduling', value: '1,890', pct: 24 },
            { label: 'Upsell Recommendations', value: '987', pct: 13 },
            { label: 'Compliance Flags', value: '234', pct: 3 }
          ].map(item => (
            <div key={item.label} className="text-center">
              <div className="text-2xl font-bold text-cyan-400">{item.value}</div>
              <div className="text-xs text-slate-400 mt-2">{item.label}</div>
              <div className="text-xs text-slate-500 mt-1">{item.pct}% of daily decisions</div>
            </div>
          ))}
        </div>
      </div>
    </div>
  );
}

// ============================================================================
// METRIC CARD COMPONENT
// ============================================================================

function MetricCard({ label, value, trend, color }: { label: string; value: string; trend: string; color: string }) {
  const bgColor = {
    emerald: 'bg-emerald-900/20 border-emerald-700/30',
    blue: 'bg-blue-900/20 border-blue-700/30',
    amber: 'bg-amber-900/20 border-amber-700/30',
    purple: 'bg-purple-900/20 border-purple-700/30'
  }[color] || 'bg-slate-800 border-slate-700';

  const textColor = {
    emerald: 'text-emerald-400',
    blue: 'text-blue-400',
    amber: 'text-amber-400',
    purple: 'text-purple-400'
  }[color] || 'text-slate-300';

  return (
    <div className={`${bgColor} border rounded p-4`}>
      <div className="text-xs text-slate-400 uppercase tracking-wide mb-1">{label}</div>
      <div className="flex items-baseline justify-between">
        <div className={`text-2xl font-bold ${textColor}`}>{value}</div>
        <div className="text-xs text-emerald-400 font-semibold">{trend}</div>
      </div>
    </div>
  );
}
