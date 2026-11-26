import React, { useState, useEffect } from 'react';
import { supabase } from '@/lib/supabase';

interface CircularMatchesProps {
  tenantId: string;
  networkId: string;
  nodeId: string;
  onMatchAccepted?: () => void;
}

interface Match {
  match_id: string;
  supplier_name: string;
  buyer_name: string;
  product_name: string;
  matched_quantity: number;
  agreed_price_per_unit: number;
  total_agreed_amount: number;
  platform_fee_amount: number;
  match_score: number;
  status: string;
  proposed_at: string;
}

export default function CircularMatches({
  tenantId,
  networkId,
  nodeId,
  onMatchAccepted,
}: CircularMatchesProps) {
  const [matches, setMatches] = useState<Match[]>([]);
  const [loading, setLoading] = useState(false);
  const [accepting, setAccepting] = useState<string | null>(null);
  const [message, setMessage] = useState<{ type: 'success' | 'error'; text: string } | null>(null);

  useEffect(() => {
    loadMatches();
  }, [tenantId, networkId]);

  const loadMatches = async () => {
    try {
      setLoading(true);
      const { data, error } = await supabase.rpc('get_marketplace_matches', {
        p_tenant: tenantId,
        p_network_id: networkId,
        p_status: 'proposed',
        p_limit: 50,
      });

      if (error) {
        console.error('Error loading matches:', error);
      } else if (data) {
        setMatches(data);
      }
    } catch (err) {
      console.error('Error:', err);
    } finally {
      setLoading(false);
    }
  };

  const handleAcceptMatch = async (matchId: string) => {
    try {
      setAccepting(matchId);
      setMessage(null);

      const { data, error } = await supabase.rpc('accept_match', {
        p_tenant: tenantId,
        p_match_id: matchId,
      });

      if (error) {
        setMessage({ type: 'error', text: `Error: ${error.message}` });
      } else if (data) {
        setMessage({ type: 'success', text: 'Match accepted! Transaction created.' });
        setMatches(matches.filter(m => m.match_id !== matchId));
        onMatchAccepted?.();
      }
    } catch (err) {
      setMessage({ type: 'error', text: `Error: ${err instanceof Error ? err.message : 'Unknown error'}` });
    } finally {
      setAccepting(null);
    }
  };

  return (
    <div className="space-y-6">
      <div className="flex justify-between items-center">
        <div>
          <h2 className="text-2xl font-bold text-white">AI-Powered Matches</h2>
          <p className="text-slate-400 text-sm mt-1">
            {matches.length} potential matches found • Avg match score: {matches.length > 0 ? (matches.reduce((sum, m) => sum + m.match_score, 0) / matches.length * 100).toFixed(0) : 0}%
          </p>
        </div>
        <button
          onClick={loadMatches}
          disabled={loading}
          className="px-4 py-2 bg-blue-600 hover:bg-blue-700 disabled:bg-slate-600 text-white rounded-lg font-semibold transition-colors"
        >
          {loading ? 'Loading...' : 'Refresh'}
        </button>
      </div>

      {message && (
        <div
          className={`p-4 rounded-lg ${
            message.type === 'success'
              ? 'bg-green-900/30 border border-green-700 text-green-300'
              : 'bg-red-900/30 border border-red-700 text-red-300'
          }`}
        >
          {message.text}
        </div>
      )}

      {matches.length === 0 ? (
        <div className="bg-slate-700/50 p-8 rounded-lg border border-slate-600 text-center">
          <p className="text-slate-400 mb-4">No matches found yet.</p>
          <p className="text-sm text-slate-500">
            Post your excess inventory or demand to get started, and the AI will automatically find matches for you.
          </p>
        </div>
      ) : (
        <div className="space-y-4">
          {matches.map(match => (
            <div
              key={match.match_id}
              className="bg-slate-700/50 border border-slate-600 rounded-lg p-6 hover:border-blue-500/50 transition-colors"
            >
              <div className="grid grid-cols-1 md:grid-cols-5 gap-4 mb-4">
                {/* Product & Parties */}
                <div className="md:col-span-2">
                  <div className="text-sm text-slate-400 mb-1">Product</div>
                  <div className="text-lg font-semibold text-white mb-3">{match.product_name}</div>
                  <div className="text-sm">
                    <div className="text-slate-300">
                      <span className="text-blue-400">Seller:</span> {match.supplier_name}
                    </div>
                    <div className="text-slate-300">
                      <span className="text-green-400">Buyer:</span> {match.buyer_name}
                    </div>
                  </div>
                </div>

                {/* Quantity & Price */}
                <div>
                  <div className="text-sm text-slate-400 mb-1">Quantity</div>
                  <div className="text-xl font-bold text-white">{match.matched_quantity}</div>
                  <div className="text-sm text-slate-400">units</div>
                </div>

                {/* Pricing */}
                <div>
                  <div className="text-sm text-slate-400 mb-1">Unit Price</div>
                  <div className="text-xl font-bold text-green-400">${match.agreed_price_per_unit.toFixed(2)}</div>
                  <div className="text-sm text-slate-400">per unit</div>
                </div>

                {/* Total & Fee */}
                <div>
                  <div className="text-sm text-slate-400 mb-1">Total Value</div>
                  <div className="text-xl font-bold text-white">${match.total_agreed_amount.toFixed(2)}</div>
                  <div className="text-xs text-orange-400">Fee: ${match.platform_fee_amount.toFixed(2)}</div>
                </div>
              </div>

              {/* Match Score & Actions */}
              <div className="flex justify-between items-center pt-4 border-t border-slate-600">
                <div className="flex items-center gap-6">
                  {/* Match Score */}
                  <div className="flex items-center gap-2">
                    <div className="text-sm text-slate-400">Match Score:</div>
                    <div className="flex items-center gap-2">
                      <div className="w-20 h-2 bg-slate-600 rounded-full overflow-hidden">
                        <div
                          className={`h-full transition-colors ${
                            match.match_score >= 0.8
                              ? 'bg-green-500'
                              : match.match_score >= 0.6
                              ? 'bg-yellow-500'
                              : 'bg-red-500'
                          }`}
                          style={{ width: `${match.match_score * 100}%` }}
                        />
                      </div>
                      <span className="text-white font-semibold">{(match.match_score * 100).toFixed(0)}%</span>
                    </div>
                  </div>

                  {/* Posted Time */}
                  <div className="text-sm text-slate-500">
                    Posted: {new Date(match.proposed_at).toLocaleDateString()}
                  </div>
                </div>

                {/* Accept Button */}
                <button
                  onClick={() => handleAcceptMatch(match.match_id)}
                  disabled={accepting === match.match_id}
                  className="px-6 py-2 bg-green-600 hover:bg-green-700 disabled:bg-slate-600 text-white rounded-lg font-semibold transition-colors"
                >
                  {accepting === match.match_id ? 'Accepting...' : 'Accept Match'}
                </button>
              </div>
            </div>
          ))}
        </div>
      )}

      <div className="bg-purple-900/20 border border-purple-700/50 p-4 rounded-lg">
        <p className="text-sm text-slate-300">
          ⚡ <span className="font-semibold">AI Matching Algorithm:</span> Matches are scored based on product category, pricing fit,
          quantity requirements, condition, and logistics compatibility. Higher scores indicate better matches for circular economy success.
        </p>
      </div>
    </div>
  );
}
