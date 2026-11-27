import React, { useEffect, useState } from 'react';

export default function ZonesDashboard() {
  const [zones, setZones] = useState<any[]>([]);
  const [selectedZone, setSelectedZone] = useState<any>(null);
  const [operations, setOperations] = useState<any[]>([]);

  useEffect(() => {
    const fetchData = async () => {
      try {
        const zonesRes = await fetch('/api/autonomous/zones');
        const zonesData = await zonesRes.json();
        setZones(zonesData);

        if (zonesData.length > 0) {
          setSelectedZone(zonesData[0]);

          const opsRes = await fetch(`/api/autonomous/zones/${zonesData[0].id}/operations`);
          const opsData = await opsRes.json();
          setOperations(opsData);
        }
      } catch (error) {
        console.error('Error fetching zones data:', error);
      }
    };

    fetchData();
  }, []);

  const handleZoneSelect = async (zone: any) => {
    setSelectedZone(zone);

    try {
      const opsRes = await fetch(`/api/autonomous/zones/${zone.id}/operations`);
      const opsData = await opsRes.json();
      setOperations(opsData);
    } catch (error) {
      console.error('Error fetching zone operations:', error);
    }
  };

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800 p-8">
      <div className="max-w-7xl mx-auto">
        <h1 className="text-4xl font-bold text-white mb-8">🌍 Economic Zones</h1>

        {/* Zone List */}
        <div className="mb-8">
          <h2 className="text-2xl font-semibold text-white mb-4">Active Zones ({zones.length})</h2>
          <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-4 gap-4">
            {zones.map((zone) => (
              <button
                key={zone.id}
                onClick={() => handleZoneSelect(zone)}
                className={`p-4 rounded-lg transition border-2 ${
                  selectedZone?.id === zone.id
                    ? 'bg-blue-700 border-blue-500'
                    : 'bg-slate-700 border-slate-600 hover:border-blue-500'
                }`}
              >
                <p className="text-white font-semibold">{zone.industry}</p>
                <p className="text-gray-400 text-sm mt-1">{zone.members.length} members</p>
                <p className="text-green-400 text-sm mt-1">+{zone.marginImprovement.toFixed(1)}%</p>
              </button>
            ))}
          </div>
        </div>

        {/* Selected Zone Details */}
        {selectedZone && (
          <>
            <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700 mb-8">
              <h2 className="text-2xl font-semibold text-white mb-4">{selectedZone.industry} Zone</h2>

              <div className="grid grid-cols-1 md:grid-cols-3 gap-4 mb-6">
                <div className="bg-slate-700 p-4 rounded">
                  <p className="text-gray-400 text-sm">Member Companies</p>
                  <p className="text-white text-3xl font-bold">{selectedZone.members.length}</p>
                </div>
                <div className="bg-slate-700 p-4 rounded">
                  <p className="text-gray-400 text-sm">Margin Improvement</p>
                  <p className="text-white text-3xl font-bold text-green-400">+{selectedZone.marginImprovement.toFixed(1)}%</p>
                </div>
                <div className="bg-slate-700 p-4 rounded">
                  <p className="text-gray-400 text-sm">Benefits</p>
                  <p className="text-white font-semibold text-sm">{selectedZone.benefits.join(', ')}</p>
                </div>
              </div>
            </div>

            {/* Active Operations */}
            <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700 mb-8">
              <h2 className="text-2xl font-semibold text-white mb-4">Active Zone Operations</h2>
              <div className="space-y-3">
                {operations.map((op, idx) => (
                  <div key={idx} className="bg-slate-700 p-4 rounded flex justify-between items-center">
                    <div>
                      <p className="text-white font-semibold capitalize">{op.operationType.replace(/_/g, ' ')}</p>
                      <p className="text-gray-400 text-sm">{op.companies} companies participating</p>
                    </div>
                    <div className="text-right">
                      <p className="text-green-400 font-bold">${op.savings.toLocaleString()}</p>
                      <p className="text-gray-400 text-xs">Collective savings</p>
                    </div>
                  </div>
                ))}
              </div>
            </div>

            {/* Collective Purchasing */}
            <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700">
              <h2 className="text-2xl font-semibold text-white mb-4">Collective Purchasing Discounts</h2>
              <div className="space-y-3">
                {[
                  { supplier: 'Raw Materials Supplier', discount: 15, volume: 50000 },
                  { supplier: 'Components Distributor', discount: 12, volume: 30000 },
                  { supplier: 'Logistics Partner', discount: 8, volume: 20000 },
                ].map((item, idx) => (
                  <div key={idx} className="bg-slate-700 p-4 rounded">
                    <div className="flex justify-between items-start mb-2">
                      <p className="text-white font-semibold">{item.supplier}</p>
                      <span className="text-green-400 font-bold">{item.discount}% OFF</span>
                    </div>
                    <div className="w-full bg-slate-600 rounded-full h-2">
                      <div
                        className="bg-green-500 h-2 rounded-full"
                        style={{ width: `${(item.discount / 20) * 100}%` }}
                      />
                    </div>
                    <p className="text-gray-400 text-xs mt-2">Volume: ${item.volume.toLocaleString()}</p>
                  </div>
                ))}
              </div>
            </div>
          </>
        )}
      </div>
    </div>
  );
}
