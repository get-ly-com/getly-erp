import React, { useEffect, useState } from 'react';
import { useSession } from 'next-auth/react';
import Link from 'next/link';
import { useGovernanceAPI } from '@/hooks/governance/useGovernanceAPI';
import { EcosystemPartnerTable } from '@/components/governance/EcosystemPartnerTable';

export default function EcosystemPage() {
  const { data: session, status } = useSession();
  const tenantId = session?.user?.tenant_id || '';

  if (status === 'loading') return <div className="p-8 animate-pulse">Loading...</div>;

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-purple-900 to-slate-900">
      <div className="max-w-7xl mx-auto p-6">
        <Link
          href="/dashboard/governance-os"
          className="text-white/70 hover:text-white mb-6 inline-flex items-center gap-2"
        >
          ← Back to Governance OS
        </Link>

        <div className="mb-8">
          <h1 className="text-3xl font-bold text-white mb-2">Phase 2: Ecosystem Governance</h1>
          <p className="text-purple-200">
            Supply chain compliance network. Real-time vendor scoring. Auto-block non-compliant partners.
          </p>
        </div>

        <div className="grid grid-cols-1 lg:grid-cols-3 gap-6">
          <div className="lg:col-span-2">
            <EcosystemPartnerTable tenantId={tenantId} />
          </div>
          <div className="bg-white/5 border border-white/10 rounded-lg p-6 backdrop-blur">
            <h3 className="font-bold text-white mb-3">🌐 Network Features</h3>
            <ul className="text-sm text-white/80 space-y-2">
              <li>✓ Real-time vendor scoring</li>
              <li>✓ Anonymous compliance leaderboard</li>
              <li>✓ Cryptographic token verification</li>
              <li>✓ Auto-block non-compliant partners</li>
              <li>✓ Supply chain governance</li>
              <li>✓ Instant certification sharing</li>
            </ul>
          </div>
        </div>

        <div className="mt-6 p-6 bg-white/5 border border-white/10 rounded-lg backdrop-blur">
          <h3 className="font-bold text-white mb-4">How It Works</h3>
          <div className="grid grid-cols-1 md:grid-cols-3 gap-4 text-sm text-white/80">
            <div>
              <p className="font-semibold text-white mb-2">1. Onboard Partners</p>
              <p>Add suppliers, vendors, and partners to your governance network.</p>
            </div>
            <div>
              <p className="font-semibold text-white mb-2">2. Real-Time Scoring</p>
              <p>Monitor their compliance score 24/7 across 189 countries.</p>
            </div>
            <div>
              <p className="font-semibold text-white mb-2">3. Auto-Enforcement</p>
              <p>Block non-compliant partners from transactions automatically.</p>
            </div>
          </div>
        </div>
      </div>
    </div>
  );
}
