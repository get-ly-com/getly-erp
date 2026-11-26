import React from 'react';
import { useSession } from 'next-auth/react';
import Link from 'next/link';

export default function AuditReadyPage() {
  const { data: session, status } = useSession();

  if (status === 'loading') return <div className="p-8 animate-pulse">Loading...</div>;

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-green-900 to-slate-900">
      <div className="max-w-4xl mx-auto p-6">
        <Link href="/dashboard/governance-os" className="text-white/70 hover:text-white mb-6 inline-flex items-center gap-2">
          ← Back
        </Link>

        <div className="mb-8">
          <h1 className="text-3xl font-bold text-white mb-2">✓ Audit Ready</h1>
          <p className="text-green-200">Your compliance evidence is auto-collected and verified.</p>
        </div>

        <div className="grid grid-cols-1 md:grid-cols-2 gap-6">
          <div className="p-6 bg-gradient-to-br from-green-500/20 to-green-600/10 border border-green-500/50 rounded-lg backdrop-blur">
            <p className="text-green-200 font-semibold mb-2">Audit Readiness Score</p>
            <p className="text-4xl font-bold text-green-400">94%</p>
            <p className="text-xs text-green-200 mt-2">Ready for external audit</p>
          </div>
          <div className="p-6 bg-white/5 border border-white/10 rounded-lg backdrop-blur">
            <p className="text-white font-semibold mb-3">Evidence Collected</p>
            <div className="space-y-2 text-sm text-white/80">
              <p>✓ 2,847 control executions</p>
              <p>✓ 15,392 transaction verifications</p>
              <p>✓ 428 policy updates</p>
            </div>
          </div>
        </div>

        <div className="mt-6 p-6 bg-white/5 border border-white/10 rounded-lg backdrop-blur">
          <h3 className="font-bold text-white mb-4">📊 Audit Report Status</h3>
          <div className="space-y-3">
            {['Segregation of Duties', 'Access Controls', 'Change Management', 'Financial Controls', 'Data Security'].map((control) => (
              <div key={control} className="flex items-center justify-between p-3 bg-white/5 border border-white/10 rounded">
                <span className="text-white text-sm">{control}</span>
                <span className="text-xs bg-green-500/20 text-green-200 px-2 py-1 rounded">Verified</span>
              </div>
            ))}
          </div>
        </div>

        <button className="mt-6 w-full px-4 py-3 rounded-lg bg-green-600 hover:bg-green-500 text-white font-semibold transition">
          📥 Export Audit Report
        </button>
      </div>
    </div>
  );
}
