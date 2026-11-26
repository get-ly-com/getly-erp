import React from 'react';

interface MarketplaceStatsProps {
  tenantId: string;
  networkId: string;
  stats: any;
}

export default function MarketplaceStats({
  tenantId,
  networkId,
  stats,
}: MarketplaceStatsProps) {
  if (!stats) {
    return (
      <div className="text-center py-12">
        <p className="text-slate-400">Loading marketplace statistics...</p>
      </div>
    );
  }

  const statCards = [
    {
      title: 'Active Listings',
      value: stats.total_active_listings,
      subtitle: `${stats.excess_listings} excess, ${stats.demand_listings} demand`,
      icon: '📋',
      color: 'blue',
    },
    {
      title: 'Total Matches',
      value: stats.total_matches,
      subtitle: `${stats.accepted_matches} accepted`,
      icon: '🤝',
      color: 'green',
    },
    {
      title: 'Circular Value',
      value: `$${(stats.total_circular_value / 1000).toFixed(1)}K`,
      subtitle: `Matched: $${(stats.total_matched_value / 1000).toFixed(1)}K`,
      icon: '💚',
      color: 'emerald',
    },
    {
      title: 'Avg Match Score',
      value: `${(stats.average_match_score * 100).toFixed(0)}%`,
      subtitle: 'Quality of matches',
      icon: '⭐',
      color: 'purple',
    },
    {
      title: 'Platform Fees',
      value: `$${(stats.platform_fees_collected).toFixed(2)}`,
      subtitle: 'Collected revenue',
      icon: '💰',
      color: 'yellow',
    },
    {
      title: 'Items Saved',
      value: stats.items_diverted_from_waste,
      subtitle: 'From landfill/waste',
      icon: '♻️',
      color: 'green',
    },
  ];

  const colorClasses = {
    blue: 'from-blue-900/50 to-blue-800/30 border-blue-700/50',
    green: 'from-green-900/50 to-green-800/30 border-green-700/50',
    emerald: 'from-emerald-900/50 to-emerald-800/30 border-emerald-700/50',
    purple: 'from-purple-900/50 to-purple-800/30 border-purple-700/50',
    yellow: 'from-amber-900/50 to-amber-800/30 border-amber-700/50',
  };

  return (
    <div className="space-y-8">
      <div>
        <h3 className="text-xl font-bold text-white mb-4">Marketplace Overview</h3>
        <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-4">
          {statCards.map((card, idx) => (
            <div
              key={idx}
              className={`bg-gradient-to-br ${colorClasses[card.color as keyof typeof colorClasses]} border rounded-lg p-6 transition-transform hover:scale-105`}
            >
              <div className="flex items-start justify-between mb-4">
                <div>
                  <div className="text-sm text-slate-400 mb-1">{card.title}</div>
                  <div className="text-3xl font-bold text-white">{card.value}</div>
                  <div className="text-xs text-slate-500 mt-2">{card.subtitle}</div>
                </div>
                <div className="text-3xl">{card.icon}</div>
              </div>
            </div>
          ))}
        </div>
      </div>

      {/* Circular Economy Impact */}
      <div className="bg-emerald-900/20 border border-emerald-700/50 rounded-lg p-6">
        <h3 className="text-xl font-bold text-emerald-300 mb-4">🌍 Circular Economy Impact</h3>
        <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
          <div className="text-center p-4 bg-slate-700/30 rounded-lg">
            <div className="text-3xl font-bold text-emerald-400 mb-2">{stats.items_diverted_from_waste}</div>
            <div className="text-sm text-slate-300">Items Diverted from Waste</div>
            <div className="text-xs text-slate-500 mt-1">Waste reduction through reuse</div>
          </div>
          <div className="text-center p-4 bg-slate-700/30 rounded-lg">
            <div className="text-3xl font-bold text-blue-400 mb-2">{(stats.total_matched_value / 1000).toFixed(1)}K</div>
            <div className="text-sm text-slate-300">Economic Value Recovered</div>
            <div className="text-xs text-slate-500 mt-1">From excess inventory</div>
          </div>
          <div className="text-center p-4 bg-slate-700/30 rounded-lg">
            <div className="text-3xl font-bold text-green-400 mb-2">{((stats.total_matched_value * 2.5) / 100).toFixed(2)}</div>
            <div className="text-sm text-slate-300">Carbon Reduction</div>
            <div className="text-xs text-slate-500 mt-1">Est. metric tons CO₂</div>
          </div>
        </div>
      </div>

      {/* How It Works */}
      <div className="bg-slate-700/50 border border-slate-600 rounded-lg p-6">
        <h3 className="text-xl font-bold text-white mb-4">How the Marketplace Works</h3>
        <div className="space-y-3">
          <div className="flex gap-3">
            <div className="text-2xl">1️⃣</div>
            <div>
              <div className="font-semibold text-white">Post Your Listings</div>
              <div className="text-sm text-slate-400">Suppliers post excess inventory or demand for materials</div>
            </div>
          </div>
          <div className="flex gap-3">
            <div className="text-2xl">2️⃣</div>
            <div>
              <div className="font-semibold text-white">AI Matching Engine</div>
              <div className="text-sm text-slate-400">Our AI analyzes product data, pricing, logistics, and finds the best matches automatically</div>
            </div>
          </div>
          <div className="flex gap-3">
            <div className="text-2xl">3️⃣</div>
            <div>
              <div className="font-semibold text-white">Review & Accept</div>
              <div className="text-sm text-slate-400">Review proposed matches with detailed scoring, then accept to create transactions</div>
            </div>
          </div>
          <div className="flex gap-3">
            <div className="text-2xl">4️⃣</div>
            <div>
              <div className="font-semibold text-white">Complete Transaction</div>
              <div className="text-sm text-slate-400">Goods are fulfilled and tracked through the supply chain network</div>
            </div>
          </div>
        </div>
      </div>

      {/* Platform Fees */}
      <div className="bg-blue-900/20 border border-blue-700/50 rounded-lg p-6">
        <h3 className="text-xl font-bold text-blue-300 mb-4">💳 Platform Fees</h3>
        <div className="grid grid-cols-1 md:grid-cols-2 gap-6">
          <div>
            <div className="font-semibold text-white mb-2">Fee Structure</div>
            <ul className="space-y-2 text-sm text-slate-300">
              <li>• <span className="text-green-400">2-3% fee</span> on all matched transactions</li>
              <li>• Fee covers: AI matching, payment processing, dispute resolution</li>
              <li>• No fees for unmatched listings</li>
              <li>• Volume discounts available for high-volume members</li>
            </ul>
          </div>
          <div>
            <div className="font-semibold text-white mb-2">Your Benefits</div>
            <ul className="space-y-2 text-sm text-slate-300">
              <li>✓ Access to 1000s of potential trading partners</li>
              <li>✓ Automatic AI-powered matching and scoring</li>
              <li>✓ Reduced disposal and waste costs</li>
              <li>✓ New revenue stream from excess inventory</li>
            </ul>
          </div>
        </div>
      </div>

      {/* Key Metrics Explanation */}
      <div className="bg-slate-700/50 border border-slate-600 rounded-lg p-6">
        <h3 className="text-xl font-bold text-white mb-4">📊 Understanding the Metrics</h3>
        <div className="space-y-3 text-sm text-slate-300">
          <div>
            <span className="font-semibold text-white">Match Score (0-100%):</span> Quality indicator combining product match, price fit,
            quantity, condition, and logistics compatibility.
          </div>
          <div>
            <span className="font-semibold text-white">Circular Value:</span> Total monetary value of all excess inventory listed on the
            marketplace.
          </div>
          <div>
            <span className="font-semibold text-white">Items Diverted:</span> Count of individual items/SKUs successfully matched and
            transacted, preventing waste.
          </div>
          <div>
            <span className="font-semibold text-white">Carbon Reduction Est.:</span> Approximate CO₂ savings from avoiding new production
            and transportation of replacements.
          </div>
        </div>
      </div>
    </div>
  );
}
