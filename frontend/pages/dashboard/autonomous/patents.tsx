import React, { useEffect, useState } from 'react';

export default function PatentsDashboard() {
  const [patents, setPatents] = useState<any[]>([]);
  const [licensing, setLicensing] = useState<any[]>([]);
  const [metrics, setMetrics] = useState<any>(null);
  const [projections, setProjections] = useState<any[]>([]);

  useEffect(() => {
    const fetchData = async () => {
      try {
        const [patentsRes, licensingRes, metricsRes, projectionsRes] = await Promise.all([
          fetch('/api/autonomous/patents'),
          fetch('/api/autonomous/patents/licensing'),
          fetch('/api/autonomous/patents/metrics'),
          fetch('/api/autonomous/patents/projections'),
        ]);

        const patentsData = await patentsRes.json();
        const licensingData = await licensingRes.json();
        const metricsData = await metricsRes.json();
        const projectionsData = await projectionsRes.json();

        setPatents(patentsData);
        setLicensing(licensingData);
        setMetrics(metricsData);
        setProjections(projectionsData);
      } catch (error) {
        console.error('Error fetching patents data:', error);
      }
    };

    fetchData();
  }, []);

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800 p-8">
      <div className="max-w-7xl mx-auto">
        <h1 className="text-4xl font-bold text-white mb-8">🔬 Patent & Royalties</h1>

        {/* Key Metrics */}
        <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-4 gap-4 mb-8">
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Total Patents</p>
            <p className="text-white text-3xl font-bold">{metrics?.totalPatents || 0}</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Patent ROI</p>
            <p className="text-white text-3xl font-bold">{(metrics?.patentRoi || 0).toFixed(2)}x</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Licensing Rate</p>
            <p className="text-white text-3xl font-bold">{(metrics?.licensingRate || 0).toFixed(1)}%</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Annual Royalty Income</p>
            <p className="text-white text-3xl font-bold text-green-400">${(metrics?.annualRoyaltyIncome || 0).toLocaleString()}</p>
          </div>
        </div>

        {/* Patents */}
        <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700 mb-8">
          <h2 className="text-2xl font-semibold text-white mb-4">Patents ({patents.length})</h2>
          <div className="space-y-3 max-h-64 overflow-y-auto">
            {patents.map((patent) => (
              <div key={patent.id} className="bg-slate-700 p-4 rounded">
                <div className="flex justify-between items-start mb-2">
                  <div>
                    <p className="text-white font-semibold">{patent.title}</p>
                    <p className="text-gray-400 text-sm">{patent.description}</p>
                  </div>
                  <span className={`px-2 py-1 rounded text-xs font-semibold ${
                    patent.filingStatus === 'approved'
                      ? 'bg-green-600 text-white'
                      : patent.filingStatus === 'filed'
                      ? 'bg-blue-600 text-white'
                      : 'bg-yellow-600 text-white'
                  }`}>
                    {patent.filingStatus.toUpperCase()}
                  </span>
                </div>
                <p className="text-gray-400 text-xs">
                  Filed: {patent.countries.join(', ')} | {new Date(patent.filedDate).toLocaleDateString()}
                </p>
              </div>
            ))}
          </div>
        </div>

        {/* Licensing Revenue */}
        <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700 mb-8">
          <h2 className="text-2xl font-semibold text-white mb-4">Active Licenses</h2>
          <div className="space-y-3">
            {licensing.map((license, idx) => (
              <div key={idx} className="bg-slate-700 p-4 rounded flex justify-between items-center">
                <div>
                  <p className="text-white font-semibold">Patent License #{idx + 1}</p>
                  <p className="text-gray-400 text-sm">{license.activeLicensees} active licensees</p>
                </div>
                <div className="text-right">
                  <p className="text-green-400 font-bold">${license.revenue.toLocaleString()}</p>
                  <p className="text-gray-400 text-xs">Monthly revenue</p>
                </div>
              </div>
            ))}
          </div>
        </div>

        {/* Revenue Projections */}
        <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700">
          <h2 className="text-2xl font-semibold text-white mb-4">12-Month Royalty Revenue Forecast</h2>
          <div className="space-y-2">
            {projections.map((projection, idx) => (
              <div key={idx} className="flex items-center gap-4">
                <span className="text-gray-400 text-sm w-20">{projection.month}</span>
                <div className="flex-1 bg-slate-700 rounded h-8 relative">
                  <div
                    className="bg-gradient-to-r from-blue-500 to-cyan-500 h-8 rounded flex items-center justify-end pr-2"
                    style={{ width: `${Math.min((projection.projectedRevenue / 10000) * 100, 100)}%` }}
                  >
                    <span className="text-white text-xs font-semibold">
                      ${(projection.projectedRevenue / 1000).toFixed(0)}k
                    </span>
                  </div>
                </div>
              </div>
            ))}
          </div>
        </div>
      </div>
    </div>
  );
}
