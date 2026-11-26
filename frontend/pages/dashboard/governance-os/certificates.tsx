import React from 'react';
import { useSession } from 'next-auth/react';
import Link from 'next/link';
import { EvidenceTokenDisplay } from '@/components/governance/EvidenceTokenDisplay';

const mockTokens = [
  { id: '1', type: 'Compliance Certificate', created_at: new Date().toISOString(), verified: true, hash: 'gov_cert_e9a3f42b8c1d9e7a2f5c8b', control_id: 'ctrl_001' },
];

export default function CertificatesPage() {
  const { data: session, status } = useSession();

  if (status === 'loading') return <div className="p-8 animate-pulse">Loading...</div>;

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-green-900 to-slate-900">
      <div className="max-w-4xl mx-auto p-6">
        <Link href="/dashboard/governance-os" className="text-white/70 hover:text-white mb-6 inline-flex items-center gap-2">
          ← Back
        </Link>

        <h1 className="text-3xl font-bold text-white mb-2">Compliance Certificates</h1>
        <p className="text-green-200 mb-6">Cryptographic compliance tokens. Instant verification. Instant sharing.</p>

        <EvidenceTokenDisplay tokens={mockTokens} companyName="Your Company" />

        <div className="mt-6 p-6 bg-white/5 border border-white/10 rounded-lg backdrop-blur">
          <h3 className="font-bold text-white mb-3">📋 Recent Certificates</h3>
          <div className="space-y-2">
            {['HIPAA Compliance', 'ISO 27001', 'SOC 2', 'GDPR Ready'].map((cert) => (
              <div key={cert} className="flex items-center justify-between p-3 bg-white/5 border border-white/10 rounded">
                <span className="text-white text-sm">{cert}</span>
                <button className="text-xs text-green-400 hover:text-green-300">Share →</button>
              </div>
            ))}
          </div>
        </div>
      </div>
    </div>
  );
}
