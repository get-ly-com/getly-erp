import React, { useEffect, useState } from 'react';

export default function VCDashboard() {
  const [fundMetrics, setFundMetrics] = useState<any>(null);
  const [portfolio, setPortfolio] = useState<any[]>([]);

  useEffect(() => {
    const fetchData = async () => {
      try {
        const [metricsRes, portfolioRes] = await Promise.all([
          fetch('/api/autonomous/vc/fund-metrics'),
          fetch('/api/autonomous/vc/portfolio'),
        ]);

        const metricsData = await metricsRes.json();
        const portfolioData = await portfolioRes.json();

        setFundMetrics(metricsData);
        setPortfolio(portfolioData);
      } catch (error) {
        console.error('Error fetching VC data:', error);
      }
    };

    fetchData();
  }, []);

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800 p-8">
      <div className="max-w-7xl mx-auto">
        <h1 className="text-4xl font-bold text-white mb-8">💰 Autonomous VC Fund</h1>

        {/* Fund Metrics */}
        <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-4 gap-4 mb-8">
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Total Capital</p>
            <p className="text-white text-3xl font-bold">${(fundMetrics?.totalCapital || 0).toLocaleString()}</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Deployed Capital</p>
            <p className="text-white text-3xl font-bold">${(fundMetrics?.deployedCapital || 0).toLocaleString()}</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Available Capital</p>
            <p className="text-white text-3xl font-bold">${(fundMetrics?.availableCapital || 0).toLocaleString()}</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Average ROI</p>
            <p className="text-white text-3xl font-bold text-green-400">{(fundMetrics?.roi || 1).toFixed(2)}x</p>
          </div>
        </div>

        {/* Portfolio */}
        <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700">
          <h2 className="text-2xl font-semibold text-white mb-4">Portfolio Companies ({portfolio.length})</h2>
          <div className="overflow-x-auto">
            <table className="w-full">
              <thead>
                <tr className="border-b border-slate-700">
                  <th className="text-left py-3 px-4 text-gray-400 font-semibold">Company</th>
                  <th className="text-left py-3 px-4 text-gray-400 font-semibold">Score</th>
                  <th className="text-left py-3 px-4 text-gray-400 font-semibold">Valuation</th>
                  <th className="text-left py-3 px-4 text-gray-400 font-semibold">Return Multiple</th>
                  <th className="text-left py-3 px-4 text-gray-400 font-semibold">Status</th>
                </tr>
              </thead>
              <tbody>
                {portfolio.map((company: any) => (
                  <tr key={company.companyId} className="border-b border-slate-700 hover:bg-slate-700">
                    <td className="py-3 px-4 text-white">{company.companyId}</td>
                    <td className="py-3 px-4">
                      <div className="w-16 bg-slate-700 rounded-full h-2">
                        <div
                          className="bg-blue-500 h-2 rounded-full"
                          style={{ width: `${company.score}%` }}
                        />
                      </div>
                    </td>
                    <td className="py-3 px-4 text-white">${(company.valuationMultiple * 1000000).toLocaleString()}</td>
                    <td className="py-3 px-4 text-green-400 font-semibold">{company.returnMultiple.toFixed(2)}x</td>
                    <td className="py-3 px-4">
                      <span className={`px-2 py-1 rounded text-xs font-semibold ${
                        company.exitEvent === 'potential_acquisition'
                          ? 'bg-purple-600 text-white'
                          : 'bg-blue-600 text-white'
                      }`}>
                        {company.exitEvent === 'potential_acquisition' ? '🎯 Acquire' : 'Hold'}
                      </span>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      </div>
    </div>
  );
}
