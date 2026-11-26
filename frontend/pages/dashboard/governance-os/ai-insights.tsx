import React, { useState } from 'react';
import { useSession } from 'next-auth/react';
import Link from 'next/link';
import { AIInsightCard } from '@/components/governance/AIInsightCard';

const mockInsights = [
  {
    id: '1',
    industry: 'Healthcare',
    country: 'US',
    prediction: 'FDA likely to mandate electronic prescribing in Q2 2027',
    timeframe: '6 months',
    confidence: 0.92,
    recommendation: 'Begin integration with NABP eRx system now',
  },
  {
    id: '2',
    industry: 'Finance',
    country: 'EU',
    prediction: 'MiFID II reporting requirements expanding for retail investors',
    timeframe: '3 months',
    confidence: 0.88,
    recommendation: 'Update your disclosure templates',
  },
  {
    id: '3',
    industry: 'Technology',
    country: 'AE',
    prediction: 'UAE implementing stricter data localization requirements',
    timeframe: '2 months',
    confidence: 0.85,
    recommendation: 'Move all customer data to local servers',
  },
];

export default function AIInsightsPage() {
  const { data: session, status } = useSession();

  if (status === 'loading') return <div className="p-8 animate-pulse">Loading...</div>;

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-green-900 to-slate-900">
      <div className="max-w-7xl mx-auto p-6">
        <Link
          href="/dashboard/governance-os"
          className="text-white/70 hover:text-white mb-6 inline-flex items-center gap-2"
        >
          ← Back to Governance OS
        </Link>

        <div className="mb-8">
          <h1 className="text-3xl font-bold text-white mb-2">Phase 3: AI Co-Pilots & Regulatory Intelligence</h1>
          <p className="text-green-200">
            1,350 industry-specific AI agents. 90-day regulatory forecasting. Autonomous lobbying.
          </p>
        </div>

        <div className="grid grid-cols-1 lg:grid-cols-3 gap-6">
          <div className="lg:col-span-2">
            <AIInsightCard insights={mockInsights} />
          </div>
          <div className="bg-white/5 border border-white/10 rounded-lg p-6 backdrop-blur">
            <h3 className="font-bold text-white mb-3">🤖 AI Capabilities</h3>
            <ul className="text-sm text-white/80 space-y-2">
              <li>✓ 1,350 industry agents</li>
              <li>✓ 189 country coverage</li>
              <li>✓ 90-day regulatory forecast</li>
              <li>✓ Real-time regulation tracking</li>
              <li>✓ Auto-generated lobbying</li>
              <li>✓ Hidden compliance risks</li>
            </ul>
          </div>
        </div>
      </div>
    </div>
  );
}
