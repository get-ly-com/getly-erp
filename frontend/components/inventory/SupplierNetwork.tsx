import React, { useState, useEffect } from 'react';

interface ReplacementOffer {
  offer_id: string;
  source_name: string;
  source_type: string;
  unit_price: number;
  lead_time_days: number;
  total_cost: number;
  confidence_score: number;
  status: string;
}

export default function SupplierNetwork({ tenantId }: { tenantId: string }) {
  const [stockoutDetected, setStockoutDetected] = useState(true);
  const [replacementOffers, setReplacementOffers] = useState<ReplacementOffer[]>([]);
  const [suppliers, setSuppliers] = useState<any[]>([]);
  const [loading, setLoading] = useState(false);
  const [selectedOffer, setSelectedOffer] = useState<string | null>(null);

  useEffect(() => {
    if (stockoutDetected) {
      findReplacements();
    }
    loadSuppliers();
  }, [tenantId]);

  async function findReplacements() {
    setLoading(true);
    try {
      // Mock: In real implementation, this would call findReplacementSuppliers with actual inventory item
      const response = await fetch('/api/inventory/supplier-network', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          tenantId,
          action: 'find_replacement',
          inventoryItemId: 'mock-id',
          quantity: 100,
        }),
      });
      const data = await response.json();
      setReplacementOffers(data.offers || []);
    } catch (error) {
      console.error('Failed to find replacements:', error);
    } finally {
      setLoading(false);
    }
  }

  async function loadSuppliers() {
    try {
      const response = await fetch('/api/inventory/supplier-network?tenantId=' + tenantId + '&scorecards=true');
      const data = await response.json();
      setSuppliers(data.suppliers || []);
    } catch (error) {
      console.error('Failed to load suppliers:', error);
    }
  }

  async function acceptReplacement(offerId: string) {
    setLoading(true);
    try {
      const response = await fetch('/api/inventory/supplier-network', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          tenantId,
          action: 'auto_reroute',
          replacementOfferId: offerId,
        }),
      });
      const data = await response.json();
      alert(`✅ Order rerouted! Expected delivery: ${data.order.expected_delivery}`);
      setStockoutDetected(false);
    } catch (error) {
      console.error('Failed to reroute:', error);
    } finally {
      setLoading(false);
    }
  }

  return (
    <div className="p-6">
      <h2 className="text-2xl font-bold text-white mb-6">🌐 Autonomous Supplier Network</h2>

      {/* Stockout Alert & Auto-Replacement */}
      {stockoutDetected && replacementOffers.length > 0 && (
        <div className="bg-gradient-to-r from-red-900/30 to-orange-900/30 border-2 border-red-600 rounded-lg p-6 mb-6">
          <div className="flex items-start justify-between mb-4">
            <div>
              <h3 className="text-xl font-bold text-red-200">🚨 Stockout Detected</h3>
              <p className="text-slate-300 mt-1">Auto-finding replacement suppliers...</p>
            </div>
            <span className="bg-red-600 text-white px-3 py-1 rounded-full text-sm font-semibold">URGENT</span>
          </div>

          <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
            {replacementOffers.slice(0, 3).map(offer => (
              <div
                key={offer.offer_id}
                onClick={() => setSelectedOffer(offer.offer_id)}
                className={`p-4 rounded-lg border-2 cursor-pointer transition ${
                  selectedOffer === offer.offer_id
                    ? 'border-blue-500 bg-blue-900/20'
                    : 'border-slate-600 bg-slate-800/30 hover:border-blue-500'
                }`}
              >
                <div className="font-semibold text-white mb-2">{offer.source_name}</div>
                <div className="text-sm text-slate-300 mb-3">
                  <div>💵 ${offer.unit_price.toFixed(2)}/unit</div>
                  <div>📦 Total: ${(offer.total_cost / 1000).toFixed(1)}K</div>
                  <div>⏱️ {offer.lead_time_days} day delivery</div>
                  <div>✅ {(offer.confidence_score * 100).toFixed(0)}% confidence</div>
                </div>
                <div className={`text-xs font-semibold px-2 py-1 rounded ${
                  offer.confidence_score > 0.8 ? 'bg-green-900/40 text-green-300' :
                  offer.confidence_score > 0.6 ? 'bg-yellow-900/40 text-yellow-300' :
                  'bg-red-900/40 text-red-300'
                }`}>
                  {offer.source_type === 'supplier' ? '🏭 Supplier' : '🤝 Network Member'}
                </div>
              </div>
            ))}
          </div>

          {selectedOffer && (
            <button
              onClick={() => acceptReplacement(selectedOffer)}
              disabled={loading}
              className="mt-4 w-full bg-gradient-to-r from-blue-600 to-blue-700 hover:from-blue-500 hover:to-blue-600 text-white font-bold py-3 rounded-lg transition disabled:opacity-50"
            >
              {loading ? '⏳ Rerouting...' : '🚀 Accept & Reroute Order'}
            </button>
          )}
        </div>
      )}

      {/* Supplier Scorecards */}
      <div className="mb-6">
        <h3 className="text-xl font-bold text-white mb-4">👥 Supplier Scorecards</h3>
        <div className="bg-slate-900/50 rounded-lg border border-slate-700 overflow-hidden">
          <table className="w-full">
            <thead>
              <tr className="border-b border-slate-700 bg-slate-800/50">
                <th className="px-6 py-3 text-left text-sm font-semibold text-slate-300">Supplier</th>
                <th className="px-6 py-3 text-center text-sm font-semibold text-slate-300">Reliability</th>
                <th className="px-6 py-3 text-center text-sm font-semibold text-slate-300">Quality</th>
                <th className="px-6 py-3 text-center text-sm font-semibold text-slate-300">Lead Time</th>
                <th className="px-6 py-3 text-center text-sm font-semibold text-slate-300">Cost Index</th>
                <th className="px-6 py-3 text-left text-sm font-semibold text-slate-300">Recommendation</th>
              </tr>
            </thead>
            <tbody>
              {suppliers.map((supplier, idx) => (
                <tr key={idx} className="border-b border-slate-700 hover:bg-slate-800/30 transition">
                  <td className="px-6 py-4 font-semibold text-white">{supplier.supplier_name}</td>
                  <td className="px-6 py-4 text-center">
                    <span className={`inline-block px-3 py-1 rounded-full text-sm font-semibold ${
                      supplier.reliability_score > 0.9 ? 'bg-green-900/40 text-green-300' :
                      supplier.reliability_score > 0.7 ? 'bg-blue-900/40 text-blue-300' :
                      'bg-yellow-900/40 text-yellow-300'
                    }`}>
                      {(supplier.reliability_score * 100).toFixed(0)}%
                    </span>
                  </td>
                  <td className="px-6 py-4 text-center text-white">{(supplier.quality_score * 100).toFixed(0)}%</td>
                  <td className="px-6 py-4 text-center text-white">{supplier.avg_lead_time_days}d</td>
                  <td className="px-6 py-4 text-center font-semibold text-white">{supplier.cost_index.toFixed(2)}x</td>
                  <td className="px-6 py-4 text-sm text-slate-300">{supplier.recommendation}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>

      {/* Network Stats */}
      <div className="grid grid-cols-3 gap-4">
        <div className="bg-slate-900/50 p-4 rounded-lg border border-slate-700">
          <div className="text-sm text-slate-400">Network Members Online</div>
          <div className="text-2xl font-bold text-green-400 mt-1">847</div>
        </div>
        <div className="bg-slate-900/50 p-4 rounded-lg border border-slate-700">
          <div className="text-sm text-slate-400">Avg Replacement Time</div>
          <div className="text-2xl font-bold text-blue-400 mt-1">2.3h</div>
        </div>
        <div className="bg-slate-900/50 p-4 rounded-lg border border-slate-700">
          <div className="text-sm text-slate-400">Getly Commission</div>
          <div className="text-2xl font-bold text-yellow-400 mt-1">$4.2K/mo</div>
        </div>
      </div>
    </div>
  );
}
