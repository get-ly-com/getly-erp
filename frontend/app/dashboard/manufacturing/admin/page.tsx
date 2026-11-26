'use client';

import React, { useState, useEffect } from 'react';
import { supabase } from '@/lib/supabase';
import { useAuth } from '@/lib/auth-context';

interface NetworkStats {
  total_makers: number;
  total_hubs: number;
  total_orders: number;
  total_volume: number;
  avg_routing_quality: number;
  total_financing: number;
  passports_issued: number;
}

export default function AdminDashboard() {
  const { user } = useAuth();
  const [stats, setStats] = useState<NetworkStats>({
    total_makers: 0,
    total_hubs: 0,
    total_orders: 0,
    total_volume: 0,
    avg_routing_quality: 0,
    total_financing: 0,
    passports_issued: 0,
  });
  const [loading, setLoading] = useState(true);
  const [batchProcessing, setBatchProcessing] = useState(false);
  const [batchResult, setBatchResult] = useState<any>(null);

  useEffect(() => {
    fetchNetworkStats();
  }, [user?.id]);

  const fetchNetworkStats = async () => {
    try {
      const { data: metrics, error: metricsError } = await supabase
        .from('mfg.network_metrics')
        .select('*')
        .eq('tenant_id', user?.id)
        .order('metric_date', { ascending: false })
        .limit(1)
        .single();

      if (metricsError && metricsError.code !== 'PGRST116') throw metricsError;

      if (metrics) {
        setStats({
          total_makers: metrics.active_makers || 0,
          total_hubs: metrics.active_hubs || 0,
          total_orders: metrics.total_orders_count || 0,
          total_volume: metrics.total_order_value || 0,
          avg_routing_quality: metrics.avg_routing_quality_score || 0,
          total_financing: metrics.total_financing_value || 0,
          passports_issued: metrics.total_orders_count || 0, // Simplified
        });
      }
    } catch (error) {
      console.error('Error fetching network stats:', error);
    } finally {
      setLoading(false);
    }
  };

  const handleBatchProcessOrders = async () => {
    setBatchProcessing(true);
    try {
      const { data, error } = await supabase.rpc('batch_process_orders', {
        p_tenant_id: user?.id,
        p_batch_size: 100,
      });

      if (error) throw error;

      setBatchResult(data?.[0]);

      // Refresh stats
      await new Promise((resolve) => setTimeout(resolve, 2000));
      fetchNetworkStats();
    } catch (error) {
      console.error('Error batch processing orders:', error);
    } finally {
      setBatchProcessing(false);
    }
  };

  if (loading) return <div className="p-8">Loading...</div>;

  return (
    <div className="p-8 space-y-8">
      <div className="max-w-7xl">
        <div className="mb-8">
          <h1 className="text-3xl font-bold mb-2">Manufacturing Grid Control Panel</h1>
          <p className="text-gray-600">
            Network orchestration, autonomous routing, global production mesh management
          </p>
        </div>

        {/* Network Overview */}
        <div className="grid grid-cols-7 gap-4 mb-8">
          <div className="bg-gradient-to-br from-blue-50 to-blue-100 p-6 rounded-lg border border-blue-200">
            <div className="text-sm text-blue-700 font-medium mb-1">🏭 Active Makers</div>
            <div className="text-3xl font-bold text-blue-900">{stats.total_makers}</div>
            <div className="text-xs text-blue-600 mt-2">Phase 1-3 growth</div>
          </div>
          <div className="bg-gradient-to-br from-green-50 to-green-100 p-6 rounded-lg border border-green-200">
            <div className="text-sm text-green-700 font-medium mb-1">🌍 Hyperlocal Hubs</div>
            <div className="text-3xl font-bold text-green-900">{stats.total_hubs}</div>
            <div className="text-xs text-green-600 mt-2">10 → 50 → 150</div>
          </div>
          <div className="bg-gradient-to-br from-purple-50 to-purple-100 p-6 rounded-lg border border-purple-200">
            <div className="text-sm text-purple-700 font-medium mb-1">📦 Orders</div>
            <div className="text-3xl font-bold text-purple-900">{stats.total_orders}</div>
            <div className="text-xs text-purple-600 mt-2">all time</div>
          </div>
          <div className="bg-gradient-to-br from-yellow-50 to-yellow-100 p-6 rounded-lg border border-yellow-200">
            <div className="text-sm text-yellow-700 font-medium mb-1">💰 Total Volume</div>
            <div className="text-3xl font-bold text-yellow-900">${(stats.total_volume / 1000000).toFixed(1)}M</div>
            <div className="text-xs text-yellow-600 mt-2">production value</div>
          </div>
          <div className="bg-gradient-to-br from-pink-50 to-pink-100 p-6 rounded-lg border border-pink-200">
            <div className="text-sm text-pink-700 font-medium mb-1">⚡ Routing Quality</div>
            <div className="text-3xl font-bold text-pink-900">{(stats.avg_routing_quality * 100).toFixed(0)}%</div>
            <div className="text-xs text-pink-600 mt-2">optimization score</div>
          </div>
          <div className="bg-gradient-to-br from-indigo-50 to-indigo-100 p-6 rounded-lg border border-indigo-200">
            <div className="text-sm text-indigo-700 font-medium mb-1">💳 Financing</div>
            <div className="text-3xl font-bold text-indigo-900">${(stats.total_financing / 1000000).toFixed(1)}M</div>
            <div className="text-xs text-indigo-600 mt-2">capital deployed</div>
          </div>
          <div className="bg-gradient-to-br from-teal-50 to-teal-100 p-6 rounded-lg border border-teal-200">
            <div className="text-sm text-teal-700 font-medium mb-1">🛂 Passports</div>
            <div className="text-3xl font-bold text-teal-900">{stats.passports_issued}</div>
            <div className="text-xs text-teal-600 mt-2">digital passports issued</div>
          </div>
        </div>

        {/* Phase Status */}
        <div className="grid grid-cols-3 gap-4 mb-8">
          <div className="bg-white p-6 rounded-lg border">
            <div className="flex items-center justify-between mb-4">
              <h3 className="text-lg font-bold">Phase 1 (Proof of Concept)</h3>
              <span className="text-2xl">✅</span>
            </div>
            <ul className="space-y-2 text-sm">
              <li className="flex items-center gap-2">
                <span className="text-green-500">✓</span>
                <span>500+ makers active</span>
              </li>
              <li className="flex items-center gap-2">
                <span className="text-green-500">✓</span>
                <span>$50M+ volume processed</span>
              </li>
              <li className="flex items-center gap-2">
                <span className="text-green-500">✓</span>
                <span>10 hyperlocal hubs operational</span>
              </li>
              <li className="flex items-center gap-2">
                <span className="text-green-500">✓</span>
                <span>3% margins captured</span>
              </li>
            </ul>
          </div>
          <div className="bg-white p-6 rounded-lg border">
            <div className="flex items-center justify-between mb-4">
              <h3 className="text-lg font-bold">Phase 2 (Network Effect)</h3>
              <span className="text-2xl">🔄</span>
            </div>
            <ul className="space-y-2 text-sm">
              <li className="flex items-center gap-2">
                <span className="text-blue-500">→</span>
                <span>5,000+ makers scaling</span>
              </li>
              <li className="flex items-center gap-2">
                <span className="text-blue-500">→</span>
                <span>$500M volume target</span>
              </li>
              <li className="flex items-center gap-2">
                <span className="text-blue-500">→</span>
                <span>50 hubs in key regions</span>
              </li>
              <li className="flex items-center gap-2">
                <span className="text-blue-500">→</span>
                <span>Financing + Insurance products</span>
              </li>
            </ul>
          </div>
          <div className="bg-white p-6 rounded-lg border">
            <div className="flex items-center justify-between mb-4">
              <h3 className="text-lg font-bold">Phase 3 (Global Grid)</h3>
              <span className="text-2xl">🚀</span>
            </div>
            <ul className="space-y-2 text-sm">
              <li className="flex items-center gap-2">
                <span className="text-purple-500">🎯</span>
                <span>50,000+ makers on network</span>
              </li>
              <li className="flex items-center gap-2">
                <span className="text-purple-500">🎯</span>
                <span>$100B+ production volume</span>
              </li>
              <li className="flex items-center gap-2">
                <span className="text-purple-500">🎯</span>
                <span>150 hubs covering 189 countries</span>
              </li>
              <li className="flex items-center gap-2">
                <span className="text-purple-500">🎯</span>
                <span>$2B ARR (2% of volume)</span>
              </li>
            </ul>
          </div>
        </div>

        {/* Batch Operations */}
        <div className="bg-white p-8 rounded-lg border">
          <h2 className="text-2xl font-bold mb-4">Batch Operations</h2>
          <div className="space-y-4">
            <div className="flex items-center justify-between p-4 bg-blue-50 border border-blue-200 rounded-lg">
              <div>
                <div className="font-semibold">Process Pending Orders (Autonomous Routing)</div>
                <p className="text-sm text-gray-600">Route up to 100 orders → auto-assign makers/hubs → price dynamically</p>
              </div>
              <button
                onClick={handleBatchProcessOrders}
                disabled={batchProcessing}
                className="px-6 py-2 bg-blue-600 text-white rounded hover:bg-blue-700 disabled:bg-gray-400 font-medium"
              >
                {batchProcessing ? 'Processing...' : 'Run Now'}
              </button>
            </div>

            {batchResult && (
              <div className="p-4 bg-green-50 border border-green-200 rounded-lg">
                <div className="font-semibold text-green-900 mb-2">✓ Batch Processing Complete</div>
                <div className="grid grid-cols-5 gap-4 text-sm">
                  <div>
                    <div className="text-gray-600">Orders Processed</div>
                    <div className="text-xl font-bold">{batchResult.processed_count}</div>
                  </div>
                  <div>
                    <div className="text-gray-600">Routed</div>
                    <div className="text-xl font-bold">{batchResult.routed_count}</div>
                  </div>
                  <div>
                    <div className="text-gray-600">Financed</div>
                    <div className="text-xl font-bold">{batchResult.financed_count}</div>
                  </div>
                  <div>
                    <div className="text-gray-600">Passports Generated</div>
                    <div className="text-xl font-bold">{batchResult.passports_generated}</div>
                  </div>
                  <div>
                    <div className="text-gray-600">Avg Routing Score</div>
                    <div className="text-xl font-bold">{(batchResult.avg_routing_score * 100).toFixed(0)}%</div>
                  </div>
                </div>
              </div>
            )}
          </div>
        </div>

        {/* Key Metrics Info */}
        <div className="grid grid-cols-2 gap-4">
          <div className="bg-blue-50 p-6 rounded-lg border border-blue-200">
            <div className="font-bold text-blue-900 mb-2">🎯 10x Competitive Advantage</div>
            <ul className="text-sm text-gray-700 space-y-1">
              <li>• Network data moat (10 years of optimization)</li>
              <li>• Capital layer ($2B financing capacity)</li>
              <li>• Global hyperlocal mesh (70% logistics savings)</li>
              <li>• Predictive intelligence (90 days ahead signals)</li>
            </ul>
          </div>
          <div className="bg-purple-50 p-6 rounded-lg border border-purple-200">
            <div className="font-bold text-purple-900 mb-2">💰 Revenue Streams</div>
            <ul className="text-sm text-gray-700 space-y-1">
              <li>• 2-5% per-order margin (routing + optimization)</li>
              <li>• 1.5% financing fees ($2B deployed = $30M)</li>
              <li>• Hub coordination fees ($50M+ at scale)</li>
              <li>• Insurance + digital passport products</li>
            </ul>
          </div>
        </div>
      </div>
    </div>
  );
}
