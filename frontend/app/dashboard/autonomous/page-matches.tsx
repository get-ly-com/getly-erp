'use client';

import { useEffect, useState } from 'react';
import { supabase } from '@/lib/supabase';

interface Supplier {
  id: string;
  name: string;
  rating: number;
  price: number;
  lead_time_days: number;
  reviews_count: number;
  verified: boolean;
  bulk_discount: number;
}

interface Match {
  id: string;
  buyer_demand: string;
  quantity: number;
  unit: string;
  supplier_count: number;
  bulk_discount: number;
  success_rate: number;
  timestamp: string;
  saved_amount: number;
}

interface RecentMatch {
  id: string;
  date: string;
  buyer_name: string;
  supplier_name: string;
  product: string;
  quantity: number;
  unit: string;
  discount_rate: number;
  amount_saved: number;
  status: 'completed' | 'pending' | 'failed';
}

interface PageMatchesState {
  demandSearch: string;
  topSuppliers: Supplier[];
  potentialMatches: Match[];
  matchHistory: RecentMatch[];
  selectedMatch: string | null;
  loading: boolean;
  error: string | null;
}

export default function PageMatches() {
  const [state, setState] = useState<PageMatchesState>({
    demandSearch: '',
    topSuppliers: [],
    potentialMatches: [],
    matchHistory: [],
    selectedMatch: null,
    loading: true,
    error: null,
  });

  const fetchMatchData = async (searchTerm?: string) => {
    try {
      let suppliers: any[] = [];
      let matches: any[] = [];
      let history: any[] = [];

      if (searchTerm) {
        const { data: suppliersData, error: suppliersError } = await supabase.rpc('find_suppliers_for_demand', {
          p_demand: searchTerm,
          p_limit: 20,
        });
        if (suppliersError) throw suppliersError;
        suppliers = suppliersData || [];
      }

      const { data: matchesData, error: matchesError } = await supabase.rpc('get_potential_matches', { p_limit: 10 });
      if (matchesError) throw matchesError;
      matches = matchesData || [];

      const { data: historyData, error: historyError } = await supabase.rpc('get_match_history', { p_days: 30 });
      if (historyError) throw historyError;
      history = historyData || [];

      setState(prev => ({
        ...prev,
        topSuppliers: suppliers,
        potentialMatches: matches,
        matchHistory: history,
        loading: false,
      }));
    } catch (err) {
      setState(prev => ({
        ...prev,
        error: err instanceof Error ? err.message : 'Failed to fetch match data',
        loading: false,
      }));
    }
  };

  useEffect(() => {
    fetchMatchData();

    // Real-time subscription
    const channel = supabase
      .channel('matches-updates')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'b2b_matches' }, () => fetchMatchData())
      .subscribe();

    return () => {
      channel.unsubscribe();
    };
  }, []);

  const handleDemandSearch = async (term: string) => {
    setState(prev => ({ ...prev, demandSearch: term, loading: true }));
    await fetchMatchData(term);
  };

  const handleAcceptMatch = async (matchId: string) => {
    try {
      const { error } = await supabase.rpc('accept_b2b_match', { p_match_id: matchId });
      if (error) throw error;
      fetchMatchData(state.demandSearch);
    } catch (err) {
      setState(prev => ({
        ...prev,
        error: err instanceof Error ? err.message : 'Failed to accept match',
      }));
    }
  };

  if (state.loading) {
    return (
      <div className="min-h-screen bg-gradient-to-br from-slate-900 via-slate-800 to-slate-900 dark:bg-slate-950 p-6 flex items-center justify-center">
        <div className="animate-pulse text-slate-400">Loading match data...</div>
      </div>
    );
  }

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-slate-800 to-slate-900 dark:bg-slate-950 p-6">
      <div className="max-w-7xl mx-auto space-y-6">
        {/* Header */}
        <div>
          <h1 className="text-4xl font-bold text-white mb-2">B2B Deal Matching</h1>
          <p className="text-slate-400">Find suppliers, negotiate bulk deals, benchmark market rates</p>
        </div>

        {state.error && (
          <div className="bg-red-500/10 border border-red-500/50 text-red-200 p-4 rounded-lg">
            {state.error}
          </div>
        )}

        <div className="grid grid-cols-1 lg:grid-cols-3 gap-6">
          {/* Demand Widget */}
          <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
            <h2 className="text-xl font-bold text-white mb-4">Your Demand</h2>
            <div className="space-y-3">
              <div>
                <label className="block text-sm font-semibold text-slate-300 mb-2">Search for Suppliers</label>
                <div className="relative">
                  <input
                    type="text"
                    value={state.demandSearch}
                    onChange={(e) => handleDemandSearch(e.target.value)}
                    placeholder="e.g. 1,000 units of steel tubes"
                    className="w-full px-4 py-3 bg-slate-700/50 border border-slate-600 rounded-lg text-white placeholder-slate-400 focus:outline-none focus:border-cyan-500 focus:ring-1 focus:ring-cyan-500"
                  />
                </div>
              </div>

              {state.demandSearch && (
                <div className="p-3 bg-cyan-500/10 border border-cyan-500/30 rounded-lg">
                  <p className="text-sm font-semibold text-cyan-300 mb-2">Your Demand:</p>
                  <p className="text-white font-bold">{state.demandSearch}</p>
                  <div className="mt-3 grid grid-cols-2 gap-2 text-xs">
                    <div>
                      <p className="text-slate-400">Suppliers Found</p>
                      <p className="text-cyan-300 font-bold">{state.topSuppliers.length}</p>
                    </div>
                    <div>
                      <p className="text-slate-400">Avg Discount</p>
                      <p className="text-cyan-300 font-bold">
                        {state.topSuppliers.length > 0
                          ? `${(state.topSuppliers.reduce((acc, s) => acc + s.bulk_discount, 0) / state.topSuppliers.length).toFixed(1)}%`
                          : 'N/A'}
                      </p>
                    </div>
                  </div>
                </div>
              )}
            </div>
          </div>

          {/* Supply Widget */}
          <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6 lg:col-span-2">
            <h2 className="text-xl font-bold text-white mb-4">Top Suppliers for "{state.demandSearch || 'Your Demand'}"</h2>
            <div className="space-y-3 max-h-96 overflow-y-auto">
              {state.topSuppliers.length === 0 ? (
                <p className="text-slate-400 text-center py-6">Search for a product to see suppliers</p>
              ) : (
                state.topSuppliers.map((supplier) => (
                  <div
                    key={supplier.id}
                    className="p-4 bg-slate-700/30 border border-slate-600/50 rounded-lg hover:border-slate-600 transition"
                  >
                    <div className="flex items-start justify-between mb-2">
                      <div>
                        <h3 className="text-white font-bold">{supplier.name}</h3>
                        {supplier.verified && (
                          <span className="text-xs text-green-300 font-semibold">✓ Verified Supplier</span>
                        )}
                      </div>
                      <div className="text-right">
                        <div className="text-2xl font-bold text-cyan-400">${supplier.price}</div>
                        <div className="text-xs text-slate-400">per unit</div>
                      </div>
                    </div>

                    <div className="grid grid-cols-3 gap-2 mb-3 text-sm">
                      <div>
                        <p className="text-slate-400 text-xs">Rating</p>
                        <p className="font-bold text-white">
                          {supplier.rating.toFixed(1)} ⭐
                          <span className="text-xs text-slate-400 ml-1">({supplier.reviews_count})</span>
                        </p>
                      </div>
                      <div>
                        <p className="text-slate-400 text-xs">Lead Time</p>
                        <p className="font-bold text-white">{supplier.lead_time_days}d</p>
                      </div>
                      <div>
                        <p className="text-slate-400 text-xs">Bulk Discount</p>
                        <p className="font-bold text-green-400">{supplier.bulk_discount}%</p>
                      </div>
                    </div>

                    <button className="w-full px-3 py-2 bg-cyan-500/20 hover:bg-cyan-500/30 text-cyan-300 rounded-lg font-semibold text-sm transition">
                      Get Quote
                    </button>
                  </div>
                ))
              )}
            </div>
          </div>
        </div>

        {/* Matches Widget */}
        <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
          <h2 className="text-xl font-bold text-white mb-4">Market Opportunities: 5,000+ Businesses Need This</h2>
          <div className="grid grid-cols-1 lg:grid-cols-3 gap-4">
            {state.potentialMatches.map((match) => (
              <div
                key={match.id}
                onClick={() => setState(prev => ({
                  ...prev,
                  selectedMatch: prev.selectedMatch === match.id ? null : match.id
                }))}
                className={`p-4 rounded-lg border cursor-pointer transition ${
                  state.selectedMatch === match.id
                    ? 'bg-green-500/20 border-green-500/50'
                    : 'bg-slate-700/30 border-slate-600/50 hover:border-slate-600'
                }`}
              >
                <div className="flex justify-between items-start mb-2">
                  <h3 className="text-white font-bold text-sm">{match.buyer_demand}</h3>
                  <span className="text-xs text-green-400 font-bold">{(match.success_rate * 100).toFixed(0)}%</span>
                </div>
                <p className="text-slate-300 text-sm mb-3">
                  {match.quantity} {match.unit}
                </p>
                <div className="space-y-2 text-xs mb-3">
                  <div className="flex justify-between">
                    <span className="text-slate-400">Suppliers Available</span>
                    <span className="font-bold text-white">{match.supplier_count}</span>
                  </div>
                  <div className="flex justify-between">
                    <span className="text-slate-400">Bulk Discount</span>
                    <span className="font-bold text-cyan-300">{match.bulk_discount}%</span>
                  </div>
                  <div className="flex justify-between">
                    <span className="text-slate-400">Est. Savings</span>
                    <span className="font-bold text-green-400">${(match.saved_amount / 1000).toFixed(1)}K</span>
                  </div>
                </div>

                {state.selectedMatch === match.id && (
                  <button
                    onClick={(e) => {
                      e.stopPropagation();
                      handleAcceptMatch(match.id);
                    }}
                    className="w-full px-3 py-2 bg-green-500 hover:bg-green-600 text-white rounded-lg font-semibold text-xs transition"
                  >
                    Accept Deal
                  </button>
                )}
              </div>
            ))}
          </div>
        </div>

        {/* Deal History */}
        <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
          <h2 className="text-xl font-bold text-white mb-4">Deal History (Last 30 Days)</h2>
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead>
                <tr className="border-b border-slate-700/50">
                  <th className="text-left py-3 px-4 text-slate-300 font-semibold">Date</th>
                  <th className="text-left py-3 px-4 text-slate-300 font-semibold">Buyer</th>
                  <th className="text-left py-3 px-4 text-slate-300 font-semibold">Supplier</th>
                  <th className="text-left py-3 px-4 text-slate-300 font-semibold">Product</th>
                  <th className="text-left py-3 px-4 text-slate-300 font-semibold">Quantity</th>
                  <th className="text-left py-3 px-4 text-slate-300 font-semibold">Discount</th>
                  <th className="text-left py-3 px-4 text-slate-300 font-semibold">Saved</th>
                  <th className="text-left py-3 px-4 text-slate-300 font-semibold">Status</th>
                </tr>
              </thead>
              <tbody>
                {state.matchHistory.map((match) => (
                  <tr key={match.id} className="border-b border-slate-700/30 hover:bg-slate-700/20 transition">
                    <td className="py-3 px-4 text-slate-300 text-xs">{new Date(match.date).toLocaleDateString()}</td>
                    <td className="py-3 px-4 text-white">{match.buyer_name}</td>
                    <td className="py-3 px-4 text-white">{match.supplier_name}</td>
                    <td className="py-3 px-4 text-white">{match.product}</td>
                    <td className="py-3 px-4 text-white">
                      {match.quantity} {match.unit}
                    </td>
                    <td className="py-3 px-4 text-green-400 font-semibold">{match.discount_rate}%</td>
                    <td className="py-3 px-4 text-cyan-400 font-semibold">${(match.amount_saved / 1000).toFixed(1)}K</td>
                    <td className="py-3 px-4">
                      <span className={`px-2 py-1 rounded text-xs font-semibold ${
                        match.status === 'completed'
                          ? 'bg-green-500/20 text-green-300'
                          : match.status === 'pending'
                          ? 'bg-amber-500/20 text-amber-300'
                          : 'bg-red-500/20 text-red-300'
                      }`}>
                        {match.status.charAt(0).toUpperCase() + match.status.slice(1)}
                      </span>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
            {state.matchHistory.length === 0 && (
              <p className="text-slate-400 text-center py-6">No deals yet</p>
            )}
          </div>
        </div>

        {/* Fee Structure */}
        <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
          <h2 className="text-xl font-bold text-white mb-4">Our Fee Model</h2>
          <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
            <div className="p-4 bg-slate-700/30 rounded-lg border border-slate-600/50">
              <p className="text-slate-400 text-sm mb-2">Platform Fee</p>
              <p className="text-2xl font-bold text-white">2%</p>
              <p className="text-xs text-slate-400 mt-2">On total deal value</p>
            </div>
            <div className="p-4 bg-slate-700/30 rounded-lg border border-slate-600/50">
              <p className="text-slate-400 text-sm mb-2">Your Savings</p>
              <p className="text-2xl font-bold text-green-400">98%</p>
              <p className="text-xs text-slate-400 mt-2">Of negotiated discount</p>
            </div>
            <div className="p-4 bg-slate-700/30 rounded-lg border border-slate-600/50">
              <p className="text-slate-400 text-sm mb-2">Avg ROI</p>
              <p className="text-2xl font-bold text-cyan-400">45x</p>
              <p className="text-xs text-slate-400 mt-2">Fee vs savings</p>
            </div>
          </div>
        </div>
      </div>
    </div>
  );
}
