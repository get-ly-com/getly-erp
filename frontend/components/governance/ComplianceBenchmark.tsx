import React, { useState } from 'react';

interface BenchmarkEntry {
  rank: number;
  company: string;
  score: number;
  industry: string;
  trend: 'up' | 'down' | 'stable';
}

interface Props {
  entries: BenchmarkEntry[];
  currentCompanyScore: number;
  loading?: boolean;
}

export const ComplianceBenchmark: React.FC<Props> = ({ entries, currentCompanyScore, loading }) => {
  const [expanded, setExpanded] = useState(false);

  if (loading) return <div className="p-4 animate-pulse">Loading...</div>;

  const displayEntries = expanded ? entries : entries.slice(0, 5);
  const yourRank = entries.findIndex((e) => e.score === currentCompanyScore) + 1 || entries.length + 1;
  const percentile = ((yourRank / entries.length) * 100).toFixed(0);

  return (
    <div className="rounded-lg border border-gray-200 dark:border-gray-700 p-6 bg-white dark:bg-gray-900">
      <div className="mb-4 p-4 bg-gradient-to-r from-purple-100 to-blue-100 dark:from-purple-900/30 dark:to-blue-900/30 rounded">
        <p className="text-xs text-gray-600 dark:text-gray-300 mb-1">Your Position</p>
        <div className="flex items-baseline gap-2">
          <span className="text-3xl font-bold text-purple-600 dark:text-purple-400">#{yourRank}</span>
          <span className="text-sm text-gray-600 dark:text-gray-400">
            ({percentile}th percentile of {entries.length} companies)
          </span>
        </div>
      </div>

      <h3 className="text-sm font-semibold text-gray-600 dark:text-gray-300 mb-3">
        Compliance Leaderboard (Anonymous)
      </h3>

      <div className="space-y-2">
        {displayEntries.map((entry) => (
          <div key={entry.rank} className="flex items-center gap-3 p-3 bg-gray-50 dark:bg-gray-800 rounded">
            <div className="text-2xl font-bold text-gray-400 dark:text-gray-500 w-8 text-center">
              #{entry.rank}
            </div>

            <div className="flex-1 min-w-0">
              <p className="text-sm font-medium text-gray-900 dark:text-gray-100 truncate">
                {entry.company}
              </p>
              <p className="text-xs text-gray-500 dark:text-gray-400">{entry.industry}</p>
            </div>

            <div className="flex items-center gap-2">
              <span
                className={`text-sm font-bold ${
                  entry.score >= 90
                    ? 'text-green-600 dark:text-green-400'
                    : entry.score >= 75
                      ? 'text-yellow-600 dark:text-yellow-400'
                      : 'text-red-600 dark:text-red-400'
                }`}
              >
                {entry.score}
              </span>
              <span
                className={`text-xs ${
                  entry.trend === 'up'
                    ? 'text-green-600'
                    : entry.trend === 'down'
                      ? 'text-red-600'
                      : 'text-gray-600'
                }`}
              >
                {entry.trend === 'up' ? '↑' : entry.trend === 'down' ? '↓' : '→'}
              </span>
            </div>
          </div>
        ))}
      </div>

      {entries.length > 5 && (
        <button
          onClick={() => setExpanded(!expanded)}
          className="mt-4 w-full py-2 text-sm text-blue-600 dark:text-blue-400 hover:text-blue-700 dark:hover:text-blue-300 font-medium"
        >
          {expanded ? 'Show Less' : `Show All ${entries.length} Companies`}
        </button>
      )}
    </div>
  );
};
