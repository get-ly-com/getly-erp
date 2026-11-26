'use client';

import { useEffect, useState } from 'react';
import { supabase } from '@/lib/supabase';
import { LineChart, Line, XAxis, YAxis, CartesianGrid, Tooltip, Legend, ResponsiveContainer, ScatterChart, Scatter } from 'recharts';

interface ConsensusTrend {
  timestamp: string;
  your_metric: number;
  peer_avg: number;
  percentile_90: number;
}

interface IndustryAdoption {
  metric: string;
  adoption_rate: number;
  timeline_days: number;
  top_performers_count: number;
}

interface RecommendationItem {
  title: string;
  description: string;
  confidence: number;
  impact: string;
}

interface PageConsensusState {
  trends: ConsensusTrend[];
  adoptions: IndustryAdoption[];
  recommendations: RecommendationItem[];
  marketTrend: { direction: 'up' | 'down' | 'stable'; strength: number; days_ahead: number };
  yourPosition: number;
  peerAvg: number;
  percentile90: number;
  loading: boolean;
  error: string | null;
}

export default function PageConsensus() {
  const [state, setState] = useState<PageConsensusState>({
    trends: [],
    adoptions: [],
    recommendations: [],
    marketTrend: { direction: 'stable', strength: 0, days_ahead: 0 },
    yourPosition: 0,
    peerAvg: 0,
    percentile90: 0,
    loading: true,
    error: null,
  });

  useEffect(() => {
    const fetchConsensusData = async () => {
      try {
        const { data: consensusData, error: consensusError } = await supabase.rpc(
          'get_industry_consensus',
          { p_days: 90 }
        );

        if (consensusError) throw consensusError;

        // Transform data for chart
        const trends = consensusData.trends.map((t: any) => ({
          timestamp: new Date(t.created_at).toLocaleDateString(),
          your_metric: t.your_value,
          peer_avg: t.peer_avg,
          percentile_90: t.percentile_90,
        }));

        setState(prev => ({
          ...prev,
          trends,
          adoptions: consensusData.top_performers || [],
          recommendations: consensusData.recommendations || [],
          marketTrend: consensusData.market_trend || { direction: 'stable', strength: 0, days_ahead: 0 },
          yourPosition: consensusData.your_position || 0,
          peerAvg: consensusData.peer_avg || 0,
          percentile90: consensusData.percentile_90 || 0,
          loading: false,
        }));
      } catch (err) {
        setState(prev => ({
          ...prev,
          error: err instanceof Error ? err.message : 'Failed to fetch consensus data',
          loading: false,
        }));
      }
    };

    fetchConsensusData();

    // Real-time subscription
    const channel = supabase
      .channel('consensus-updates')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'consensus_metrics' }, fetchConsensusData)
      .subscribe();

    return () => {
      channel.unsubscribe();
    };
  }, []);

  if (state.loading) {
    return (
      <div className="min-h-screen bg-gradient-to-br from-slate-900 via-slate-800 to-slate-900 dark:bg-slate-950 p-6 flex items-center justify-center">
        <div className="animate-pulse text-slate-400">Loading industry consensus...</div>
      </div>
    );
  }

  if (state.error) {
    return (
      <div className="min-h-screen bg-gradient-to-br from-slate-900 via-slate-800 to-slate-900 dark:bg-slate-950 p-6">
        <div className="bg-red-500/10 border border-red-500/50 text-red-200 p-4 rounded-lg">
          {state.error}
        </div>
      </div>
    );
  }

  // Positioning chart data
  const positioningData = [
    { x: state.peerAvg, y: 50, name: 'Peer Average', fill: '#8b5cf6' },
    { x: state.percentile90, y: 80, name: '90th Percentile', fill: '#06b6d4' },
    { x: state.yourPosition, y: 100, name: 'Your Position', fill: '#10b981' },
  ];

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-slate-800 to-slate-900 dark:bg-slate-950 p-6">
      <div className="max-w-7xl mx-auto space-y-6">
        {/* Header */}
        <div>
          <h1 className="text-4xl font-bold text-white mb-2">Industry Consensus</h1>
          <p className="text-slate-400">Real-time peer benchmarking and market trends</p>
        </div>

        {/* Market Trend Alert */}
        <div className={`rounded-lg border p-4 ${
          state.marketTrend.direction === 'up'
            ? 'bg-green-500/10 border-green-500/50'
            : state.marketTrend.direction === 'down'
            ? 'bg-red-500/10 border-red-500/50'
            : 'bg-blue-500/10 border-blue-500/50'
        }`}>
          <div className="flex items-center justify-between">
            <div>
              <h3 className={`font-semibold text-lg ${
                state.marketTrend.direction === 'up' ? 'text-green-300' :
                state.marketTrend.direction === 'down' ? 'text-red-300' : 'text-blue-300'
              }`}>
                Market Trend: {state.marketTrend.direction === 'up' ? '📈' : state.marketTrend.direction === 'down' ? '📉' : '➡️'} {state.marketTrend.direction.charAt(0).toUpperCase() + state.marketTrend.direction.slice(1)}
              </h3>
              <p className="text-slate-300 mt-1">
                Strength: <span className="font-bold">{(state.marketTrend.strength * 100).toFixed(0)}%</span> •
                You're <span className="font-bold">{state.marketTrend.days_ahead}</span> days ahead
              </p>
            </div>
          </div>
        </div>

        {/* Positioning Chart */}
        <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
          <h2 className="text-xl font-bold text-white mb-4">Your Position vs Peers (0-100 Scale)</h2>
          <div className="h-80">
            <ResponsiveContainer width="100%" height="100%">
              <ScatterChart margin={{ top: 20, right: 20, bottom: 20, left: 20 }}>
                <CartesianGrid strokeDasharray="3 3" stroke="rgba(148, 163, 184, 0.2)" />
                <XAxis type="number" dataKey="x" label={{ value: 'Performance Score', position: 'insideBottomRight', offset: -10 }} stroke="rgba(148, 163, 184, 0.5)" />
                <YAxis type="number" dataKey="y" label={{ value: 'Adoption Level', angle: -90, position: 'insideLeft' }} stroke="rgba(148, 163, 184, 0.5)" />
                <Tooltip
                  contentStyle={{ backgroundColor: 'rgba(15, 23, 42, 0.95)', border: '1px solid rgba(148, 163, 184, 0.3)', borderRadius: '8px' }}
                  cursor={{ strokeDasharray: '3 3' }}
                />
                <Scatter name="Your Metrics" data={positioningData} fill="#10b981" />
              </ScatterChart>
            </ResponsiveContainer>
          </div>
          <div className="grid grid-cols-3 gap-4 mt-6">
            <div className="text-center">
              <p className="text-slate-400 text-sm">Your Metric</p>
              <p className="text-2xl font-bold text-white">{state.yourPosition.toFixed(1)}</p>
            </div>
            <div className="text-center">
              <p className="text-slate-400 text-sm">Peer Average</p>
              <p className="text-2xl font-bold text-purple-400">{state.peerAvg.toFixed(1)}</p>
            </div>
            <div className="text-center">
              <p className="text-slate-400 text-sm">90th Percentile</p>
              <p className="text-2xl font-bold text-cyan-400">{state.percentile90.toFixed(1)}</p>
            </div>
          </div>
        </div>

        {/* Trends Chart */}
        {state.trends.length > 0 && (
          <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
            <h2 className="text-xl font-bold text-white mb-4">90-Day Consensus Trend</h2>
            <div className="h-80">
              <ResponsiveContainer width="100%" height="100%">
                <LineChart data={state.trends}>
                  <CartesianGrid strokeDasharray="3 3" stroke="rgba(148, 163, 184, 0.2)" />
                  <XAxis dataKey="timestamp" stroke="rgba(148, 163, 184, 0.5)" />
                  <YAxis stroke="rgba(148, 163, 184, 0.5)" />
                  <Tooltip contentStyle={{ backgroundColor: 'rgba(15, 23, 42, 0.95)', border: '1px solid rgba(148, 163, 184, 0.3)', borderRadius: '8px' }} />
                  <Legend />
                  <Line type="monotone" dataKey="your_metric" stroke="#10b981" strokeWidth={2} dot={{ r: 3 }} name="Your Metric" />
                  <Line type="monotone" dataKey="peer_avg" stroke="#8b5cf6" strokeWidth={2} dot={{ r: 3 }} name="Peer Average" />
                  <Line type="monotone" dataKey="percentile_90" stroke="#06b6d4" strokeWidth={2} strokeDasharray="5 5" name="90th Percentile" />
                </LineChart>
              </ResponsiveContainer>
            </div>
          </div>
        )}

        {/* Top Performers Adoption */}
        <div className="grid grid-cols-1 lg:grid-cols-2 gap-6">
          <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
            <h2 className="text-xl font-bold text-white mb-4">What Top 10% Are Doing</h2>
            <div className="space-y-3">
              {state.adoptions.map((adoption, idx) => (
                <div key={idx} className="p-3 bg-slate-700/30 rounded border border-slate-600/50">
                  <div className="flex justify-between items-start mb-2">
                    <h3 className="text-white font-semibold">{adoption.metric}</h3>
                    <span className="text-green-400 text-sm font-bold">{(adoption.adoption_rate * 100).toFixed(0)}%</span>
                  </div>
                  <div className="flex items-center justify-between text-sm text-slate-400">
                    <span>Timeline: {adoption.timeline_days} days</span>
                    <span>{adoption.top_performers_count} top performers</span>
                  </div>
                  <div className="mt-2 w-full bg-slate-600/50 rounded-full h-2">
                    <div
                      className="bg-gradient-to-r from-cyan-400 to-blue-500 h-2 rounded-full"
                      style={{ width: `${adoption.adoption_rate * 100}%` }}
                    />
                  </div>
                </div>
              ))}
            </div>
          </div>

          {/* Recommendations */}
          <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
            <h2 className="text-xl font-bold text-white mb-4">Top Performer Recommendations</h2>
            <div className="space-y-3">
              {state.recommendations.map((rec, idx) => (
                <div key={idx} className="p-3 bg-slate-700/30 rounded border border-slate-600/50">
                  <div className="flex justify-between items-start mb-1">
                    <h3 className="text-white font-semibold text-sm">{rec.title}</h3>
                    <span className="text-amber-400 text-xs font-bold">{(rec.confidence * 100).toFixed(0)}%</span>
                  </div>
                  <p className="text-slate-300 text-sm mb-2">{rec.description}</p>
                  <p className="text-cyan-400 text-xs font-semibold">Impact: {rec.impact}</p>
                </div>
              ))}
            </div>
          </div>
        </div>
      </div>
    </div>
  );
}
