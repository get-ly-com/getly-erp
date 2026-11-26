import React, { useState, useEffect } from 'react';
import { supabase } from '@/lib/supabase';
import ExcessInventoryListings from './ExcessInventoryListings';
import InventoryDemandListings from './InventoryDemandListings';
import CircularMatches from './CircularMatches';
import MarketplaceStats from './MarketplaceStats';

interface SupplyChainMarketplaceProps {
  tenantId: string;
  networkId: string;
  nodeId: string;
}

type TabType = 'matches' | 'excess' | 'demand' | 'stats';

export default function SupplyChainMarketplace({
  tenantId,
  networkId,
  nodeId,
}: SupplyChainMarketplaceProps) {
  const [activeTab, setActiveTab] = useState<TabType>('matches');
  const [stats, setStats] = useState<any>(null);
  const [loading, setLoading] = useState(false);

  useEffect(() => {
    loadStats();
  }, [tenantId, networkId]);

  const loadStats = async () => {
    try {
      setLoading(true);
      const { data, error } = await supabase.rpc(
        'get_marketplace_stats',
        {
          p_tenant: tenantId,
          p_network_id: networkId,
        }
      );

      if (error) {
        console.error('Error loading stats:', error);
      } else if (data && data.length > 0) {
        setStats(data[0]);
      }
    } catch (err) {
      console.error('Error:', err);
    } finally {
      setLoading(false);
    }
  };

  const tabs = [
    { key: 'matches', label: '🤝 AI Matches', icon: '⚡' },
    { key: 'excess', label: '📦 Post Excess Inventory', icon: '➕' },
    { key: 'demand', label: '🔍 Post Demand', icon: '📋' },
    { key: 'stats', label: '📊 Marketplace Stats', icon: '📈' },
  ];

  return (
    <div className="space-y-6">
      {/* Quick Stats */}
      {stats && (
        <div className="grid grid-cols-2 md:grid-cols-4 gap-4">
          <div className="bg-slate-700/50 p-4 rounded-lg border border-slate-600">
            <div className="text-sm text-slate-400">Active Listings</div>
            <div className="text-3xl font-bold text-white mt-1">
              {stats.total_active_listings}
            </div>
            <div className="text-xs text-slate-500 mt-1">
              {stats.excess_listings} excess • {stats.demand_listings} demand
            </div>
          </div>
          <div className="bg-slate-700/50 p-4 rounded-lg border border-slate-600">
            <div className="text-sm text-slate-400">AI Matches Found</div>
            <div className="text-3xl font-bold text-blue-400 mt-1">{stats.total_matches}</div>
            <div className="text-xs text-slate-500 mt-1">
              {stats.accepted_matches} accepted
            </div>
          </div>
          <div className="bg-slate-700/50 p-4 rounded-lg border border-slate-600">
            <div className="text-sm text-slate-400">Circular Value</div>
            <div className="text-3xl font-bold text-green-400 mt-1">
              ${(stats.total_circular_value / 1000).toFixed(1)}K
            </div>
            <div className="text-xs text-slate-500 mt-1">
              Matched: ${(stats.total_matched_value / 1000).toFixed(1)}K
            </div>
          </div>
          <div className="bg-slate-700/50 p-4 rounded-lg border border-slate-600">
            <div className="text-sm text-slate-400">Avg Match Score</div>
            <div className="text-3xl font-bold text-purple-400 mt-1">
              {(stats.average_match_score * 100).toFixed(0)}%
            </div>
            <div className="text-xs text-slate-500 mt-1">
              {stats.items_diverted_from_waste} items saved
            </div>
          </div>
        </div>
      )}

      {/* Tab Navigation */}
      <div className="flex gap-2 border-b border-slate-700 overflow-x-auto">
        {tabs.map((tab) => (
          <button
            key={tab.key}
            onClick={() => setActiveTab(tab.key as TabType)}
            className={`px-4 py-3 font-semibold transition-all whitespace-nowrap ${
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
        {activeTab === 'matches' && (
          <CircularMatches
            tenantId={tenantId}
            networkId={networkId}
            nodeId={nodeId}
            onMatchAccepted={loadStats}
          />
        )}
        {activeTab === 'excess' && (
          <ExcessInventoryListings
            tenantId={tenantId}
            networkId={networkId}
            nodeId={nodeId}
            onListingCreated={loadStats}
          />
        )}
        {activeTab === 'demand' && (
          <InventoryDemandListings
            tenantId={tenantId}
            networkId={networkId}
            nodeId={nodeId}
            onListingCreated={loadStats}
          />
        )}
        {activeTab === 'stats' && (
          <MarketplaceStats
            tenantId={tenantId}
            networkId={networkId}
            stats={stats}
          />
        )}
      </div>
    </div>
  );
}
