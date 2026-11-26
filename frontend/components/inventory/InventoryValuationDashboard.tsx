import React, { useState, useEffect } from 'react';
import { supabase } from '@/lib/supabase';

interface InventoryItem {
  id: string;
  sku: string;
  name: string;
  quantity_on_hand: number;
  cost_price: number;
  total_value: number;
  demand_risk_score: number;
  dead_stock_probability: number;
  carrying_cost_monthly: number;
  recommended_action: string;
}

export default function InventoryValuationDashboard({ tenantId }: { tenantId: string }) {
  const [items, setItems] = useState<InventoryItem[]>([]);
  const [totals, setTotals] = useState<any>(null);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    loadValuation();
  }, [tenantId]);

  async function loadValuation() {
    setLoading(true);
    try {
      const response = await fetch(`/api/inventory/valuation?tenantId=${tenantId}&total=true`);
      const data = await response.json();
      setTotals(data);

      // Load individual items
      const { data: itemsData, error } = await supabase
        .from('inventory_godmode.inventory_items')
        .select('*')
        .eq('tenant_id', tenantId)
        .eq('status', 'active');

      if (!error && itemsData) {
        // For each item, calculate valuation
        const withValuation = await Promise.all(
          itemsData.map(async (item) => {
            const res = await fetch('/api/inventory/valuation', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({
                tenantId,
                action: 'calculate',
                inventoryItemId: item.id,
              }),
            });
            const val = await res.json();
            return { ...item, ...val };
          })
        );
        setItems(withValuation);
      }
    } catch (error) {
      console.error('Failed to load valuation:', error);
    } finally {
      setLoading(false);
    }
  }

  if (loading) return <div className="p-8">Loading valuation...</div>;

  return (
    <div className="p-6">
      {/* KPIs */}
      <div className="grid grid-cols-3 gap-4 mb-6">
        <div className="bg-gradient-to-br from-blue-900/30 to-blue-800/10 p-4 rounded-lg border border-blue-700/30">
          <div className="text-sm text-blue-200">Total Value</div>
          <div className="text-3xl font-bold text-blue-100 mt-2">
            ${(totals?.total_value / 1000).toFixed(1)}K
          </div>
          <div className="text-xs text-blue-300 mt-1">+15% from last month</div>
        </div>

        <div className="bg-gradient-to-br from-purple-900/30 to-purple-800/10 p-4 rounded-lg border border-purple-700/30">
          <div className="text-sm text-purple-200">Monthly Carrying Cost</div>
          <div className="text-3xl font-bold text-purple-100 mt-2">
            ${(totals?.total_carrying_cost_monthly / 1000).toFixed(1)}K
          </div>
          <div className="text-xs text-purple-300 mt-1">Avg {totals?.avg_risk_score?.toFixed(2)} risk</div>
        </div>

        <div className="bg-gradient-to-br from-red-900/30 to-red-800/10 p-4 rounded-lg border border-red-700/30">
          <div className="text-sm text-red-200">High Risk Items</div>
          <div className="text-3xl font-bold text-red-100 mt-2">{totals?.high_risk_items || 0}</div>
          <div className="text-xs text-red-300 mt-1">{totals?.dead_stock_items || 0} likely dead stock</div>
        </div>
      </div>

      {/* Items Table */}
      <div className="bg-slate-900/50 rounded-lg border border-slate-700">
        <table className="w-full">
          <thead>
            <tr className="border-b border-slate-700 bg-slate-800/50">
              <th className="px-6 py-3 text-left text-sm font-semibold text-slate-300">SKU / Name</th>
              <th className="px-6 py-3 text-left text-sm font-semibold text-slate-300">Quantity</th>
              <th className="px-6 py-3 text-right text-sm font-semibold text-slate-300">Total Value</th>
              <th className="px-6 py-3 text-right text-sm font-semibold text-slate-300">Risk Score</th>
              <th className="px-6 py-3 text-left text-sm font-semibold text-slate-300">Recommendation</th>
              <th className="px-6 py-3 text-center text-sm font-semibold text-slate-300">Action</th>
            </tr>
          </thead>
          <tbody>
            {items.map(item => (
              <tr key={item.id} className="border-b border-slate-700 hover:bg-slate-800/30 transition">
                <td className="px-6 py-4">
                  <div className="font-semibold text-white">{item.sku}</div>
                  <div className="text-sm text-slate-400">{item.name}</div>
                </td>
                <td className="px-6 py-4 text-white">{item.quantity_on_hand}</td>
                <td className="px-6 py-4 text-right font-semibold text-white">
                  ${(item.total_value / 1000).toFixed(1)}K
                </td>
                <td className="px-6 py-4 text-right">
                  <div className={`inline-block px-3 py-1 rounded-full text-sm font-semibold ${
                    item.demand_risk_score > 0.7 ? 'bg-red-900/40 text-red-200' :
                    item.demand_risk_score > 0.4 ? 'bg-yellow-900/40 text-yellow-200' :
                    'bg-green-900/40 text-green-200'
                  }`}>
                    {(item.demand_risk_score * 100).toFixed(0)}%
                  </div>
                </td>
                <td className="px-6 py-4 text-sm text-slate-300">{item.recommended_action}</td>
                <td className="px-6 py-4 text-center">
                  <button className="text-blue-400 hover:text-blue-300 font-semibold">
                    View Details
                  </button>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  );
}
