import React, { useState } from 'react';
import { useSession } from 'next-auth/react';
import Link from 'next/link';

export default function ComplianceRulesPage() {
  const { data: session, status } = useSession();
  const [rules, setRules] = useState<any[]>([]);

  if (status === 'loading') return <div className="p-8 animate-pulse">Loading...</div>;

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-blue-900 to-slate-900">
      <div className="max-w-7xl mx-auto p-6">
        <Link href="/dashboard/governance-os" className="text-white/70 hover:text-white mb-6 inline-flex items-center gap-2">
          ← Back
        </Link>

        <h1 className="text-3xl font-bold text-white mb-2">Compliance Rules Editor</h1>
        <p className="text-blue-200 mb-6">Auto-compile regulations into executable code. Zero manual updates.</p>

        <div className="bg-white/5 border border-white/10 rounded-lg p-6 backdrop-blur">
          <div className="mb-4 flex justify-between items-center">
            <h2 className="font-bold text-white">Compiled Rules (Auto-Updated)</h2>
            <button className="px-3 py-1 rounded text-xs bg-blue-600 hover:bg-blue-500 text-white">
              + Add Rule
            </button>
          </div>

          <div className="space-y-3">
            {['Payroll Tax (All Countries)', 'HIPAA (Healthcare)', 'MiFID II (Finance)', 'GDPR (EU)'].map((rule, i) => (
              <div key={i} className="p-4 bg-white/5 border border-white/10 rounded flex justify-between items-center">
                <span className="text-white font-medium text-sm">{rule}</span>
                <span className="text-xs bg-green-500/20 text-green-200 px-2 py-1 rounded">Auto-Compiled</span>
              </div>
            ))}
          </div>
        </div>
      </div>
    </div>
  );
}
