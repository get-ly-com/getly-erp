import React, { useEffect, useState } from 'react';
import { useGovernanceAPI, RevenueMetric } from '@/hooks/governance/useGovernanceAPI';

interface Props {
  tenantId: string;
}

export const RevenueMetrics: React.FC<Props> = ({ tenantId }) => {
  const { fetchRevenueMetrics, loading } = useGovernanceAPI();
  const [metrics, setMetrics] = useState<RevenueMetric | null>(null);

  useEffect(() => {
    const load = async () => {
      const data = await fetchRevenueMetrics(tenantId);
      setMetrics(data);
    };
    load();
    const interval = setInterval(load, 30000); // 30s polling
    return () => clearInterval(interval);
  }, [tenantId, fetchRevenueMetrics]);

  if (loading && !metrics) return <div className="p-4 animate-pulse">Loading...</div>;
  if (!metrics)
    return (
      <div className="rounded-lg border border-gray-200 dark:border-gray-700 p-6 bg-white dark:bg-gray-900 text-center text-gray-500 dark:text-gray-400">
        No revenue data available
      </div>
    );

  const metricBoxes = [
    {
      label: 'Violations Prevented',
      value: metrics.violations_prevented,
      format: 'number',
      color: 'green',
    },
    {
      label: 'Audit Savings',
      value: metrics.audit_savings,
      format: 'currency',
      color: 'blue',
    },
    {
      label: 'Penalties Avoided',
      value: metrics.penalties_avoided,
      format: 'currency',
      color: 'purple',
    },
    {
      label: 'Total Revenue',
      value: metrics.total_revenue,
      format: 'currency',
      color: 'green',
    },
  ];

  const getColorClasses = (color: string) => {
    const colors: Record<string, { bg: string; text: string; border: string }> = {
      green: {
        bg: 'bg-green-50 dark:bg-green-900/20',
        text: 'text-green-700 dark:text-green-300',
        border: 'border-green-200 dark:border-green-800',
      },
      blue: {
        bg: 'bg-blue-50 dark:bg-blue-900/20',
        text: 'text-blue-700 dark:text-blue-300',
        border: 'border-blue-200 dark:border-blue-800',
      },
      purple: {
        bg: 'bg-purple-50 dark:bg-purple-900/20',
        text: 'text-purple-700 dark:text-purple-300',
        border: 'border-purple-200 dark:border-purple-800',
      },
    };
    return colors[color] || colors.blue;
  };

  return (
    <div className="rounded-lg border border-gray-200 dark:border-gray-700 p-6 bg-white dark:bg-gray-900">
      <h3 className="text-sm font-semibold text-gray-600 dark:text-gray-300 mb-4">
        Revenue Metrics ({metrics.period})
      </h3>

      <div className="grid grid-cols-2 md:grid-cols-4 gap-4">
        {metricBoxes.map((metric) => {
          const colors = getColorClasses(metric.color);
          const displayValue =
            metric.format === 'currency'
              ? `$${(metric.value / 1000).toFixed(1)}K`
              : metric.value.toLocaleString();

          return (
            <div
              key={metric.label}
              className={`rounded border ${colors.bg} ${colors.border} p-4 border-l-4 ${colors.border}`}
            >
              <p className={`text-xs font-medium ${colors.text} mb-1`}>{metric.label}</p>
              <p className="text-2xl font-bold text-gray-900 dark:text-gray-100">
                {displayValue}
              </p>
            </div>
          );
        })}
      </div>

      <div className="mt-6 pt-6 border-t border-gray-200 dark:border-gray-700">
        <div className="flex items-center justify-between">
          <span className="text-sm text-gray-600 dark:text-gray-300">
            Outcome-Based Revenue Impact
          </span>
          <span className="text-2xl font-bold text-green-600 dark:text-green-400">
            ${(metrics.total_revenue / 1000).toFixed(1)}K
          </span>
        </div>
        <p className="text-xs text-gray-500 dark:text-gray-400 mt-2">
          Revenue accrued from violations prevented, audit savings, and penalties avoided this period.
        </p>
      </div>
    </div>
  );
};
