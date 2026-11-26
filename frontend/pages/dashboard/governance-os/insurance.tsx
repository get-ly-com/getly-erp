import React from 'react';
import { useSession } from 'next-auth/react';
import Link from 'next/link';
import { InsurancePolicyStatus } from '@/components/governance/InsurancePolicyStatus';
import { RevenueMetrics } from '@/components/governance/RevenueMetrics';

export default function InsurancePage() {
  const { data: session, status } = useSession();
  const tenantId = session?.user?.tenant_id || '';

  if (status === 'loading') return <div className="p-8 animate-pulse">Loading...</div>;

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-amber-900 to-slate-900">
      <div className="max-w-7xl mx-auto p-6">
        <Link
          href="/dashboard/governance-os"
          className="text-white/70 hover:text-white mb-6 inline-flex items-center gap-2"
        >
          ← Back to Governance OS
        </Link>

        <div className="mb-8">
          <h1 className="text-3xl font-bold text-white mb-2">Phase 4: Insurance & Outcome Pricing</h1>
          <p className="text-amber-200">
            Charge on outcomes, not seats. Insurance-backed compliance. Revenue scales with success.
          </p>
        </div>

        <div className="space-y-6">
          <InsurancePolicyStatus tenantId={tenantId} />
          <RevenueMetrics tenantId={tenantId} />
        </div>

        <div className="mt-6 p-6 bg-white/5 border border-white/10 rounded-lg backdrop-blur">
          <h3 className="font-bold text-white mb-4">💰 Pricing Tiers</h3>
          <div className="grid grid-cols-1 md:grid-cols-3 gap-4 text-sm">
            <div className="p-4 border border-blue-500/50 bg-blue-500/10 rounded">
              <p className="font-semibold text-white mb-2">Tier 1: Passive</p>
              <p className="text-white/80 mb-3">$5K/month + $100 per violation prevented</p>
              <ul className="text-white/60 space-y-1 text-xs">
                <li>✓ Basic compliance</li>
                <li>✓ Violation alerts</li>
              </ul>
            </div>
            <div className="p-4 border border-purple-500/50 bg-purple-500/10 rounded">
              <p className="font-semibold text-white mb-2">Tier 2: Active</p>
              <p className="text-white/80 mb-3">$20K/month + 20% audit savings</p>
              <ul className="text-white/60 space-y-1 text-xs">
                <li>✓ Ecosystem governance</li>
                <li>✓ AI insights</li>
              </ul>
            </div>
            <div className="p-4 border border-green-500/50 bg-green-500/10 rounded">
              <p className="font-semibold text-white mb-2">Tier 3: Enterprise</p>
              <p className="text-white/80 mb-3">15% fines prevented + white-label</p>
              <ul className="text-white/60 space-y-1 text-xs">
                <li>✓ Full ecosystem</li>
                <li>✓ Insurance coverage</li>
              </ul>
            </div>
          </div>
        </div>
      </div>
    </div>
  );
}
