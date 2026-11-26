'use client';

import React from 'react';
import { formatDistanceToNow } from 'date-fns';

interface Certificate {
  certificate_id: string;
  country: string;
  compliance_score: number;
  issued_date: string;
  expiry_date: string;
  status: string;
  verification_count: number;
  last_verified_date: string;
  successful_verifications: number;
  days_until_expiry: string;
  is_expired: boolean;
}

interface Props {
  certificates: Certificate[] | null;
}

export function CertificateDashboard({ certificates }: Props) {
  if (!certificates || certificates.length === 0) {
    return (
      <div className="text-center py-12">
        <p className="text-slate-400">No active certificates. Issue your first certificate to get started.</p>
        <button className="mt-4 px-6 py-2 bg-blue-600 text-white rounded-lg hover:bg-blue-700">
          Issue Certificate
        </button>
      </div>
    );
  }

  return (
    <div className="overflow-x-auto">
      <table className="w-full text-sm text-slate-300">
        <thead className="text-xs font-semibold text-slate-200 bg-slate-900 border-b border-slate-700">
          <tr>
            <th className="px-4 py-3 text-left">Country</th>
            <th className="px-4 py-3 text-left">Score</th>
            <th className="px-4 py-3 text-left">Issued</th>
            <th className="px-4 py-3 text-left">Expires</th>
            <th className="px-4 py-3 text-left">Verifications</th>
            <th className="px-4 py-3 text-left">Status</th>
          </tr>
        </thead>
        <tbody>
          {certificates.map((cert) => (
            <tr key={cert.certificate_id} className="border-b border-slate-700 hover:bg-slate-700/50">
              <td className="px-4 py-3">{cert.country}</td>
              <td className="px-4 py-3">
                <span className={`font-bold ${cert.compliance_score >= 80 ? 'text-green-400' : 'text-yellow-400'}`}>
                  {cert.compliance_score}/100
                </span>
              </td>
              <td className="px-4 py-3">{new Date(cert.issued_date).toLocaleDateString()}</td>
              <td className="px-4 py-3">
                <span className={cert.is_expired ? 'text-red-400' : 'text-slate-300'}>
                  {new Date(cert.expiry_date).toLocaleDateString()}
                </span>
              </td>
              <td className="px-4 py-3">
                <div className="flex items-center gap-2">
                  <span>{cert.verification_count} total</span>
                  <span className="text-green-400">({cert.successful_verifications} verified)</span>
                </div>
              </td>
              <td className="px-4 py-3">
                <span
                  className={`px-2 py-1 rounded text-xs font-semibold ${
                    cert.status === 'active'
                      ? 'bg-green-900 text-green-200'
                      : cert.status === 'expired'
                        ? 'bg-red-900 text-red-200'
                        : 'bg-slate-700 text-slate-200'
                  }`}
                >
                  {cert.status}
                </span>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
