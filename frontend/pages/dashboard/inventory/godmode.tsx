import React, { useState, useEffect } from 'react';
import { supabase } from '@/lib/supabase';
import InventoryValuationDashboard from '@/components/inventory/InventoryValuationDashboard';
import LiquidityEngine from '@/components/inventory/LiquidityEngine';
import SupplierNetwork from '@/components/inventory/SupplierNetwork';
import InsuranceBenchmarking from '@/components/inventory/InsuranceBenchmarking';

export default function InventoryGodmode() {
  const [tenantId, setTenantId] = useState<string>('');
  const [activeTab, setActiveTab] = useState<'valuation' | 'liquidity' | 'network' | 'insurance'>('valuation');
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    async function init() {
      const session = await supabase.auth.getSession();
      if (session?.data?.session?.user) {
        // Get tenant ID from user metadata or context
        const tid = session.data.session.user.user_metadata?.tenant_id || '';
        setTenantId(tid);
      }
      setLoading(false);
    }
    init();
  }, []);

  if (loading) return <div className="p-8">Loading...</div>;

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800 p-6">
      <div className="max-w-7xl mx-auto">
        {/* Header */}
        <div className="mb-8">
          <h1 className="text-4xl font-bold text-white mb-2">Inventory Godmode</h1>
          <p className="text-slate-300">AI-powered inventory liquidity, automation & market disruption</p>
        </div>

        {/* Tab Navigation */}
        <div className="flex gap-2 mb-6 border-b border-slate-700">
          {[
            { key: 'valuation', label: '💰 Real-Time Valuation', icon: '📊' },
            { key: 'liquidity', label: '💸 Liquidity Engine', icon: '🏦' },
            { key: 'network', label: '🌐 Supplier Network', icon: '🚀' },
            { key: 'insurance', label: '📈 Insurance & Benchmarks', icon: '🛡️' },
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
        <div className="bg-slate-800 rounded-lg shadow-xl border border-slate-700">
          {activeTab === 'valuation' && <InventoryValuationDashboard tenantId={tenantId} />}
          {activeTab === 'liquidity' && <LiquidityEngine tenantId={tenantId} />}
          {activeTab === 'network' && <SupplierNetwork tenantId={tenantId} />}
          {activeTab === 'insurance' && <InsuranceBenchmarking tenantId={tenantId} />}
        </div>

        {/* Quick Stats Footer */}
        <div className="grid grid-cols-4 gap-4 mt-6">
          <div className="bg-slate-700/50 p-4 rounded-lg border border-slate-600">
            <div className="text-sm text-slate-400">Total Inventory Value</div>
            <div className="text-2xl font-bold text-white mt-1">$234.5K</div>
          </div>
          <div className="bg-slate-700/50 p-4 rounded-lg border border-slate-600">
            <div className="text-sm text-slate-400">Liquidity Available</div>
            <div className="text-2xl font-bold text-green-400 mt-1">$140.7K</div>
          </div>
          <div className="bg-slate-700/50 p-4 rounded-lg border border-slate-600">
            <div className="text-sm text-slate-400">Network Members</div>
            <div className="text-2xl font-bold text-blue-400 mt-1">847</div>
          </div>
          <div className="bg-slate-700/50 p-4 rounded-lg border border-slate-600">
            <div className="text-sm text-slate-400">Insurance Active</div>
            <div className="text-2xl font-bold text-yellow-400 mt-1">12 items</div>
          </div>
        </div>
      </div>
    </div>
  );
}
