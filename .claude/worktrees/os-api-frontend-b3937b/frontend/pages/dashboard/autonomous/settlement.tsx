import React, { useEffect, useState } from 'react';

export default function SettlementDashboard() {
  const [paymentFlows, setPaymentFlows] = useState<any[]>([]);
  const [status, setStatus] = useState<any>(null);
  const [rates, setRates] = useState<any>(null);
  const [metrics, setMetrics] = useState<any>(null);

  useEffect(() => {
    const fetchData = async () => {
      try {
        const [flowsRes, statusRes, ratesRes, metricsRes] = await Promise.all([
          fetch('/api/autonomous/settlement/flows'),
          fetch('/api/autonomous/settlement/status'),
          fetch('/api/autonomous/settlement/rates'),
          fetch('/api/autonomous/settlement/metrics'),
        ]);

        const flowsData = await flowsRes.json();
        const statusData = await statusRes.json();
        const ratesData = await ratesRes.json();
        const metricsData = await metricsRes.json();

        setPaymentFlows(flowsData);
        setStatus(statusData);
        setRates(ratesData);
        setMetrics(metricsData);
      } catch (error) {
        console.error('Error fetching settlement data:', error);
      }
    };

    fetchData();
    const interval = setInterval(fetchData, 5000);
    return () => clearInterval(interval);
  }, []);

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800 p-8">
      <div className="max-w-7xl mx-auto">
        <h1 className="text-4xl font-bold text-white mb-8">🌐 Cross-Border Settlement Network</h1>

        {/* Metrics */}
        <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-4 gap-4 mb-8">
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Pending Payments</p>
            <p className="text-white text-3xl font-bold">{status?.pendingPayments || 0}</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Cleared Today</p>
            <p className="text-white text-3xl font-bold text-green-400">{status?.clearedPayments || 0}</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Avg Settlement Time</p>
            <p className="text-white text-3xl font-bold">2s</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Success Rate</p>
            <p className="text-white text-3xl font-bold text-green-400">{(metrics?.successRate || 100).toFixed(1)}%</p>
          </div>
        </div>

        {/* Real-Time Payment Flows */}
        <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700 mb-8">
          <h2 className="text-2xl font-semibold text-white mb-4">Real-Time Payment Flows</h2>
          <div className="space-y-3 max-h-64 overflow-y-auto">
            {paymentFlows.map((flow) => (
              <div key={flow.id} className="bg-slate-700 p-4 rounded flex justify-between items-center">
                <div className="flex-1">
                  <p className="text-white font-semibold">{flow.fromCompanyId} → {flow.toCompanyId}</p>
                  <p className="text-gray-400 text-sm">{flow.currency} | {flow.settlementTime}ms</p>
                </div>
                <div className="text-right">
                  <p className="text-white font-bold">${flow.amount.toLocaleString()}</p>
                  <span className={`text-xs font-semibold ${
                    flow.status === 'cleared'
                      ? 'text-green-400'
                      : flow.status === 'pending'
                      ? 'text-yellow-400'
                      : 'text-red-400'
                  }`}>
                    {flow.status.toUpperCase()}
                  </span>
                </div>
              </div>
            ))}
          </div>
        </div>

        {/* Currency Exchange Rates */}
        <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700 mb-8">
          <h2 className="text-2xl font-semibold text-white mb-4">Live FX Rates</h2>
          <div className="grid grid-cols-2 md:grid-cols-3 lg:grid-cols-4 gap-3">
            {rates && Object.entries(rates).map(([pair, rate]) => (
              <div key={pair} className="bg-slate-700 p-3 rounded text-center">
                <p className="text-gray-400 text-xs font-semibold">{pair}</p>
                <p className="text-white font-bold">{(rate as number).toFixed(4)}</p>
              </div>
            ))}
          </div>
        </div>

        {/* Summary Stats */}
        <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Total Volume (24h)</p>
            <p className="text-white text-3xl font-bold">${(status?.totalVolume || 0).toLocaleString()}</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Average Fee</p>
            <p className="text-white text-3xl font-bold">{(metrics?.avgFee || 0.1).toFixed(2)}%</p>
          </div>
        </div>
      </div>
    </div>
  );
}
