import React, { useState } from 'react';

export default function LiquidityEngine({ tenantId }: { tenantId: string }) {
  const [percentage, setPercentage] = useState(60);
  const [partner, setPartner] = useState('stripe_capital');
  const [offer, setOffer] = useState<any>(null);
  const [loading, setLoading] = useState(false);

  async function requestLiquidity() {
    setLoading(true);
    try {
      const response = await fetch('/api/inventory/valuation', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          tenantId,
          action: 'request_liquidity',
          percentage,
          partner,
        }),
      });
      const data = await response.json();
      setOffer(data);
    } catch (error) {
      console.error('Failed to request liquidity:', error);
    } finally {
      setLoading(false);
    }
  }

  async function acceptOffer() {
    setLoading(true);
    try {
      const response = await fetch('/api/inventory/valuation', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          tenantId,
          action: 'accept_liquidity',
          offerId: offer.offer_id,
        }),
      });
      const data = await response.json();
      alert(`💰 Settlement confirmed! You'll receive $${(data.settlement.amount / 1000).toFixed(1)}K in 2 hours`);
    } catch (error) {
      console.error('Failed to accept offer:', error);
    } finally {
      setLoading(false);
    }
  }

  return (
    <div className="p-6">
      <div className="max-w-2xl mx-auto">
        <h2 className="text-2xl font-bold text-white mb-6">🏦 Instant Inventory Liquidity</h2>
        <p className="text-slate-300 mb-6">Convert your inventory forecast into cash without debt or collateral</p>

        {!offer ? (
          <div className="bg-slate-900/50 border border-slate-700 rounded-lg p-6">
            <div className="mb-6">
              <label className="block text-sm font-semibold text-slate-300 mb-2">
                Liquidity Percentage
              </label>
              <input
                type="range"
                min="10"
                max="100"
                value={percentage}
                onChange={(e) => setPercentage(parseInt(e.target.value))}
                className="w-full h-2 bg-slate-700 rounded-lg appearance-none cursor-pointer"
              />
              <div className="text-right text-lg font-bold text-blue-400 mt-2">{percentage}% of inventory</div>
            </div>

            <div className="mb-6">
              <label className="block text-sm font-semibold text-slate-300 mb-3">
                Liquidity Partner
              </label>
              <div className="grid grid-cols-2 gap-3">
                {[
                  { id: 'stripe_capital', name: 'Stripe Capital', rate: '2% discount' },
                  { id: 'factoring_partner', name: 'Factoring Partner', rate: '3% discount' },
                ].map(p => (
                  <button
                    key={p.id}
                    onClick={() => setPartner(p.id)}
                    className={`p-4 rounded-lg border-2 transition text-left ${
                      partner === p.id
                        ? 'border-blue-500 bg-blue-900/20'
                        : 'border-slate-600 bg-slate-800/30 hover:border-slate-500'
                    }`}
                  >
                    <div className="font-semibold text-white">{p.name}</div>
                    <div className="text-sm text-slate-400">{p.rate}</div>
                  </button>
                ))}
              </div>
            </div>

            <button
              onClick={requestLiquidity}
              disabled={loading}
              className="w-full bg-gradient-to-r from-blue-600 to-blue-700 hover:from-blue-500 hover:to-blue-600 text-white font-bold py-3 rounded-lg transition disabled:opacity-50"
            >
              {loading ? 'Processing...' : '💰 Get Liquidity Offer'}
            </button>
          </div>
        ) : (
          <div className="bg-gradient-to-br from-green-900/20 to-green-800/10 border-2 border-green-600 rounded-lg p-6">
            <div className="mb-6">
              <h3 className="text-xl font-bold text-green-200 mb-4">✅ Offer Ready</h3>
              <div className="space-y-3">
                <div className="flex justify-between">
                  <span className="text-slate-300">Inventory Value</span>
                  <span className="font-bold text-white">${(offer.inventory_value / 1000).toFixed(1)}K</span>
                </div>
                <div className="flex justify-between">
                  <span className="text-slate-300">Liquidity Discount</span>
                  <span className="font-bold text-white">{offer.discount_percent}%</span>
                </div>
                <div className="flex justify-between">
                  <span className="text-slate-300">You Receive</span>
                  <span className="text-2xl font-bold text-green-400">${(offer.amount_to_receive / 1000).toFixed(1)}K</span>
                </div>
                <div className="flex justify-between">
                  <span className="text-slate-300">Getly Fee</span>
                  <span className="font-bold text-blue-300">${(offer.getly_fee / 1000).toFixed(1)}K</span>
                </div>
              </div>
            </div>

            <div className="bg-slate-800/50 p-3 rounded mb-6 text-sm text-slate-300">
              ⏱️ Offer expires in <strong>{offer.expiry_date}</strong> • Settlement in 2 hours
            </div>

            <button
              onClick={acceptOffer}
              disabled={loading}
              className="w-full bg-gradient-to-r from-green-600 to-green-700 hover:from-green-500 hover:to-green-600 text-white font-bold py-3 rounded-lg transition disabled:opacity-50"
            >
              {loading ? 'Settling...' : '🚀 Accept & Get Funded'}
            </button>
          </div>
        )}
      </div>
    </div>
  );
}
