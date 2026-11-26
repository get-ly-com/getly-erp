import React from 'react';

interface Insight {
  id: string;
  industry: string;
  country: string;
  prediction: string;
  timeframe: string;
  confidence: number;
  recommendation: string;
}

interface Props {
  insights: Insight[];
  loading?: boolean;
}

export const AIInsightCard: React.FC<Props> = ({ insights, loading }) => {
  if (loading) return <div className="p-4 animate-pulse">Loading...</div>;

  return (
    <div className="rounded-lg border border-gray-200 dark:border-gray-700 p-6 bg-white dark:bg-gray-900">
      <h3 className="text-sm font-semibold text-gray-600 dark:text-gray-300 mb-4">
        🤖 AI Co-Pilot Insights
      </h3>

      <div className="space-y-3 max-h-96 overflow-y-auto">
        {insights.map((insight) => (
          <div
            key={insight.id}
            className="border border-blue-200 dark:border-blue-800 bg-blue-50 dark:bg-blue-900/20 rounded p-4"
          >
            <div className="flex items-start justify-between mb-2">
              <div>
                <p className="font-medium text-gray-900 dark:text-gray-100 text-sm">
                  {insight.industry} ({insight.country})
                </p>
                <p className="text-xs text-gray-600 dark:text-gray-400 mt-1">{insight.timeframe}</p>
              </div>
              <span className="inline-block px-2 py-1 rounded text-xs font-semibold bg-blue-200 dark:bg-blue-800 text-blue-900 dark:text-blue-100">
                {Math.round(insight.confidence * 100)}%
              </span>
            </div>

            <p className="text-sm text-gray-900 dark:text-gray-100 mb-2">{insight.prediction}</p>

            <div className="bg-white/50 dark:bg-gray-800/50 rounded p-2 mt-2 border-l-2 border-blue-500">
              <p className="text-xs text-gray-700 dark:text-gray-300">
                <span className="font-semibold">Action: </span>
                {insight.recommendation}
              </p>
            </div>
          </div>
        ))}
        {!insights.length && (
          <div className="text-center py-8 text-gray-500 dark:text-gray-400">
            No recent insights from AI co-pilots
          </div>
        )}
      </div>
    </div>
  );
};
