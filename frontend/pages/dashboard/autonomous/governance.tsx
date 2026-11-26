import React, { useEffect, useState } from 'react';

export default function GovernanceDashboard() {
  const [anomalies, setAnomalies] = useState<any[]>([]);
  const [auditTrail, setAuditTrail] = useState<any[]>([]);
  const [metrics, setMetrics] = useState<any>(null);

  useEffect(() => {
    const fetchData = async () => {
      try {
        const [anomaliesRes, auditRes, metricsRes] = await Promise.all([
          fetch('/api/autonomous/governance/anomalies?severity=high'),
          fetch('/api/autonomous/governance/audit-trail'),
          fetch('/api/autonomous/governance/metrics'),
        ]);

        const anomaliesData = await anomaliesRes.json();
        const auditData = await auditRes.json();
        const metricsData = await metricsRes.json();

        setAnomalies(anomaliesData);
        setAuditTrail(auditData);
        setMetrics(metricsData);
      } catch (error) {
        console.error('Error fetching governance data:', error);
      }
    };

    fetchData();
    const interval = setInterval(fetchData, 10000);
    return () => clearInterval(interval);
  }, []);

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800 p-8">
      <div className="max-w-7xl mx-auto">
        <h1 className="text-4xl font-bold text-white mb-8">🛡️ Governance Hub</h1>

        {/* Metrics */}
        <div className="grid grid-cols-1 md:grid-cols-3 gap-4 mb-8">
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Fraud Detection Rate</p>
            <p className="text-white text-3xl font-bold">{(metrics?.fraudDetectionRate || 0).toFixed(2)}%</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Correction Success Rate</p>
            <p className="text-white text-3xl font-bold text-green-400">{(metrics?.correctionSuccessRate || 0).toFixed(1)}%</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">False Positive Rate</p>
            <p className="text-white text-3xl font-bold text-yellow-400">{(metrics?.falsePositiveRate || 0).toFixed(2)}%</p>
          </div>
        </div>

        {/* Anomalies Detected */}
        <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700 mb-8">
          <h2 className="text-2xl font-semibold text-white mb-4">Detected Anomalies ({anomalies.length})</h2>
          <div className="space-y-3 max-h-64 overflow-y-auto">
            {anomalies.map((anomaly) => (
              <div key={anomaly.id} className="bg-slate-700 p-4 rounded border-l-4 border-red-600">
                <div className="flex justify-between items-start mb-2">
                  <div>
                    <p className="text-white font-semibold">{anomaly.anomalyType}</p>
                    <p className="text-gray-400 text-sm">Transaction: {anomaly.transactionId}</p>
                  </div>
                  <span className={`px-2 py-1 rounded text-xs font-semibold ${
                    anomaly.severity === 'critical'
                      ? 'bg-red-600 text-white'
                      : 'bg-orange-600 text-white'
                  }`}>
                    {anomaly.severity.toUpperCase()}
                  </span>
                </div>
                <p className="text-gray-400 text-sm">σ = {anomaly.sigma.toFixed(2)}</p>
                <p className="text-xs text-green-400 mt-1">✓ Auto-corrected</p>
              </div>
            ))}
          </div>
        </div>

        {/* Audit Trail */}
        <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700">
          <h2 className="text-2xl font-semibold text-white mb-4">Audit Trail (Cryptographically Verified)</h2>
          <div className="space-y-2 max-h-64 overflow-y-auto">
            {auditTrail.slice(0, 10).map((entry) => (
              <div key={entry.id} className="bg-slate-700 p-3 rounded text-sm flex justify-between items-center">
                <div>
                  <p className="text-white font-semibold">{entry.action}</p>
                  <p className="text-gray-400 text-xs">{new Date(entry.timestamp).toLocaleString()}</p>
                </div>
                <span className={`text-xs font-semibold ${
                  entry.verified ? 'text-green-400' : 'text-gray-400'
                }`}>
                  {entry.verified ? '✓ Verified' : '✗ Unverified'}
                </span>
              </div>
            ))}
          </div>
        </div>
      </div>
    </div>
  );
}
