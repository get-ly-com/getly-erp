'use client';

import React, { useState, useEffect } from 'react';
import { supabase } from '@/lib/supabase';
import { useAuth } from '@/lib/auth-context';

interface HubMetrics {
  hub_name: string;
  orders_this_month: number;
  revenue_this_month: number;
  avg_lead_time: number;
  quality_score: number;
  capacity_utilization_pct: number;
  margin_earned: number;
}

export default function HubOperatorDashboard() {
  const { user } = useAuth();
  const [metrics, setMetrics] = useState<HubMetrics | null>(null);
  const [loading, setLoading] = useState(true);
  const [hub, setHub] = useState<any>(null);

  useEffect(() => {
    fetchHubData();
  }, [user?.id]);

  const fetchHubData = async () => {
    try {
      // Get hub info
      const { data: hubData } = await supabase
        .from('mfg.hubs')
        .select('*')
        .eq('operator_user_id', user?.id)
        .single();

      if (hubData) {
        setHub(hubData);

        // Get hub metrics
        const { data: metricsData } = await supabase.rpc(
          'get_hub_metrics',
          {
            p_tenant_id: user?.id,
            p_hub_id: hubData.id,
          }
        );

        if (metricsData && metricsData.length > 0) {
          setMetrics(metricsData[0]);
        }
      }
    } catch (error) {
      console.error('Error fetching hub data:', error);
    } finally {
      setLoading(false);
    }
  };

  if (loading) return <div className="p-8">Loading...</div>;

  return (
    <div className="p-8 space-y-8">
      <div className="max-w-7xl">
        <div className="mb-8">
          <h1 className="text-3xl font-bold mb-2">Hyperlocal Hub Dashboard</h1>
          <p className="text-gray-600">
            {hub?.name} • {hub?.country} • Phase {hub?.hub_tier}
          </p>
        </div>

        {/* Hub Performance Grid */}
        <div className="grid grid-cols-6 gap-4 mb-8">
          <div className="bg-white p-6 rounded-lg border">
            <div className="text-sm text-gray-600 mb-1">Orders This Month</div>
            <div className="text-3xl font-bold">{metrics?.orders_this_month || 0}</div>
            <div className="text-xs text-gray-500 mt-2">produced locally</div>
          </div>
          <div className="bg-white p-6 rounded-lg border">
            <div className="text-sm text-gray-600 mb-1">Revenue</div>
            <div className="text-3xl font-bold">${(metrics?.revenue_this_month || 0).toLocaleString()}</div>
            <div className="text-xs text-gray-500 mt-2">USD this month</div>
          </div>
          <div className="bg-white p-6 rounded-lg border">
            <div className="text-sm text-gray-600 mb-1">Your Margin</div>
            <div className="text-3xl font-bold">${(metrics?.margin_earned || 0).toLocaleString()}</div>
            <div className="text-xs text-gray-500 mt-2">coordination fee + services</div>
          </div>
          <div className="bg-white p-6 rounded-lg border">
            <div className="text-sm text-gray-600 mb-1">Avg Lead Time</div>
            <div className="text-3xl font-bold">{metrics?.avg_lead_time || 0}</div>
            <div className="text-xs text-gray-500 mt-2">days (local advantage)</div>
          </div>
          <div className="bg-white p-6 rounded-lg border">
            <div className="text-sm text-gray-600 mb-1">Quality Score</div>
            <div className="text-3xl font-bold">{(metrics?.quality_score || 0).toFixed(2)}</div>
            <div className="text-xs text-gray-500 mt-2">/1.0</div>
          </div>
          <div className="bg-white p-6 rounded-lg border">
            <div className="text-sm text-gray-600 mb-1">Capacity Used</div>
            <div className="text-3xl font-bold">{(metrics?.capacity_utilization_pct || 0).toFixed(0)}%</div>
            <div className="text-xs text-gray-500 mt-2">of {hub?.local_production_capacity || 0} units/month</div>
          </div>
        </div>

        {/* Hub Benefits */}
        <div className="grid grid-cols-3 gap-4 mb-8">
          <div className="bg-green-50 p-6 rounded-lg border border-green-200">
            <div className="text-lg font-bold text-green-900 mb-2">🌍 Local Advantage</div>
            <ul className="text-sm text-gray-700 space-y-2">
              <li>✓ 70% lower logistics costs</li>
              <li>✓ 7-day delivery vs 14 days international</li>
              <li>✓ Zero tariffs (local production)</li>
              <li>✓ Full compliance built-in</li>
            </ul>
          </div>
          <div className="bg-blue-50 p-6 rounded-lg border border-blue-200">
            <div className="text-lg font-bold text-blue-900 mb-2">💰 Revenue Models</div>
            <ul className="text-sm text-gray-700 space-y-2">
              <li>• {hub?.coordination_fee_pct || 2}% coordination fee on orders</li>
              <li>• Revenue share from quality bonuses</li>
              <li>• Training & certification income</li>
              <li>• Last-mile delivery services</li>
            </ul>
          </div>
          <div className="bg-purple-50 p-6 rounded-lg border border-purple-200">
            <div className="text-lg font-bold text-purple-900 mb-2">📈 Growth Path</div>
            <ul className="text-sm text-gray-700 space-y-2">
              <li>Phase 1: 10 hubs (pilot)</li>
              <li>Phase 2: 50 hubs (regional)</li>
              <li>Phase 3: 150 hubs (global)</li>
              <li>Your hub: Tier {hub?.hub_tier}</li>
            </ul>
          </div>
        </div>

        {/* Key Actions */}
        <div className="bg-white p-8 rounded-lg border">
          <h2 className="text-xl font-bold mb-4">Hub Management</h2>
          <div className="grid grid-cols-3 gap-4">
            <button className="p-4 border rounded-lg hover:bg-gray-50 text-left">
              <div className="font-semibold mb-1">📋 View Local Inventory</div>
              <p className="text-sm text-gray-600">Track materials and production status</p>
            </button>
            <button className="p-4 border rounded-lg hover:bg-gray-50 text-left">
              <div className="font-semibold mb-1">📊 Quality Control</div>
              <p className="text-sm text-gray-600">Process inspection reports, defect tracking</p>
            </button>
            <button className="p-4 border rounded-lg hover:bg-gray-50 text-left">
              <div className="font-semibold mb-1">🚚 Shipping Portal</div>
              <p className="text-sm text-gray-600">Generate shipments, track deliveries</p>
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}
