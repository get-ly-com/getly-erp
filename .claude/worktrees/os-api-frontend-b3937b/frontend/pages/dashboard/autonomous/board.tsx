import React, { useEffect, useState } from 'react';

export default function BoardDashboard() {
  const [boardMembers, setBoardMembers] = useState<any[]>([]);
  const [decisions, setDecisions] = useState<any[]>([]);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    const fetchData = async () => {
      try {
        const [membersRes, decisionsRes] = await Promise.all([
          fetch('/api/autonomous/board/members'),
          fetch('/api/autonomous/board/decisions?limit=50'),
        ]);

        const membersData = await membersRes.json();
        const decisionsData = await decisionsRes.json();

        setBoardMembers(membersData);
        setDecisions(decisionsData);
      } catch (error) {
        console.error('Error fetching board data:', error);
      } finally {
        setLoading(false);
      }
    };

    fetchData();
    const interval = setInterval(fetchData, 10000); // Refresh every 10 seconds
    return () => clearInterval(interval);
  }, []);

  const handleOverride = async (decisionId: string) => {
    try {
      await fetch('/api/autonomous/board/override', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ decisionId }),
      });
      // Refresh decisions
      const response = await fetch('/api/autonomous/board/decisions?limit=50');
      const data = await response.json();
      setDecisions(data);
    } catch (error) {
      console.error('Error overriding decision:', error);
    }
  };

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800 p-8">
      <div className="max-w-7xl mx-auto">
        <h1 className="text-4xl font-bold text-white mb-8">🤖 AI Board Room</h1>

        {/* Board Members */}
        <div className="mb-8">
          <h2 className="text-2xl font-semibold text-white mb-4">Board Members ({boardMembers.length})</h2>
          <div className="grid grid-cols-2 md:grid-cols-5 lg:grid-cols-7 gap-4">
            {boardMembers.map((member) => (
              <div key={member.id} className="bg-slate-800 rounded-lg p-3 text-center border border-slate-700">
                <p className="text-xs uppercase text-gray-400 mb-1">{member.role}</p>
                <p className="text-white font-semibold text-sm mb-2">{member.id.replace('board-', 'M')}</p>
                <div className="bg-slate-700 rounded px-2 py-1">
                  <p className="text-xs text-blue-400 font-semibold">{Math.round(member.decisionAccuracy * 100)}%</p>
                  <p className="text-xs text-gray-400">Accuracy</p>
                </div>
              </div>
            ))}
          </div>
        </div>

        {/* Decision Log */}
        <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700">
          <h2 className="text-2xl font-semibold text-white mb-4">Recent Decisions</h2>
          <div className="space-y-3 max-h-96 overflow-y-auto">
            {decisions.map((decision) => (
              <div key={decision.id} className="bg-slate-700 p-4 rounded-lg flex justify-between items-start">
                <div className="flex-1">
                  <div className="flex items-center gap-2 mb-2">
                    <span className="inline-block px-2 py-1 bg-blue-600 text-white text-xs rounded font-semibold">
                      {decision.type.toUpperCase()}
                    </span>
                    <span className="text-gray-400 text-sm">{new Date(decision.timestamp).toLocaleString()}</span>
                  </div>
                  <p className="text-white mb-1">{decision.reasoning}</p>
                  <div className="flex gap-2 text-sm">
                    <span className="text-gray-400">Impact: <span className="text-green-400">{decision.impact > 0 ? '+' : ''}{(decision.impact * 100).toFixed(1)}%</span></span>
                    <span className="text-gray-400">By: {decision.boardMemberId}</span>
                  </div>
                </div>
                {decision.status === 'pending' && (
                  <button
                    onClick={() => handleOverride(decision.id)}
                    className="ml-4 px-3 py-1 bg-red-600 hover:bg-red-700 text-white text-sm rounded font-semibold transition"
                  >
                    Veto
                  </button>
                )}
                <span className={`ml-2 text-xs font-semibold ${
                  decision.status === 'executed' ? 'text-green-400' : 'text-yellow-400'
                }`}>
                  {decision.status.toUpperCase()}
                </span>
              </div>
            ))}
          </div>
        </div>

        {/* Metrics */}
        <div className="mt-8 grid grid-cols-1 md:grid-cols-3 gap-4">
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Avg Decision Impact</p>
            <p className="text-white text-3xl font-bold">+12.3%</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Board Accuracy</p>
            <p className="text-white text-3xl font-bold">87.5%</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Decisions This Month</p>
            <p className="text-white text-3xl font-bold">{decisions.length}</p>
          </div>
        </div>
      </div>
    </div>
  );
}
