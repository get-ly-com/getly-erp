import { createServerComponentClient } from '@supabase/auth-helpers-nextjs';
import { cookies } from 'next/headers';
import { redirect } from 'next/navigation';
import React from 'react';
import { CertificateDashboard } from './components/CertificateDashboard';
import { BankIntegrations } from './components/BankIntegrations';
import { InsuranceIntegrations } from './components/InsuranceIntegrations';
import { ComplianceScore } from './components/ComplianceScore';
import { RevenueTracker } from './components/RevenueTracker';
import type { Database } from '../../../../types/database';

export const metadata = {
  title: 'Compliance Certificates | Getly',
  description: 'Issue and manage cryptographically signed compliance certificates',
};

export default async function ComplianceCertificatesPage() {
  const supabase = createServerComponentClient<Database>({
    cookies,
  });

  // Check authentication
  const {
    data: { session },
    error: sessionError,
  } = await supabase.auth.getSession();

  if (!session || sessionError) {
    redirect('/auth/login');
  }

  // Get active certificates for display
  const { data: certificates, error: certError } = await supabase
    .from('compliance_insurance.certificate_dashboard_view')
    .select('*')
    .eq('tenant_id', session.user.id)
    .order('issued_date', { ascending: false })
    .limit(10);

  // Get total revenue data
  const { data: revenueData, error: revenueError } = await supabase
    .from('compliance_insurance.total_revenue_dashboard_view')
    .select('*')
    .single();

  // Get bank revenue data
  const { data: bankData, error: bankError } = await supabase
    .from('compliance_insurance.bank_revenue_dashboard_view')
    .select('*')
    .order('total_revenue_earned', { ascending: false })
    .limit(5);

  // Get insurance revenue data
  const { data: insuranceData, error: insuranceError } = await supabase
    .from('compliance_insurance.insurance_revenue_dashboard_view')
    .select('*')
    .order('total_revenue_earned', { ascending: false })
    .limit(5);

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800">
      <div className="max-w-7xl mx-auto px-4 sm:px-6 lg:px-8 py-8">
        {/* Header */}
        <div className="mb-8">
          <h1 className="text-4xl font-bold text-white mb-2">Compliance Certificates</h1>
          <p className="text-slate-400">
            Manage cryptographically signed compliance certificates for banks and insurers
          </p>
        </div>

        {/* Revenue Summary Cards */}
        <div className="grid grid-cols-1 md:grid-cols-3 gap-6 mb-8">
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-slate-400 text-sm font-medium">Total Revenue (All Partners)</p>
            <p className="text-3xl font-bold text-white mt-2">
              ${revenueData?.total_revenue?.toLocaleString() || '0'}
            </p>
            <p className="text-xs text-slate-500 mt-2">From 2% bank interest + 1% insurance premiums</p>
          </div>

          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-slate-400 text-sm font-medium">Bank Revenue</p>
            <p className="text-3xl font-bold text-green-400 mt-2">
              ${revenueData?.bank_revenue?.toLocaleString() || '0'}
            </p>
            <p className="text-xs text-slate-500 mt-2">From 10 bank partnerships</p>
          </div>

          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-slate-400 text-sm font-medium">Insurance Revenue</p>
            <p className="text-3xl font-bold text-blue-400 mt-2">
              ${revenueData?.insurance_revenue?.toLocaleString() || '0'}
            </p>
            <p className="text-xs text-slate-500 mt-2">From 5 insurance partnerships</p>
          </div>
        </div>

        {/* Tabs */}
        <div className="space-y-8">
          {/* Certificate Dashboard Tab */}
          <section className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <h2 className="text-2xl font-bold text-white mb-6">Certificate Dashboard</h2>
            <CertificateDashboard certificates={certificates} />
          </section>

          {/* Bank Integrations Tab */}
          <section className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <h2 className="text-2xl font-bold text-white mb-6">Bank Integrations</h2>
            <BankIntegrations data={bankData} />
          </section>

          {/* Insurance Dashboard Tab */}
          <section className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <h2 className="text-2xl font-bold text-white mb-6">Insurance Dashboard</h2>
            <InsuranceIntegrations data={insuranceData} />
          </section>

          {/* Compliance Score Tab */}
          <section className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <h2 className="text-2xl font-bold text-white mb-6">Compliance Score</h2>
            <ComplianceScore />
          </section>

          {/* Revenue Tracker Tab */}
          <section className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <h2 className="text-2xl font-bold text-white mb-6">Revenue Tracker</h2>
            <RevenueTracker revenueData={revenueData} />
          </section>
        </div>
      </div>
    </div>
  );
}
