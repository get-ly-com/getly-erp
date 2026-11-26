import React, { useEffect, useState } from 'react';
import { useGovernanceAPI, InsurancePolicy } from '@/hooks/governance/useGovernanceAPI';

interface Props {
  tenantId: string;
}

export const InsurancePolicyStatus: React.FC<Props> = ({ tenantId }) => {
  const { fetchInsurancePolicy, loading } = useGovernanceAPI();
  const [policy, setPolicy] = useState<InsurancePolicy | null>(null);

  useEffect(() => {
    const load = async () => {
      const data = await fetchInsurancePolicy(tenantId);
      setPolicy(data);
    };
    load();
    const interval = setInterval(load, 30000); // 30s polling
    return () => clearInterval(interval);
  }, [tenantId, fetchInsurancePolicy]);

  if (loading && !policy) return <div className="p-4 animate-pulse">Loading...</div>;
  if (!policy)
    return (
      <div className="rounded-lg border border-gray-200 dark:border-gray-700 p-6 bg-white dark:bg-gray-900 text-center text-gray-500 dark:text-gray-400">
        No active insurance policy
      </div>
    );

  const tierColors = {
    'Passive': 'from-blue-500 to-blue-600',
    'Active': 'from-purple-500 to-purple-600',
    'Enterprise': 'from-green-500 to-emerald-600'
  };

  const tier = policy.tier as keyof typeof tierColors;

  return (
    <div className={`rounded-lg border border-gray-200 dark:border-gray-700 p-6 bg-gradient-to-r ${tierColors[tier] || 'from-blue-500 to-blue-600'} text-white`}>
      <div className="flex items-start justify-between mb-4">
        <div>
          <h3 className="text-sm font-semibold opacity-90">Insurance Policy</h3>
          <p className="text-2xl font-bold mt-1">{policy.tier}</p>
        </div>
        <span
          className={`px-3 py-1 rounded-full text-xs font-semibold ${
            policy.status === 'active'
              ? 'bg-white/20 text-white'
              : 'bg-yellow-400/20 text-yellow-100'
          }`}
        >
          {policy.status.toUpperCase()}
        </span>
      </div>

      <div className="grid grid-cols-2 gap-4 mb-4">
        <div className="bg-white/10 rounded p-3">
          <p className="text-xs opacity-75">Monthly Base</p>
          <p className="text-xl font-bold">${(policy.monthly_base / 1000).toFixed(1)}K</p>
        </div>
        <div className="bg-white/10 rounded p-3">
          <p className="text-xs opacity-75">Coverage</p>
          <p className="text-xl font-bold">${(policy.coverage_amount / 1000000).toFixed(1)}M</p>
        </div>
        <div className="bg-white/10 rounded p-3">
          <p className="text-xs opacity-75">This Month Revenue</p>
          <p className="text-xl font-bold">${(policy.revenue_this_month / 1000).toFixed(1)}K</p>
        </div>
        <div className="bg-white/10 rounded p-3">
          <p className="text-xs opacity-75">Penalties Prevented</p>
          <p className="text-xl font-bold">${(policy.penalties_prevented / 1000).toFixed(0)}K</p>
        </div>
      </div>

      <div className="bg-white/10 rounded p-3">
        <p className="text-xs opacity-75 mb-2">Revenue Accrual This Period</p>
        <div className="bg-white/10 rounded-full h-2 overflow-hidden">
          <div
            className="bg-white/40 h-full transition-all duration-500"
            style={{
              width: `${Math.min((policy.revenue_this_month / policy.monthly_base) * 100, 100)}%`,
            }}
          />
        </div>
      </div>
    </div>
  );
};
