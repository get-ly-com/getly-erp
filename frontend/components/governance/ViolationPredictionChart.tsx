import React, { useEffect, useState } from 'react';
import { useGovernanceAPI, ViolationPrediction } from '@/hooks/governance/useGovernanceAPI';

interface Props {
  tenantId: string;
}

export const ViolationPredictionChart: React.FC<Props> = ({ tenantId }) => {
  const { predictViolations, loading } = useGovernanceAPI();
  const [predictions, setPredictions] = useState<ViolationPrediction[]>([]);

  useEffect(() => {
    const load = async () => {
      const data = await predictViolations(tenantId);
      setPredictions(data);
    };
    load();
    const interval = setInterval(load, 60000); // 60s polling
    return () => clearInterval(interval);
  }, [tenantId, predictViolations]);

  if (loading && !predictions.length) return <div className="p-4 animate-pulse">Loading...</div>;

  const critical = predictions.filter((p) => p.severity === 'critical').length;
  const high = predictions.filter((p) => p.severity === 'high').length;
  const medium = predictions.filter((p) => p.severity === 'medium').length;
  const low = predictions.filter((p) => p.severity === 'low').length;

  const sortedByDate = [...predictions].sort(
    (a, b) => new Date(a.predicted_date).getTime() - new Date(b.predicted_date).getTime()
  );

  return (
    <div className="rounded-lg border border-gray-200 dark:border-gray-700 p-6 bg-white dark:bg-gray-900">
      <h3 className="text-sm font-semibold text-gray-600 dark:text-gray-300 mb-4">
        90-Day Violation Forecast
      </h3>

      <div className="grid grid-cols-4 gap-4 mb-6">
        <div className="bg-red-50 dark:bg-red-900/20 rounded p-3">
          <div className="text-2xl font-bold text-red-600 dark:text-red-400">{critical}</div>
          <div className="text-xs text-red-600 dark:text-red-300">Critical</div>
        </div>
        <div className="bg-orange-50 dark:bg-orange-900/20 rounded p-3">
          <div className="text-2xl font-bold text-orange-600 dark:text-orange-400">{high}</div>
          <div className="text-xs text-orange-600 dark:text-orange-300">High</div>
        </div>
        <div className="bg-yellow-50 dark:bg-yellow-900/20 rounded p-3">
          <div className="text-2xl font-bold text-yellow-600 dark:text-yellow-400">{medium}</div>
          <div className="text-xs text-yellow-600 dark:text-yellow-300">Medium</div>
        </div>
        <div className="bg-blue-50 dark:bg-blue-900/20 rounded p-3">
          <div className="text-2xl font-bold text-blue-600 dark:text-blue-400">{low}</div>
          <div className="text-xs text-blue-600 dark:text-blue-300">Low</div>
        </div>
      </div>

      <div className="space-y-3 max-h-80 overflow-y-auto">
        {sortedByDate.map((pred, i) => (
          <div
            key={pred.id}
            className="flex items-start p-3 bg-gray-50 dark:bg-gray-800 rounded border border-gray-200 dark:border-gray-700"
          >
            <div
              className={`mt-1 w-2 h-2 rounded-full flex-shrink-0 ${
                pred.severity === 'critical'
                  ? 'bg-red-600'
                  : pred.severity === 'high'
                    ? 'bg-orange-600'
                    : pred.severity === 'medium'
                      ? 'bg-yellow-600'
                      : 'bg-blue-600'
              }`}
            />
            <div className="ml-3 flex-1 min-w-0">
              <p className="text-sm font-medium text-gray-900 dark:text-gray-100 truncate">
                {pred.regulation}
              </p>
              <p className="text-xs text-gray-600 dark:text-gray-400 mt-1 line-clamp-2">
                {pred.prevention_action}
              </p>
              <div className="flex items-center justify-between mt-2">
                <span className="text-xs text-gray-500 dark:text-gray-400">
                  {new Date(pred.predicted_date).toLocaleDateString()}
                </span>
                <span className="text-xs bg-blue-100 dark:bg-blue-900/40 text-blue-800 dark:text-blue-300 rounded px-2 py-1">
                  {Math.round(pred.confidence * 100)}% confidence
                </span>
              </div>
            </div>
          </div>
        ))}
        {!predictions.length && (
          <div className="text-center py-8 text-gray-500 dark:text-gray-400">
            No violations predicted in next 90 days ✓
          </div>
        )}
      </div>
    </div>
  );
};
