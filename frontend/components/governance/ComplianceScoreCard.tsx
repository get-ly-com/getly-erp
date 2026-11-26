import React, { useEffect, useState } from 'react';
import { useGovernanceAPI, ComplianceScore } from '@/hooks/governance/useGovernanceAPI';

interface Props {
  tenantId: string;
  refresh?: boolean;
}

export const ComplianceScoreCard: React.FC<Props> = ({ tenantId, refresh }) => {
  const { fetchComplianceScore, loading } = useGovernanceAPI();
  const [score, setScore] = useState<ComplianceScore | null>(null);

  useEffect(() => {
    const load = async () => {
      const data = await fetchComplianceScore(tenantId);
      setScore(data);
    };
    load();

    if (refresh) {
      const interval = setInterval(load, 30000); // 30s polling
      return () => clearInterval(interval);
    }
  }, [tenantId, refresh, fetchComplianceScore]);

  if (loading && !score) return <div className="p-4 animate-pulse">Loading...</div>;
  if (!score)
    return (
      <div className="p-4 text-red-600 dark:text-red-400">Failed to load compliance score</div>
    );

  const getScoreColor = (s: number) => {
    if (s >= 90) return 'text-green-600 dark:text-green-400';
    if (s >= 75) return 'text-yellow-600 dark:text-yellow-400';
    return 'text-red-600 dark:text-red-400';
  };

  return (
    <div className="rounded-lg border border-gray-200 dark:border-gray-700 p-6 bg-white dark:bg-gray-900">
      <h3 className="text-sm font-semibold text-gray-600 dark:text-gray-300 mb-4">
        Compliance Score
      </h3>
      <div className="flex items-center justify-between">
        <div className="flex-1">
          <div className={`text-5xl font-bold ${getScoreColor(score.score)}`}>
            {score.score}
          </div>
          <p className="text-xs text-gray-500 dark:text-gray-400 mt-2">
            Updated: {new Date(score.last_updated).toLocaleString()}
          </p>
        </div>
        <div className="ml-6 space-y-2 text-right">
          <div className="text-sm">
            <span className="text-gray-600 dark:text-gray-300">Violations: </span>
            <span className="font-semibold text-red-600 dark:text-red-400">{score.violations}</span>
          </div>
          <div className="text-sm">
            <span className="text-gray-600 dark:text-gray-300">90-Day Predicted: </span>
            <span className="font-semibold text-orange-600 dark:text-orange-400">
              {score.predicted_violations_90d}
            </span>
          </div>
          <div className="text-sm">
            <span className="text-gray-600 dark:text-gray-300">Audit Ready: </span>
            <span className="font-semibold text-green-600 dark:text-green-400">
              {score.audit_readiness}%
            </span>
          </div>
        </div>
      </div>
      <div className="mt-4 bg-gradient-to-r from-blue-500 to-green-500 rounded-full h-2 overflow-hidden">
        <div
          className="bg-white dark:bg-gray-900 h-full transition-all duration-500"
          style={{ width: `${100 - score.score}%` }}
        />
      </div>
    </div>
  );
};
