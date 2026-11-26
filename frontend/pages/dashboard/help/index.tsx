/**
 * HELP Godmode Dashboard - Unified Control Center
 * All 8 tracks in one production-level dashboard
 */

import React, { useEffect, useState } from 'react';
import { useRouter } from 'next/router';
import { supabase } from '@/lib/supabase';
import Layout from '@/components/Layout';

// Track components
import AICOOCard from '@/components/Help/AICOOCard';
import MarketplaceCard from '@/components/Help/MarketplaceCard';
import BenchmarkingCard from '@/components/Help/BenchmarkingCard';
import OutcomesCard from '@/components/Help/OutcomesCard';
import PreventionCard from '@/components/Help/PreventionCard';
import CopilotCard from '@/components/Help/CopilotCard';
import FieldEngineerCard from '@/components/Help/FieldEngineerCard';
import ComplianceCard from '@/components/Help/ComplianceCard';

interface HELPDashboardData {
  overall_help_score: number;
  help_status: 'critical' | 'warning' | 'healthy' | 'optimized';
  total_monthly_revenue_opportunity: number;
  total_monthly_impact: number;
  coo_health_score: number;
  coo_potential_revenue_this_month: number;
  coo_recommendations_pending: number;
  marketplace_active_experts: number;
  marketplace_sprints_in_progress: number;
  marketplace_this_month_revenue: number;
  benchmarking_peer_percentile: number;
  benchmarking_improvement_potential: number;
  outcomes_active_goals: number;
  outcomes_completed_this_month: number;
  prevention_predictions_active: number;
  prevention_impact_prevented: number;
  copilot_suggestions_made_this_month: number;
  copilot_user_acceptance_rate: number;
  services_field_engineers_available: number;
  services_sprints_in_progress: number;
  compliance_audit_readiness_score: number;
  compliance_critical_findings: number;
}

export default function HELPDashboard() {
  const router = useRouter();
  const [dashboardData, setDashboardData] = useState<HELPDashboardData | null>(null);
  const [loading, setLoading] = useState(true);
  const [preferences, setPreferences] = useState<any>(null);

  useEffect(() => {
    loadDashboard();
    const interval = setInterval(loadDashboard, 300000); // Refresh every 5 min
    return () => clearInterval(interval);
  }, []);

  const loadDashboard = async () => {
    try {
      setLoading(true);

      // Get user and company
      const {
        data: { user },
      } = await supabase.auth.getUser();
      if (!user) return;

      // Refresh dashboard data
      const { data: refreshResult } = await supabase.rpc('refresh_help_dashboard');

      // Get current dashboard
      const { data, error } = await supabase
        .from('help_unified.help_dashboard')
        .select('*')
        .eq('tenant_id', user.id)
        .single();

      if (!error && data) {
        setDashboardData(data);
      }

      // Get preferences
      const { data: prefs } = await supabase
        .from('help_unified.help_preferences')
        .select('*')
        .eq('tenant_id', user.id)
        .single();

      if (prefs) {
        setPreferences(prefs);
      }
    } catch (error) {
      console.error('Error loading dashboard:', error);
    } finally {
      setLoading(false);
    }
  };

  if (loading) {
    return (
      <Layout title="HELP Dashboard">
        <div className="animate-pulse space-y-4 p-8">
          <div className="h-32 bg-gray-200 rounded"></div>
          <div className="grid grid-cols-4 gap-4">
            {[...Array(8)].map((_, i) => (
              <div key={i} className="h-48 bg-gray-200 rounded"></div>
            ))}
          </div>
        </div>
      </Layout>
    );
  }

  if (!dashboardData) {
    return (
      <Layout title="HELP Dashboard">
        <div className="p-8 text-center text-gray-500">No data available</div>
      </Layout>
    );
  }

  const scoreColor = (score: number) => {
    if (score >= 80) return 'text-green-600';
    if (score >= 60) return 'text-blue-600';
    if (score >= 40) return 'text-orange-600';
    return 'text-red-600';
  };

  return (
    <Layout title="HELP Godmode Dashboard">
      <div className="p-8 space-y-8">
        {/* Header */}
        <div className="border-b pb-6">
          <h1 className="text-4xl font-bold mb-2">HELP Godmode Control Center</h1>
          <p className="text-gray-600">Autonomous revenue engine, expert network, compliance automation & more</p>

          {/* Overall Status */}
          <div className="grid grid-cols-4 gap-4 mt-6">
            <div className="bg-gradient-to-br from-blue-50 to-blue-100 p-6 rounded-lg border border-blue-200">
              <div className="text-sm text-gray-600 mb-1">Overall HELP Score</div>
              <div className={`text-5xl font-bold ${scoreColor(dashboardData.overall_help_score)}`}>
                {dashboardData.overall_help_score}
              </div>
              <div className="text-sm text-gray-700 mt-2 capitalize">{dashboardData.help_status}</div>
            </div>

            <div className="bg-gradient-to-br from-green-50 to-green-100 p-6 rounded-lg border border-green-200">
              <div className="text-sm text-gray-600 mb-1">Monthly Revenue Opportunity</div>
              <div className="text-3xl font-bold text-green-600">
                ${(dashboardData.total_monthly_revenue_opportunity / 1000).toFixed(0)}K
              </div>
              <div className="text-xs text-gray-700 mt-2">Total potential this month</div>
            </div>

            <div className="bg-gradient-to-br from-orange-50 to-orange-100 p-6 rounded-lg border border-orange-200">
              <div className="text-sm text-gray-600 mb-1">Verified Monthly Impact</div>
              <div className="text-3xl font-bold text-orange-600">
                ${(dashboardData.total_monthly_impact / 1000).toFixed(0)}K
              </div>
              <div className="text-xs text-gray-700 mt-2">Completed & verified</div>
            </div>

            <div className="bg-gradient-to-br from-purple-50 to-purple-100 p-6 rounded-lg border border-purple-200">
              <div className="text-sm text-gray-600 mb-1">Last Refresh</div>
              <div className="text-lg font-bold text-purple-600">
                {new Date(dashboardData.updated_at).toLocaleTimeString()}
              </div>
              <div className="text-xs text-gray-700 mt-2">Auto-updates every 5 min</div>
            </div>
          </div>
        </div>

        {/* 8 Tracks Grid */}
        <div className="grid grid-cols-2 gap-6">
          {/* Track 1: AI COO */}
          {preferences?.enable_ai_coo !== false && (
            <AICOOCard
              healthScore={dashboardData.coo_health_score}
              potentialRevenue={dashboardData.coo_potential_revenue_this_month}
              recommendationsPending={dashboardData.coo_recommendations_pending}
              onNavigate={() => router.push('/dashboard/help/coo')}
            />
          )}

          {/* Track 2: Marketplace */}
          {preferences?.enable_marketplace !== false && (
            <MarketplaceCard
              activeExperts={dashboardData.marketplace_active_experts}
              sprintsInProgress={dashboardData.marketplace_sprints_in_progress}
              monthlyRevenue={dashboardData.marketplace_this_month_revenue}
              onNavigate={() => router.push('/dashboard/help/marketplace')}
            />
          )}

          {/* Track 3: Benchmarking */}
          {preferences?.enable_benchmarking !== false && (
            <BenchmarkingCard
              peerPercentile={dashboardData.benchmarking_peer_percentile}
              improvementPotential={dashboardData.benchmarking_improvement_potential}
              onNavigate={() => router.push('/dashboard/help/benchmarks')}
            />
          )}

          {/* Track 4: Outcomes */}
          {preferences?.enable_outcomes !== false && (
            <OutcomesCard
              activeGoals={dashboardData.outcomes_active_goals}
              completedThisMonth={dashboardData.outcomes_completed_this_month}
              onNavigate={() => router.push('/dashboard/help/outcomes')}
            />
          )}

          {/* Track 5: Prevention */}
          {preferences?.enable_prevention !== false && (
            <PreventionCard
              predictionsActive={dashboardData.prevention_predictions_active}
              impactPrevented={dashboardData.prevention_impact_prevented}
              onNavigate={() => router.push('/dashboard/help/prevention')}
            />
          )}

          {/* Track 6: Co-pilots */}
          {preferences?.enable_copilots !== false && (
            <CopilotCard
              suggestionsMade={dashboardData.copilot_suggestions_made_this_month}
              acceptanceRate={dashboardData.copilot_user_acceptance_rate}
              onNavigate={() => router.push('/dashboard/help/copilots')}
            />
          )}

          {/* Track 7: Field Engineers */}
          {preferences?.enable_field_engineers !== false && (
            <FieldEngineerCard
              engineersAvailable={dashboardData.services_field_engineers_available}
              sprintsInProgress={dashboardData.services_sprints_in_progress}
              onNavigate={() => router.push('/dashboard/help/services')}
            />
          )}

          {/* Track 8: Compliance */}
          {preferences?.enable_compliance !== false && (
            <ComplianceCard
              auditReadinessScore={dashboardData.compliance_audit_readiness_score}
              criticalFindings={dashboardData.compliance_critical_findings}
              onNavigate={() => router.push('/dashboard/help/compliance')}
            />
          )}
        </div>

        {/* Quick Actions */}
        <div className="border-t pt-6">
          <h2 className="text-xl font-bold mb-4">Quick Actions</h2>
          <div className="grid grid-cols-5 gap-3">
            <button className="px-4 py-3 bg-blue-50 hover:bg-blue-100 border border-blue-200 rounded-lg text-blue-700 font-medium transition">
              💰 View Revenue Leaks
            </button>
            <button className="px-4 py-3 bg-green-50 hover:bg-green-100 border border-green-200 rounded-lg text-green-700 font-medium transition">
              👥 Find Experts
            </button>
            <button className="px-4 py-3 bg-orange-50 hover:bg-orange-100 border border-orange-200 rounded-lg text-orange-700 font-medium transition">
              📊 View Benchmarks
            </button>
            <button className="px-4 py-3 bg-purple-50 hover:bg-purple-100 border border-purple-200 rounded-lg text-purple-700 font-medium transition">
              🎯 Define Goals
            </button>
            <button className="px-4 py-3 bg-red-50 hover:bg-red-100 border border-red-200 rounded-lg text-red-700 font-medium transition">
              🛡️ Scan Compliance
            </button>
          </div>
        </div>
      </div>
    </Layout>
  );
}
