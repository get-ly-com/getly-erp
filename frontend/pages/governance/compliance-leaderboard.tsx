import { useState, useEffect } from 'react';
import { useAuth } from '@/lib/auth-context';

interface LeaderboardEntry {
  rank: number;
  partner_name: string;
  partner_id: string;
  compliance_score: number;
  percentile_in_industry: number;
  violations_90days: number;
  governance_tier: string;
}

interface IndustryBenchmark {
  avg_compliance_score: number;
  median_compliance_score: number;
  percentile_90_score: number;
  percentile_50_score: number;
  percentile_10_score: number;
}

export default function ComplianceLeaderboardPage() {
  const { tenantId } = useAuth();
  const [leaderboard, setLeaderboard] = useState<LeaderboardEntry[]>([]);
  const [benchmarks, setBenchmarks] = useState<IndustryBenchmark | null>(null);
  const [industryFilter, setIndustryFilter] = useState('');
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    loadLeaderboard();
  }, [tenantId, industryFilter]);

  const loadLeaderboard = async () => {
    try {
      setLoading(true);
      const params = new URLSearchParams({ tenantId });
      if (industryFilter) params.append('industryCode', industryFilter);

      const response = await fetch(`/api/governance/phase2-leaderboard?${params}`);
      const data = await response.json();
      setLeaderboard(data.leaderboard || []);
      setBenchmarks(data.benchmarks);
    } catch (error) {
      console.error('Failed to load leaderboard', error);
    } finally {
      setLoading(false);
    }
  };

  const getMedalEmoji = (rank: number) => {
    if (rank === 1) return '🥇';
    if (rank === 2) return '🥈';
    if (rank === 3) return '🥉';
    return '';
  };

  return (
    <div className="p-8 max-w-6xl mx-auto">
      <h1 className="text-4xl font-bold mb-2">Compliance Leaderboard</h1>
      <p className="text-gray-600 mb-6">Real-time ecosystem compliance rankings</p>

      {/* Industry Benchmark Cards */}
      {benchmarks && (
        <div className="grid grid-cols-5 gap-4 mb-8">
          <div className="bg-green-50 p-4 rounded-lg border border-green-200">
            <div className="text-sm text-gray-600">Average Score</div>
            <div className="text-3xl font-bold text-green-600">
              {benchmarks.avg_compliance_score?.toFixed(1)}%
            </div>
          </div>
          <div className="bg-blue-50 p-4 rounded-lg border border-blue-200">
            <div className="text-sm text-gray-600">Median Score</div>
            <div className="text-3xl font-bold text-blue-600">
              {benchmarks.median_compliance_score?.toFixed(1)}%
            </div>
          </div>
          <div className="bg-purple-50 p-4 rounded-lg border border-purple-200">
            <div className="text-sm text-gray-600">Top 10% (90th)</div>
            <div className="text-3xl font-bold text-purple-600">
              {benchmarks.percentile_90_score?.toFixed(1)}%
            </div>
          </div>
          <div className="bg-yellow-50 p-4 rounded-lg border border-yellow-200">
            <div className="text-sm text-gray-600">50th Percentile</div>
            <div className="text-3xl font-bold text-yellow-600">
              {benchmarks.percentile_50_score?.toFixed(1)}%
            </div>
          </div>
          <div className="bg-red-50 p-4 rounded-lg border border-red-200">
            <div className="text-sm text-gray-600">Bottom 10% (10th)</div>
            <div className="text-3xl font-bold text-red-600">
              {benchmarks.percentile_10_score?.toFixed(1)}%
            </div>
          </div>
        </div>
      )}

      {/* Filter */}
      <div className="mb-6">
        <input
          type="text"
          placeholder="Filter by industry code..."
          value={industryFilter}
          onChange={(e) => setIndustryFilter(e.target.value)}
          className="px-4 py-2 border rounded-lg"
        />
      </div>

      {/* Leaderboard Table */}
      {loading ? (
        <div className="text-center py-8">Loading leaderboard...</div>
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full border-collapse bg-white shadow rounded-lg">
            <thead>
              <tr className="bg-gradient-to-r from-blue-600 to-purple-600 text-white">
                <th className="px-4 py-3 text-left">Rank</th>
                <th className="px-4 py-3 text-left">Partner Name</th>
                <th className="px-4 py-3 text-center">Compliance Score</th>
                <th className="px-4 py-3 text-center">Percentile</th>
                <th className="px-4 py-3 text-center">Violations (90d)</th>
                <th className="px-4 py-3 text-center">Tier</th>
                <th className="px-4 py-3 text-center">Trend</th>
              </tr>
            </thead>
            <tbody>
              {leaderboard.map((entry) => (
                <tr
                  key={entry.partner_id}
                  className={`border-b hover:bg-gray-50 ${
                    entry.rank <= 3 ? 'bg-yellow-50' : ''
                  }`}
                >
                  <td className="px-4 py-3 font-bold text-lg">
                    {getMedalEmoji(entry.rank)} #{entry.rank}
                  </td>
                  <td className="px-4 py-3 font-medium">{entry.partner_name}</td>
                  <td className="px-4 py-3 text-center">
                    <div className="flex items-center justify-center">
                      <div className="relative w-12 h-12 mr-2">
                        <svg className="w-12 h-12 transform -rotate-90">
                          <circle
                            cx="24"
                            cy="24"
                            r="20"
                            stroke="#e5e7eb"
                            strokeWidth="4"
                            fill="none"
                          />
                          <circle
                            cx="24"
                            cy="24"
                            r="20"
                            stroke={
                              entry.compliance_score >= 90
                                ? '#10b981'
                                : entry.compliance_score >= 75
                                ? '#3b82f6'
                                : entry.compliance_score >= 60
                                ? '#f59e0b'
                                : '#ef4444'
                            }
                            strokeWidth="4"
                            fill="none"
                            strokeDasharray={`${
                              (entry.compliance_score / 100) * 125.6
                            } 125.6`}
                          />
                        </svg>
                        <span className="absolute inset-0 flex items-center justify-center font-bold text-sm">
                          {entry.compliance_score?.toFixed(0)}%
                        </span>
                      </div>
                    </div>
                  </td>
                  <td className="px-4 py-3 text-center">
                    <span
                      className={`px-3 py-1 rounded-full font-semibold ${
                        entry.percentile_in_industry >= 75
                          ? 'bg-green-100 text-green-800'
                          : entry.percentile_in_industry >= 50
                          ? 'bg-blue-100 text-blue-800'
                          : 'bg-red-100 text-red-800'
                      }`}
                    >
                      {entry.percentile_in_industry?.toFixed(0)}%ile
                    </span>
                  </td>
                  <td className="px-4 py-3 text-center">
                    <span className={entry.violations_90days > 0 ? 'text-red-600 font-bold' : ''}>
                      {entry.violations_90days}
                    </span>
                  </td>
                  <td className="px-4 py-3 text-center capitalize">
                    <span className="px-2 py-1 bg-blue-100 text-blue-800 rounded">
                      {entry.governance_tier}
                    </span>
                  </td>
                  <td className="px-4 py-3 text-center">📈</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
