import React, { useEffect, useState } from 'react';

export default function EquityDashboard() {
  const [ownershipTree, setOwnershipTree] = useState<any>(null);
  const [metrics, setMetrics] = useState<any>(null);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    const fetchData = async () => {
      try {
        const [treeRes, metricsRes] = await Promise.all([
          fetch('/api/autonomous/equity/network-topology'),
          fetch('/api/autonomous/equity/metrics'),
        ]);

        const treeData = await treeRes.json();
        const metricsData = await metricsRes.json();

        setOwnershipTree(treeData);
        setMetrics(metricsData);
      } catch (error) {
        console.error('Error fetching equity data:', error);
      } finally {
        setLoading(false);
      }
    };

    fetchData();
  }, []);

  const handleSpawn = async () => {
    try {
      const response = await fetch('/api/autonomous/equity/spawn', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          parentCompanyId: ownershipTree.id,
          newCompanyName: `${ownershipTree.name} Spinoff`,
          country: 'US',
          industry: 'tech',
        }),
      });

      if (response.ok) {
        // Refresh data
        const treeRes = await fetch('/api/autonomous/equity/network-topology');
        const treeData = await treeRes.json();
        setOwnershipTree(treeData);
      }
    } catch (error) {
      console.error('Error spawning company:', error);
    }
  };

  if (loading) return <div className="text-white p-8">Loading...</div>;

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800 p-8">
      <div className="max-w-7xl mx-auto">
        <h1 className="text-4xl font-bold text-white mb-8">🌳 Equity Network Map</h1>

        {/* Ownership Tree Visualization */}
        <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700 mb-8">
          <h2 className="text-2xl font-semibold text-white mb-4">Company Ownership Tree</h2>
          <div className="bg-slate-700 rounded p-6 min-h-64">
            <div className="flex justify-center">
              <div className="text-center">
                <div className="bg-blue-600 px-6 py-3 rounded-lg text-white font-semibold mb-6">
                  {ownershipTree?.name}
                  <p className="text-xs text-gray-200 mt-1">${(ownershipTree?.revenue || 0).toLocaleString()}</p>
                </div>
                {ownershipTree?.children && ownershipTree.children.length > 0 && (
                  <div className="flex justify-center gap-6 mt-8">
                    {ownershipTree.children.map((child: any, idx: number) => (
                      <div key={idx} className="text-center">
                        <div className="h-8 w-0.5 bg-gray-500 mx-auto mb-4"></div>
                        <div className="bg-cyan-600 px-4 py-2 rounded text-white text-sm font-semibold">
                          {child.name}
                          <p className="text-xs text-gray-200">51% ownership</p>
                        </div>
                      </div>
                    ))}
                  </div>
                )}
              </div>
            </div>
          </div>
          <button
            onClick={handleSpawn}
            className="mt-4 bg-blue-600 hover:bg-blue-700 text-white font-semibold py-2 px-4 rounded transition"
          >
            + Spawn New Company
          </button>
        </div>

        {/* Metrics Grid */}
        <div className="grid grid-cols-1 md:grid-cols-4 gap-4">
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Total Companies</p>
            <p className="text-white text-3xl font-bold">{metrics?.totalCompanies || 0}</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Spawn Rate (30d)</p>
            <p className="text-white text-3xl font-bold">{(metrics?.spawnRate || 0).toFixed(1)}%</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Avg Revenue</p>
            <p className="text-white text-3xl font-bold">${(metrics?.avgRevenue || 0).toLocaleString()}</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Network Size</p>
            <p className="text-white text-3xl font-bold">{metrics?.networkSize || 0}</p>
          </div>
        </div>

        {/* Dividend Flows */}
        <div className="mt-8 bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700">
          <h2 className="text-2xl font-semibold text-white mb-4">Dividend Flows</h2>
          <div className="space-y-3">
            <div className="bg-slate-700 p-4 rounded flex justify-between items-center">
              <span className="text-white">Parent Company Monthly Dividend</span>
              <span className="text-green-400 font-bold">+$45,000</span>
            </div>
            <div className="bg-slate-700 p-4 rounded flex justify-between items-center">
              <span className="text-white">Spinoff #1 Quarterly Distribution</span>
              <span className="text-green-400 font-bold">+$12,500</span>
            </div>
            <div className="bg-slate-700 p-4 rounded flex justify-between items-center">
              <span className="text-white">Network Total Annual Income</span>
              <span className="text-green-400 font-bold text-lg">+$693,000</span>
            </div>
          </div>
        </div>
      </div>
    </div>
  );
}
