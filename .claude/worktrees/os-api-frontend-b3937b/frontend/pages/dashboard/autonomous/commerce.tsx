import React, { useEffect, useState } from 'react';

export default function CommerceDashboard() {
  const [negotiations, setNegotiations] = useState<any[]>([]);
  const [metrics, setMetrics] = useState<any>(null);

  useEffect(() => {
    const fetchData = async () => {
      try {
        const [negsRes, metricsRes] = await Promise.all([
          fetch('/api/autonomous/commerce/negotiations?status=active'),
          fetch('/api/autonomous/commerce/metrics'),
        ]);

        const negsData = await negsRes.json();
        const metricsData = await metricsRes.json();

        setNegotiations(negsData);
        setMetrics(metricsData);
      } catch (error) {
        console.error('Error fetching commerce data:', error);
      }
    };

    fetchData();
    const interval = setInterval(fetchData, 5000);
    return () => clearInterval(interval);
  }, []);

  const handleSettleNegotiation = async (negotiationId: string) => {
    try {
      const response = await fetch('/api/autonomous/commerce/settle', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ negotiationId }),
      });

      if (response.ok) {
        const data = await response.json();
        // Show success toast and refresh
        const negsRes = await fetch('/api/autonomous/commerce/negotiations?status=active');
        const negsData = await negsRes.json();
        setNegotiations(negsData);
      }
    } catch (error) {
      console.error('Error settling negotiation:', error);
    }
  };

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800 p-8">
      <div className="max-w-7xl mx-auto">
        <h1 className="text-4xl font-bold text-white mb-8">🤝 AI-to-AI Commerce Hub</h1>

        {/* Active Negotiations */}
        <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700 mb-8">
          <h2 className="text-2xl font-semibold text-white mb-4">Active Negotiations ({negotiations.length})</h2>
          <div className="space-y-4">
            {negotiations.map((neg) => (
              <div key={neg.id} className="bg-slate-700 p-4 rounded-lg border border-slate-600">
                <div className="flex justify-between items-start mb-3">
                  <div>
                    <p className="text-white font-semibold">Negotiation Round {neg.round}</p>
                    <p className="text-gray-400 text-sm">{neg.buyerId} ↔ {neg.sellerId}</p>
                  </div>
                  <span className="bg-blue-600 text-white px-3 py-1 rounded text-sm font-semibold">{neg.status}</span>
                </div>

                <div className="grid grid-cols-3 gap-4 mb-3">
                  <div>
                    <p className="text-gray-400 text-xs mb-1">Current Price</p>
                    <p className="text-white font-semibold">${neg.offerPrice.toLocaleString()}</p>
                  </div>
                  <div>
                    <p className="text-gray-400 text-xs mb-1">Quantity</p>
                    <p className="text-white font-semibold">{neg.quantity} units</p>
                  </div>
                  <div>
                    <p className="text-gray-400 text-xs mb-1">Total Value</p>
                    <p className="text-white font-semibold">${(neg.offerPrice * neg.quantity).toLocaleString()}</p>
                  </div>
                </div>

                <button
                  onClick={() => handleSettleNegotiation(neg.id)}
                  className="w-full bg-green-600 hover:bg-green-700 text-white font-semibold py-2 px-4 rounded transition"
                >
                  Approve & Execute
                </button>
              </div>
            ))}
          </div>
        </div>

        {/* Metrics */}
        <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Transaction Success Rate</p>
            <p className="text-white text-3xl font-bold">{(metrics?.successRate || 0).toFixed(1)}%</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Avg Price per Deal</p>
            <p className="text-white text-3xl font-bold">${(metrics?.avgPrice || 0).toLocaleString()}</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Total Deals This Month</p>
            <p className="text-white text-3xl font-bold">{metrics?.totalDeals || 0}</p>
          </div>
        </div>

        {/* Contract Terms Examples */}
        <div className="mt-8 bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700">
          <h2 className="text-2xl font-semibold text-white mb-4">Recent Completed Contracts</h2>
          <div className="space-y-3">
            {[1, 2, 3].map((i) => (
              <div key={i} className="bg-slate-700 p-4 rounded flex justify-between items-center">
                <div>
                  <p className="text-white font-semibold">Contract #{i}</p>
                  <p className="text-gray-400 text-sm">Delivery: 2-3 business days</p>
                </div>
                <span className="text-green-400 font-bold">${(50000 * i).toLocaleString()}</span>
              </div>
            ))}
          </div>
        </div>
      </div>
    </div>
  );
}
