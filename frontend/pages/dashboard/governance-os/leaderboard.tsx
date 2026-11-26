import React from 'react';
import { useSession } from 'next-auth/react';
import Link from 'next/link';
import { ComplianceBenchmark } from '@/components/governance/ComplianceBenchmark';

const mockBenchmarks = [
  { rank: 1, company: 'Company A', score: 98, industry: 'Healthcare', trend: 'up' as const },
  { rank: 2, company: 'Company B', score: 96, industry: 'Finance', trend: 'stable' as const },
  { rank: 3, company: 'Company C', score: 94, industry: 'Technology', trend: 'up' as const },
  { rank: 4, company: 'Your Company', score: 85, industry: 'Healthcare', trend: 'up' as const },
  { rank: 5, company: 'Company D', score: 82, industry: 'Retail', trend: 'down' as const },
];

export default function LeaderboardPage() {
  const { data: session, status } = useSession();

  if (status === 'loading') return <div className="p-8 animate-pulse">Loading...</div>;

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-purple-900 to-slate-900">
      <div className="max-w-4xl mx-auto p-6">
        <Link href="/dashboard/governance-os" className="text-white/70 hover:text-white mb-6 inline-flex items-center gap-2">
          ← Back
        </Link>

        <h1 className="text-3xl font-bold text-white mb-2">Compliance Leaderboard</h1>
        <p className="text-purple-200 mb-6">Anonymous benchmark of all companies in your industry across 189 countries.</p>

        <ComplianceBenchmark entries={mockBenchmarks} currentCompanyScore={85} />
      </div>
    </div>
  );
}
