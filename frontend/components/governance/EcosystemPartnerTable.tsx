import React, { useEffect, useState } from 'react';
import { useGovernanceAPI, Partner } from '@/hooks/governance/useGovernanceAPI';

interface Props {
  tenantId: string;
}

export const EcosystemPartnerTable: React.FC<Props> = ({ tenantId }) => {
  const { fetchEcosystemPartners, loading } = useGovernanceAPI();
  const [partners, setPartners] = useState<Partner[]>([]);
  const [sortBy, setSortBy] = useState<'score' | 'name' | 'status'>('score');

  useEffect(() => {
    const load = async () => {
      const data = await fetchEcosystemPartners(tenantId);
      setPartners(data);
    };
    load();
    const interval = setInterval(load, 45000); // 45s polling
    return () => clearInterval(interval);
  }, [tenantId, fetchEcosystemPartners]);

  const sorted = [...partners].sort((a, b) => {
    if (sortBy === 'score') return b.compliance_score - a.compliance_score;
    if (sortBy === 'name') return a.name.localeCompare(b.name);
    return a.status.localeCompare(b.status);
  });

  const getStatusBadgeColor = (status: string, blocked: boolean) => {
    if (blocked) return 'bg-red-100 dark:bg-red-900/40 text-red-800 dark:text-red-300';
    if (status === 'compliant')
      return 'bg-green-100 dark:bg-green-900/40 text-green-800 dark:text-green-300';
    if (status === 'at_risk')
      return 'bg-yellow-100 dark:bg-yellow-900/40 text-yellow-800 dark:text-yellow-300';
    return 'bg-red-100 dark:bg-red-900/40 text-red-800 dark:text-red-300';
  };

  return (
    <div className="rounded-lg border border-gray-200 dark:border-gray-700 p-6 bg-white dark:bg-gray-900">
      <div className="flex items-center justify-between mb-4">
        <h3 className="text-sm font-semibold text-gray-600 dark:text-gray-300">
          Ecosystem Partners ({partners.length})
        </h3>
        <select
          value={sortBy}
          onChange={(e) => setSortBy(e.target.value as any)}
          className="text-xs px-2 py-1 rounded border border-gray-300 dark:border-gray-600 bg-white dark:bg-gray-800 text-gray-900 dark:text-gray-100"
        >
          <option value="score">Sort by Score</option>
          <option value="name">Sort by Name</option>
          <option value="status">Sort by Status</option>
        </select>
      </div>

      {loading && !partners.length ? (
        <div className="p-4 animate-pulse">Loading...</div>
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead>
              <tr className="border-b border-gray-200 dark:border-gray-700">
                <th className="text-left py-2 px-3 font-medium text-gray-600 dark:text-gray-300">
                  Partner
                </th>
                <th className="text-left py-2 px-3 font-medium text-gray-600 dark:text-gray-300">
                  Industry
                </th>
                <th className="text-left py-2 px-3 font-medium text-gray-600 dark:text-gray-300">
                  Country
                </th>
                <th className="text-right py-2 px-3 font-medium text-gray-600 dark:text-gray-300">
                  Score
                </th>
                <th className="text-left py-2 px-3 font-medium text-gray-600 dark:text-gray-300">
                  Status
                </th>
              </tr>
            </thead>
            <tbody>
              {sorted.map((partner) => (
                <tr key={partner.id} className="border-b border-gray-100 dark:border-gray-800">
                  <td className="py-3 px-3">
                    <span className="font-medium text-gray-900 dark:text-gray-100">
                      {partner.name}
                    </span>
                  </td>
                  <td className="py-3 px-3 text-gray-600 dark:text-gray-400">{partner.industry}</td>
                  <td className="py-3 px-3 text-gray-600 dark:text-gray-400">{partner.country}</td>
                  <td className="py-3 px-3 text-right">
                    <span
                      className={`font-semibold ${
                        partner.compliance_score >= 80
                          ? 'text-green-600 dark:text-green-400'
                          : partner.compliance_score >= 60
                            ? 'text-yellow-600 dark:text-yellow-400'
                            : 'text-red-600 dark:text-red-400'
                      }`}
                    >
                      {partner.compliance_score}
                    </span>
                  </td>
                  <td className="py-3 px-3">
                    <span
                      className={`inline-block px-2 py-1 rounded text-xs font-medium ${getStatusBadgeColor(
                        partner.status,
                        partner.blocked
                      )}`}
                    >
                      {partner.blocked ? 'BLOCKED' : partner.status.replace('_', ' ')}
                    </span>
                  </td>
                </tr>
              ))}
              {!sorted.length && (
                <tr>
                  <td colSpan={5} className="py-8 text-center text-gray-500 dark:text-gray-400">
                    No partners connected yet
                  </td>
                </tr>
              )}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
};
