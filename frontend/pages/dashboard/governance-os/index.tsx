import React, { useState } from 'react';
import { useSession } from 'next-auth/react';
import Link from 'next/link';
import { ComplianceScoreCard } from '@/components/governance/ComplianceScoreCard';
import { ViolationPredictionChart } from '@/components/governance/ViolationPredictionChart';
import { InsurancePolicyStatus } from '@/components/governance/InsurancePolicyStatus';

export default function GovernanceOS() {
  const { data: session, status } = useSession();
  const [refreshKey, setRefreshKey] = useState(0);

  if (status === 'loading') return <div className="p-8 animate-pulse">Loading...</div>;
  if (status === 'unauthenticated') return <div className="p-8">Please sign in</div>;

  const tenantId = session?.user?.tenant_id || '';

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-purple-900 to-slate-900">
      {/* Hero Header */}
      <div className="border-b border-purple-500/20 backdrop-blur-sm bg-gradient-to-b from-purple-900/40 to-transparent p-6">
        <div className="max-w-7xl mx-auto">
          <div className="mb-6">
            <div className="inline-block mb-4">
              <span className="px-3 py-1 rounded-full text-xs font-semibold bg-purple-500/20 text-purple-300 border border-purple-500/50">
                GODMODE GOVERNANCE OS
              </span>
            </div>
            <h1 className="text-4xl font-bold text-white mb-2">
              Autonomous Governance & Regulatory Intelligence
            </h1>
            <p className="text-lg text-purple-200">
              Predict violations 90 days ahead. Enforce compliance automatically. Charge on outcomes.
            </p>
          </div>

          <div className="flex gap-3 flex-wrap">
            <button
              onClick={() => setRefreshKey((k) => k + 1)}
              className="px-4 py-2 bg-purple-600 hover:bg-purple-500 text-white rounded-lg text-sm font-semibold transition duration-200 shadow-lg shadow-purple-500/50"
            >
              ⟳ Refresh Data
            </button>
            <Link
              href="/dashboard/governance-os/audit-ready"
              className="px-4 py-2 bg-green-600/80 hover:bg-green-600 text-white rounded-lg text-sm font-semibold transition duration-200"
            >
              📋 Audit Ready
            </Link>
          </div>
        </div>
      </div>

      {/* Main Content */}
      <div className="max-w-7xl mx-auto p-6 space-y-6">
        {/* Row 1: Compliance Score & Violations */}
        <div className="grid grid-cols-1 lg:grid-cols-3 gap-6">
          <div className="lg:col-span-1">
            <ComplianceScoreCard tenantId={tenantId} refresh={true} />
          </div>
          <div className="lg:col-span-2">
            <ViolationPredictionChart tenantId={tenantId} />
          </div>
        </div>

        {/* Row 2: Insurance */}
        <div>
          <InsurancePolicyStatus tenantId={tenantId} />
        </div>

        {/* Phase Navigation Grid */}
        <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-4 gap-4">
          {[
            {
              phase: 'Phase 1',
              title: 'Predictive & Self-Enforcing',
              desc: 'Predict violations 90 days ahead, auto-compile regulations',
              href: '/dashboard/governance-os/violations',
              icon: '⚡',
              color: 'from-blue-600 to-blue-700',
            },
            {
              phase: 'Phase 2',
              title: 'Ecosystem Governance',
              desc: 'Manage vendors, partners, supply chain compliance',
              href: '/dashboard/governance-os/ecosystem',
              icon: '🌐',
              color: 'from-purple-600 to-purple-700',
            },
            {
              phase: 'Phase 3',
              title: 'AI Co-Pilots',
              desc: 'Regulatory intelligence, 90-day forecast',
              href: '/dashboard/governance-os/ai-insights',
              icon: '🤖',
              color: 'from-green-600 to-green-700',
            },
            {
              phase: 'Phase 4',
              title: 'Insurance & Revenue',
              desc: 'Outcome-based pricing, compliance certificates',
              href: '/dashboard/governance-os/insurance',
              icon: '💰',
              color: 'from-amber-600 to-amber-700',
            },
          ].map((card) => (
            <Link
              key={card.href}
              href={card.href}
              className={`group p-6 rounded-xl bg-gradient-to-br ${card.color} border border-white/10 hover:border-white/20 transition-all duration-200 hover:shadow-2xl hover:shadow-purple-500/20 cursor-pointer transform hover:-translate-y-1`}
            >
              <div className="text-3xl mb-3 group-hover:scale-110 transition-transform">{card.icon}</div>
              <p className="text-xs text-white/70 font-semibold mb-1">{card.phase}</p>
              <h3 className="font-bold text-white text-sm mb-2">{card.title}</h3>
              <p className="text-xs text-white/80">{card.desc}</p>
              <div className="mt-3 flex items-center text-xs text-white/90 group-hover:translate-x-1 transition-transform">
                Explore →
              </div>
            </Link>
          ))}
        </div>

        {/* Features Grid */}
        <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-4 mt-8">
          {[
            { label: 'Compliance Rules', href: '/dashboard/governance-os/compliance-rules' },
            { label: 'Leaderboard', href: '/dashboard/governance-os/leaderboard' },
            { label: 'Certificates', href: '/dashboard/governance-os/certificates' },
          ].map((link) => (
            <Link
              key={link.href}
              href={link.href}
              className="p-4 rounded-lg bg-white/5 border border-white/10 hover:bg-white/10 hover:border-white/20 transition text-white/80 hover:text-white text-sm font-medium"
            >
              {link.label} →
            </Link>
          ))}
        </div>
      </div>
    </div>
  );
}
