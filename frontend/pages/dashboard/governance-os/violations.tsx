import React, { useEffect, useState } from 'react';
import { useSession } from 'next-auth/react';
import Link from 'next/link';
import { useGovernanceAPI } from '@/hooks/governance/useGovernanceAPI';
import { ViolationPredictionChart } from '@/components/governance/ViolationPredictionChart';

export default function ViolationsPage() {
  const { data: session, status } = useSession();
  const { predictViolations, loading } = useGovernanceAPI();
  const [predictions, setPredictions] = useState<any[]>([]);

  const tenantId = session?.user?.tenant_id || '';

  useEffect(() => {
    if (tenantId) {
      predictViolations(tenantId).then(setPredictions);
    }
  }, [tenantId, predictViolations]);

  if (status === 'loading') return <div className="p-8 animate-pulse">Loading...</div>;

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-blue-900 to-slate-900">
      <div className="max-w-7xl mx-auto p-6">
        <Link
          href="/dashboard/governance-os"
          className="text-white/70 hover:text-white mb-6 inline-flex items-center gap-2"
        >
          ← Back to Governance OS
        </Link>

        <div className="mb-8">
          <h1 className="text-3xl font-bold text-white mb-2">Phase 1: Predictive & Self-Enforcing</h1>
          <p className="text-blue-200">
            Violations predicted 90 days ahead. Compliance rules auto-compile. Zero manual updates.
          </p>
        </div>

        <div className="grid grid-cols-1 lg:grid-cols-3 gap-6 mb-6">
          <div className="lg:col-span-2">
            <ViolationPredictionChart tenantId={tenantId} />
          </div>
          <div className="bg-white/5 border border-white/10 rounded-lg p-6 backdrop-blur">
            <h3 className="font-bold text-white mb-3">🎯 Key Features</h3>
            <ul className="text-sm text-white/80 space-y-2">
              <li>✓ 90-day violation forecasting</li>
              <li>✓ Auto-compile regulations to code</li>
              <li>✓ Real-time compliance scoring</li>
              <li>✓ Cryptographic evidence tokens</li>
              <li>✓ Self-enforcing compliance code</li>
            </ul>
          </div>
        </div>

        <div className="bg-white/5 border border-white/10 rounded-lg p-6 backdrop-blur">
          <h3 className="font-bold text-white mb-4">Recent Violations Predicted</h3>
          {loading ? (
            <div className="animate-pulse">Loading...</div>
          ) : predictions.length ? (
            <div className="space-y-3 max-h-96 overflow-y-auto">
              {predictions.slice(0, 10).map((p) => (
                <div
                  key={p.id}
                  className="p-3 bg-white/5 border border-white/10 rounded flex justify-between items-start"
                >
                  <div className="flex-1">
                    <p className="text-white font-medium text-sm">{p.regulation}</p>
                    <p className="text-white/60 text-xs mt-1">{p.prevention_action}</p>
                  </div>
                  <span className="text-xs bg-blue-500/20 text-blue-200 px-2 py-1 rounded">
                    {Math.round(p.confidence * 100)}%
                  </span>
                </div>
              ))}
            </div>
          ) : (
            <p className="text-white/60">No violations predicted ✓</p>
          )}
        </div>
      </div>
    </div>
  );
}
