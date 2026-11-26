'use client';

import { useEffect, useState } from 'react';
import { supabase } from '@/lib/supabase';
import { LineChart, Line, XAxis, YAxis, CartesianGrid, Tooltip, Legend, ResponsiveContainer, AreaChart, Area, BarChart, Bar } from 'recharts';

interface CohortMetrics {
  adoption_rate: number;
  cohort_size: number;
  growth_rate_weekly: number;
  days_to_50_percent: number;
  days_to_90_percent: number;
  avg_switching_cost: number;
}

interface SwitchingCost {
  category: string;
  amount: number;
  percentage: number;
}

interface AdoptionPoint {
  days: number;
  percentage: number;
}

interface CompetitorAnalysis {
  name: string;
  barrier_strength: number;
  network_effect_score: number;
  defensibility: string;
}

interface RetentionData {
  timeframe: string;
  retention_rate: number;
  churn_rate: number;
}

interface PageMonopolyState {
  cohortMetrics: CohortMetrics | null;
  switchingCosts: SwitchingCost[];
  adoptionCurve: AdoptionPoint[];
  competitors: CompetitorAnalysis[];
  retentionProbability: number;
  retentionData: RetentionData[];
  monopolyScore: number;
  loading: boolean;
  error: string | null;
}

export default function PageMonopoly() {
  const [state, setState] = useState<PageMonopolyState>({
    cohortMetrics: null,
    switchingCosts: [],
    adoptionCurve: [],
    competitors: [],
    retentionProbability: 0,
    retentionData: [],
    monopolyScore: 0,
    loading: true,
    error: null,
  });

  useEffect(() => {
    const fetchMonopolyData = async () => {
      try {
        const { data: cohortData, error: cohortError } = await supabase.rpc('get_cohort_metrics');
        if (cohortError) throw cohortError;

        const { data: switchingData, error: switchingError } = await supabase.rpc('get_switching_costs');
        if (switchingError) throw switchingError;

        const { data: adoptionData, error: adoptionError } = await supabase.rpc('get_adoption_curve');
        if (adoptionError) throw adoptionError;

        const { data: competitorData, error: competitorError } = await supabase.rpc('get_competitor_barrier_analysis');
        if (competitorError) throw competitorError;

        const { data: retentionData, error: retentionError } = await supabase.rpc('predict_retention_probability');
        if (retentionError) throw retentionError;

        const { data: retentionTimeseriesData, error: retentionTimeseriesError } = await supabase.rpc('get_retention_timeseries', { p_months: 12 });
        if (retentionTimeseriesError) throw retentionTimeseriesError;

        const { data: monopolyScoreData, error: monopolyScoreError } = await supabase.rpc('calculate_monopoly_score');
        if (monopolyScoreError) throw monopolyScoreError;

        setState(prev => ({
          ...prev,
          cohortMetrics: cohortData,
          switchingCosts: switchingData || [],
          adoptionCurve: adoptionData || [],
          competitors: competitorData || [],
          retentionProbability: retentionData?.probability || 0,
          retentionData: retentionTimeseriesData || [],
          monopolyScore: monopolyScoreData?.score || 0,
          loading: false,
        }));
      } catch (err) {
        setState(prev => ({
          ...prev,
          error: err instanceof Error ? err.message : 'Failed to fetch monopoly data',
          loading: false,
        }));
      }
    };

    fetchMonopolyData();

    // Real-time subscription
    const channel = supabase
      .channel('monopoly-updates')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'cohort_metrics' }, fetchMonopolyData)
      .subscribe();

    return () => {
      channel.unsubscribe();
    };
  }, []);

  if (state.loading) {
    return (
      <div className="min-h-screen bg-gradient-to-br from-slate-900 via-slate-800 to-slate-900 dark:bg-slate-950 p-6 flex items-center justify-center">
        <div className="animate-pulse text-slate-400">Loading network analysis...</div>
      </div>
    );
  }

  const totalSwitchingCost = state.switchingCosts.reduce((sum, cost) => sum + cost.amount, 0);

  const monopolyColor =
    state.monopolyScore > 80 ? 'text-green-400' :
    state.monopolyScore > 50 ? 'text-cyan-400' :
    'text-amber-400';

  const monopolyBg =
    state.monopolyScore > 80 ? 'bg-green-500/10 border-green-500/50' :
    state.monopolyScore > 50 ? 'bg-cyan-500/10 border-cyan-500/50' :
    'bg-amber-500/10 border-amber-500/50';

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-slate-800 to-slate-900 dark:bg-slate-950 p-6">
      <div className="max-w-7xl mx-auto space-y-6">
        {/* Header */}
        <div>
          <h1 className="text-4xl font-bold text-white mb-2">Network Monopoly Score</h1>
          <p className="text-slate-400">Network strength, switching costs, and market defensibility</p>
        </div>

        {state.error && (
          <div className="bg-red-500/10 border border-red-500/50 text-red-200 p-4 rounded-lg">
            {state.error}
          </div>
        )}

        {/* Monopoly Score Card */}
        <div className={`rounded-lg border p-6 backdrop-blur ${monopolyBg}`}>
          <div className="flex items-center justify-between">
            <div>
              <h2 className="text-slate-300 text-lg mb-2">Network Monopoly Score</h2>
              <p className={`text-5xl font-bold mb-2 ${monopolyColor}`}>{state.monopolyScore}</p>
              <p className="text-slate-300 text-sm">
                {state.monopolyScore > 80 ? '🚀 Extreme Network Moat' :
                 state.monopolyScore > 50 ? '💪 Strong Network Effect' :
                 '⚠️ Moderate Competition'}
              </p>
            </div>
            <div className="text-right">
              <p className="text-slate-400 text-sm mb-2">Market Position</p>
              <p className="text-3xl font-bold text-white mb-3">{(state.retentionProbability * 100).toFixed(0)}%</p>
              <p className="text-slate-400 text-xs">Retention Probability</p>
            </div>
          </div>
        </div>

        {/* Key Metrics */}
        {state.cohortMetrics && (
          <div className="grid grid-cols-1 md:grid-cols-4 gap-4">
            <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-4">
              <p className="text-slate-400 text-xs mb-2 font-semibold">COHORT SIZE</p>
              <p className="text-2xl font-bold text-white">{(state.cohortMetrics.cohort_size / 1000).toFixed(1)}K</p>
              <p className="text-xs text-slate-400 mt-1">businesses</p>
            </div>

            <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-4">
              <p className="text-slate-400 text-xs mb-2 font-semibold">ADOPTION RATE</p>
              <p className="text-2xl font-bold text-cyan-400">{(state.cohortMetrics.adoption_rate * 100).toFixed(1)}%</p>
              <p className="text-xs text-slate-400 mt-1">of market</p>
            </div>

            <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-4">
              <p className="text-slate-400 text-xs mb-2 font-semibold">WEEKLY GROWTH</p>
              <p className="text-2xl font-bold text-green-400">{(state.cohortMetrics.growth_rate_weekly * 100).toFixed(1)}%</p>
              <p className="text-xs text-slate-400 mt-1">acceleration</p>
            </div>

            <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-4">
              <p className="text-slate-400 text-xs mb-2 font-semibold">AVG SWITCHING COST</p>
              <p className="text-2xl font-bold text-purple-400">${(state.cohortMetrics.avg_switching_cost / 1000).toFixed(0)}K</p>
              <p className="text-xs text-slate-400 mt-1">per customer</p>
            </div>
          </div>
        )}

        {/* Switching Cost Breakdown */}
        <div className="grid grid-cols-1 lg:grid-cols-2 gap-6">
          <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
            <h2 className="text-xl font-bold text-white mb-4">Switching Cost Breakdown</h2>
            <div className="space-y-3">
              {state.switchingCosts.map((cost, idx) => (
                <div key={idx} className="flex items-center justify-between">
                  <div>
                    <p className="text-white font-semibold">{cost.category}</p>
                    <p className="text-slate-400 text-sm">${(cost.amount / 1000).toFixed(1)}K per customer</p>
                  </div>
                  <div className="text-right">
                    <p className="text-cyan-400 font-bold">{cost.percentage}%</p>
                  </div>
                </div>
              ))}
            </div>

            <div className="mt-4 p-4 bg-slate-700/30 rounded-lg border border-slate-600/50">
              <p className="text-slate-400 text-sm mb-1">Total Lock-in Cost</p>
              <p className="text-2xl font-bold text-white">${(totalSwitchingCost / 1000).toFixed(0)}K</p>
              <p className="text-xs text-slate-400 mt-2">Cost for customer to switch providers</p>
            </div>
          </div>

          {/* Adoption Timeline */}
          <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
            <h2 className="text-xl font-bold text-white mb-4">Adoption Timeline</h2>
            {state.cohortMetrics && (
              <div className="space-y-4">
                <div className="p-3 bg-slate-700/30 rounded-lg border border-slate-600/50">
                  <div className="flex justify-between items-center mb-2">
                    <p className="text-white font-semibold">50% Market Penetration</p>
                    <span className="text-cyan-400 font-bold">{state.cohortMetrics.days_to_50_percent} days</span>
                  </div>
                  <p className="text-xs text-slate-400">Your cohort reached half market adoption</p>
                </div>

                <div className="p-3 bg-slate-700/30 rounded-lg border border-slate-600/50">
                  <div className="flex justify-between items-center mb-2">
                    <p className="text-white font-semibold">90% Market Penetration</p>
                    <span className="text-green-400 font-bold">{state.cohortMetrics.days_to_90_percent} days</span>
                  </div>
                  <p className="text-xs text-slate-400">Projected time to reach saturation</p>
                </div>

                <div className="mt-3 p-3 bg-blue-500/10 border border-blue-500/30 rounded-lg">
                  <p className="text-sm text-blue-200">
                    Your industry will hit 90% adoption in <span className="font-bold">{state.cohortMetrics.days_to_90_percent}</span> days. Network effects are accelerating.
                  </p>
                </div>
              </div>
            )}
          </div>
        </div>

        {/* Adoption Curve Chart */}
        {state.adoptionCurve.length > 0 && (
          <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
            <h2 className="text-xl font-bold text-white mb-4">Market Adoption Curve</h2>
            <div className="h-80">
              <ResponsiveContainer width="100%" height="100%">
                <AreaChart data={state.adoptionCurve}>
                  <defs>
                    <linearGradient id="colorAdoption" x1="0" y1="0" x2="0" y2="1">
                      <stop offset="5%" stopColor="#06b6d4" stopOpacity={0.3}/>
                      <stop offset="95%" stopColor="#06b6d4" stopOpacity={0}/>
                    </linearGradient>
                  </defs>
                  <CartesianGrid strokeDasharray="3 3" stroke="rgba(148, 163, 184, 0.2)" />
                  <XAxis dataKey="days" label={{ value: 'Days Since Launch', position: 'insideBottomRight', offset: -10 }} stroke="rgba(148, 163, 184, 0.5)" />
                  <YAxis label={{ value: 'Market Adoption %', angle: -90, position: 'insideLeft' }} stroke="rgba(148, 163, 184, 0.5)" />
                  <Tooltip contentStyle={{ backgroundColor: 'rgba(15, 23, 42, 0.95)', border: '1px solid rgba(148, 163, 184, 0.3)', borderRadius: '8px' }} />
                  <Area
                    type="monotone"
                    dataKey="percentage"
                    stroke="#06b6d4"
                    strokeWidth={2}
                    fillOpacity={1}
                    fill="url(#colorAdoption)"
                  />
                </AreaChart>
              </ResponsiveContainer>
            </div>
          </div>
        )}

        {/* Competitor Barrier Analysis */}
        <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
          <h2 className="text-xl font-bold text-white mb-4">Competitor Barrier Strength</h2>
          <div className="space-y-3">
            {state.competitors.map((competitor, idx) => (
              <div key={idx} className="p-4 bg-slate-700/30 rounded-lg border border-slate-600/50">
                <div className="flex items-center justify-between mb-3">
                  <h3 className="text-white font-bold">{competitor.name}</h3>
                  <span className={`px-3 py-1 rounded-full text-sm font-bold ${
                    competitor.barrier_strength > 80 ? 'bg-green-500/20 text-green-300' :
                    competitor.barrier_strength > 50 ? 'bg-cyan-500/20 text-cyan-300' :
                    'bg-amber-500/20 text-amber-300'
                  }`}>
                    {competitor.barrier_strength}% Defensible
                  </span>
                </div>

                <div className="grid grid-cols-2 gap-4 mb-3">
                  <div>
                    <p className="text-slate-400 text-xs mb-1">Barrier Strength</p>
                    <div className="w-full bg-slate-600/50 rounded-full h-2">
                      <div
                        className={`h-2 rounded-full ${
                          competitor.barrier_strength > 80 ? 'bg-green-500' :
                          competitor.barrier_strength > 50 ? 'bg-cyan-500' :
                          'bg-amber-500'
                        }`}
                        style={{ width: `${competitor.barrier_strength}%` }}
                      />
                    </div>
                  </div>
                  <div>
                    <p className="text-slate-400 text-xs mb-1">Network Effect Score</p>
                    <div className="w-full bg-slate-600/50 rounded-full h-2">
                      <div
                        className="h-2 rounded-full bg-purple-500"
                        style={{ width: `${competitor.network_effect_score}%` }}
                      />
                    </div>
                  </div>
                </div>

                <p className="text-xs text-slate-400">
                  <span className="font-semibold text-slate-300">Defensibility:</span> {competitor.defensibility}
                </p>
              </div>
            ))}
          </div>
        </div>

        {/* Retention Over Time */}
        {state.retentionData.length > 0 && (
          <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
            <h2 className="text-xl font-bold text-white mb-4">12-Month Retention Forecast</h2>
            <div className="h-64">
              <ResponsiveContainer width="100%" height="100%">
                <BarChart data={state.retentionData}>
                  <CartesianGrid strokeDasharray="3 3" stroke="rgba(148, 163, 184, 0.2)" />
                  <XAxis dataKey="timeframe" stroke="rgba(148, 163, 184, 0.5)" />
                  <YAxis stroke="rgba(148, 163, 184, 0.5)" label={{ value: 'Retention Rate %', angle: -90, position: 'insideLeft' }} />
                  <Tooltip contentStyle={{ backgroundColor: 'rgba(15, 23, 42, 0.95)', border: '1px solid rgba(148, 163, 184, 0.3)', borderRadius: '8px' }} />
                  <Legend />
                  <Bar dataKey="retention_rate" fill="#10b981" radius={[8, 8, 0, 0]} name="Retention Rate %" />
                  <Bar dataKey="churn_rate" fill="#ef4444" radius={[8, 8, 0, 0]} name="Churn Rate %" />
                </BarChart>
              </ResponsiveContainer>
            </div>
          </div>
        )}

        {/* Final Verdict */}
        <div className={`rounded-lg border p-6 backdrop-blur ${monopolyBg}`}>
          <h2 className="text-xl font-bold text-white mb-3">Market Position Verdict</h2>
          <div className="space-y-3 text-slate-300">
            <p>
              <span className="font-bold text-white">Your lock-in strength:</span> ${(totalSwitchingCost / 1000).toFixed(0)}K per customer
            </p>
            <p>
              <span className="font-bold text-white">Network defensibility:</span> {state.monopolyScore > 80 ? '95%+' : state.monopolyScore > 50 ? '70-85%' : '40-70%'} ({state.monopolyScore}/100)
            </p>
            <p>
              <span className="font-bold text-white">Switching probability:</span> {((1 - state.retentionProbability) * 100).toFixed(1)}% (network effects make switching nearly impossible)
            </p>
            <p className={`text-lg font-bold mt-4 ${monopolyColor}`}>
              {state.monopolyScore > 80
                ? '🚀 You own this market. Network monopoly is complete.'
                : state.monopolyScore > 50
                ? '💪 Strong position. Network effects are your moat.'
                : '⚠️ Moderate position. Build faster to defend.'}
            </p>
          </div>
        </div>
      </div>
    </div>
  );
}
