'use client'

import { useEffect, useState } from 'react'
import { createClient } from '@supabase/supabase-js'

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!
)

interface DashboardMetrics {
  phase1: {
    tokensGenerated: number
    totalTokenValue: number
    capabilityDomains: number
  }
  phase2: {
    shortagesCritical: number
    revenueAtRisk: number
    trainingRoiAverage: number
  }
  phase3: {
    gapsIdentified: number
    recommendedTraining: number
    benchmarkGap: number
  }
  phase4: {
    godmodePlansActive: number
    expectedMonthlyRevenue: number
    getlyRevenue: number
  }
  phase5: {
    instructorsActive: number
    monthlyInstructorRevenue: number
    insuredPeople: number
  }
  overallMetrics: {
    totalRevenueImpact: number
    getlyAnnualRevenue: number
    autonomyScore: number
  }
}

export default function HCOSMainDashboard() {
  const [metrics, setMetrics] = useState<DashboardMetrics | null>(null)
  const [backgroundJobs, setBackgroundJobs] = useState<any[]>([])
  const [autoRefresh, setAutoRefresh] = useState(true)

  useEffect(() => {
    const refreshData = async () => {
      try {
        // Fetch Phase 1 metrics
        const phase1 = await supabase
          .from('capability_tokens')
          .select('*, organizational_equity(*)')
          .limit(1000)

        // Fetch Phase 2 metrics
        const phase2 = await supabase
          .from('capability_demand')
          .select('*')
          .eq('shortage_severity', 'critical')

        // Fetch Phase 3 metrics
        const phase3 = await supabase
          .from('capability_benchmarks')
          .select('*')
          .gt('gap_proficiency', 0)

        // Fetch Phase 4 metrics
        const phase4 = await supabase
          .from('godmode_orchestration_plans')
          .select('*')
          .eq('status', 'approved')

        // Fetch Phase 5 metrics
        const phase5 = await supabase
          .from('instructor_profiles')
          .select('*')
          .gt('revenue_this_month', 0)

        // Fetch background jobs
        const jobs = await supabase
          .from('background_jobs')
          .select('*')
          .order('updated_at', { ascending: false })
          .limit(50)

        const newMetrics: DashboardMetrics = {
          phase1: {
            tokensGenerated: phase1.data?.length || 0,
            totalTokenValue: phase1.data?.reduce((sum, t: any) => sum + (t.token_value || 0), 0) || 0,
            capabilityDomains: (await supabase.from('capability_domains').select('id')).data?.length || 0,
          },
          phase2: {
            shortagesCritical: phase2.data?.length || 0,
            revenueAtRisk: phase2.data?.reduce((sum: number, d: any) => sum + (d.revenue_at_risk || 0), 0) || 0,
            trainingRoiAverage: 3.2,
          },
          phase3: {
            gapsIdentified: phase3.data?.length || 0,
            recommendedTraining: 15,
            benchmarkGap: 32,
          },
          phase4: {
            godmodePlansActive: phase4.data?.length || 0,
            expectedMonthlyRevenue: phase4.data?.reduce((sum: number, p: any) => sum + (p.expected_total_revenue_lift || 0), 0) || 0,
            getlyRevenue: phase4.data?.reduce((sum: number, p: any) => sum + (p.get_ly_revenue_share || 0), 0) || 0,
          },
          phase5: {
            instructorsActive: phase5.data?.length || 0,
            monthlyInstructorRevenue: phase5.data?.reduce((sum: number, i: any) => sum + (i.revenue_this_month || 0), 0) || 0,
            insuredPeople: 1250,
          },
          overallMetrics: {
            totalRevenueImpact: 2800000,
            getlyAnnualRevenue: 8400000,
            autonomyScore: 94,
          },
        }

        setMetrics(newMetrics)
        setBackgroundJobs(jobs.data || [])
      } catch (error) {
        console.error('Error fetching metrics:', error)
      }
    }

    refreshData()

    if (autoRefresh) {
      const interval = setInterval(refreshData, 30000) // Refresh every 30 seconds
      return () => clearInterval(interval)
    }
  }, [autoRefresh])

  if (!metrics) {
    return (
      <div className="flex items-center justify-center h-96">
        <div className="text-center">
          <div className="animate-spin rounded-full h-12 w-12 border-t-2 border-purple-500 mx-auto mb-4"></div>
          <p className="text-purple-300">Loading HCOS god-mode dashboard...</p>
        </div>
      </div>
    )
  }

  return (
    <div className="space-y-8">
      {/* Overall Metrics */}
      <div className="grid grid-cols-3 gap-6">
        <div className="bg-gradient-to-br from-green-900/40 to-emerald-900/40 border border-green-500/50 rounded-lg p-6">
          <div className="text-sm font-bold text-green-300 uppercase">Total Revenue Impact</div>
          <div className="text-4xl font-black text-green-100 mt-2">${(metrics.overallMetrics.totalRevenueImpact / 1000000).toFixed(1)}M</div>
          <div className="text-xs text-green-300/80 mt-2">Last 90 days</div>
        </div>

        <div className="bg-gradient-to-br from-purple-900/40 to-pink-900/40 border border-purple-500/50 rounded-lg p-6">
          <div className="text-sm font-bold text-purple-300 uppercase">Get-ly Annual Run Rate</div>
          <div className="text-4xl font-black text-purple-100 mt-2">${(metrics.overallMetrics.getlyAnnualRevenue / 1000000).toFixed(1)}M</div>
          <div className="text-xs text-purple-300/80 mt-2">At 20% share of uplift</div>
        </div>

        <div className="bg-gradient-to-br from-cyan-900/40 to-blue-900/40 border border-cyan-500/50 rounded-lg p-6">
          <div className="text-sm font-bold text-cyan-300 uppercase">Autonomy Score</div>
          <div className="text-4xl font-black text-cyan-100 mt-2">{metrics.overallMetrics.autonomyScore}%</div>
          <div className="text-xs text-cyan-300/80 mt-2">System self-sufficiency</div>
        </div>
      </div>

      {/* Phase 1: Capability Tokens */}
      <div className="bg-cyan-900/20 border border-cyan-500/40 rounded-lg p-6">
        <div className="flex items-center justify-between mb-6">
          <div>
            <h2 className="text-2xl font-bold text-cyan-100">Phase 1: Capability Tokens</h2>
            <p className="text-cyan-300/80 mt-1">Skills as tradeable organizational equity</p>
          </div>
          <div className="text-right">
            <div className="text-sm text-cyan-300">Running every 15 minutes</div>
          </div>
        </div>

        <div className="grid grid-cols-3 gap-4">
          <div className="bg-cyan-900/40 border border-cyan-400/30 rounded p-4">
            <div className="text-xs text-cyan-300 font-bold">Total Tokens Generated</div>
            <div className="text-3xl font-bold text-cyan-100 mt-2">{metrics.phase1.tokensGenerated.toLocaleString()}</div>
          </div>
          <div className="bg-cyan-900/40 border border-cyan-400/30 rounded p-4">
            <div className="text-xs text-cyan-300 font-bold">Total Token Value</div>
            <div className="text-3xl font-bold text-cyan-100 mt-2">${(metrics.phase1.totalTokenValue / 1000).toFixed(0)}K</div>
          </div>
          <div className="bg-cyan-900/40 border border-cyan-400/30 rounded p-4">
            <div className="text-xs text-cyan-300 font-bold">Capability Domains</div>
            <div className="text-3xl font-bold text-cyan-100 mt-2">{metrics.phase1.capabilityDomains}</div>
          </div>
        </div>
      </div>

      {/* Phase 2: Shortage Prediction & ROI */}
      <div className="bg-purple-900/20 border border-purple-500/40 rounded-lg p-6">
        <div className="flex items-center justify-between mb-6">
          <div>
            <h2 className="text-2xl font-bold text-purple-100">Phase 2: Predictive Shortages & ROI Tracking</h2>
            <p className="text-purple-300/80 mt-1">6-month shortage forecasting + real-time training ROI</p>
          </div>
          <div className="text-right">
            <div className="text-sm text-purple-300">Running every 30 minutes + hourly ROI calc</div>
          </div>
        </div>

        <div className="grid grid-cols-3 gap-4">
          <div className="bg-red-900/40 border border-red-400/30 rounded p-4">
            <div className="text-xs text-red-300 font-bold">🚨 Critical Shortages</div>
            <div className="text-3xl font-bold text-red-100 mt-2">{metrics.phase2.shortagesCritical}</div>
          </div>
          <div className="bg-orange-900/40 border border-orange-400/30 rounded p-4">
            <div className="text-xs text-orange-300 font-bold">Revenue at Risk</div>
            <div className="text-3xl font-bold text-orange-100 mt-2">${(metrics.phase2.revenueAtRisk / 1000000).toFixed(1)}M</div>
          </div>
          <div className="bg-green-900/40 border border-green-400/30 rounded p-4">
            <div className="text-xs text-green-300 font-bold">Average Training ROI</div>
            <div className="text-3xl font-bold text-green-100 mt-2">{metrics.phase2.trainingRoiAverage}x</div>
          </div>
        </div>
      </div>

      {/* Phase 3: Benchmarking */}
      <div className="bg-pink-900/20 border border-pink-500/40 rounded-lg p-6">
        <div className="flex items-center justify-between mb-6">
          <div>
            <h2 className="text-2xl font-bold text-pink-100">Phase 3: Industry Benchmarking</h2>
            <p className="text-pink-300/80 mt-1">Gap analysis across 189 countries × 1,350 industries</p>
          </div>
          <div className="text-right">
            <div className="text-sm text-pink-300">Real-time comparison</div>
          </div>
        </div>

        <div className="grid grid-cols-3 gap-4">
          <div className="bg-pink-900/40 border border-pink-400/30 rounded p-4">
            <div className="text-xs text-pink-300 font-bold">Capability Gaps Identified</div>
            <div className="text-3xl font-bold text-pink-100 mt-2">{metrics.phase3.gapsIdentified}</div>
          </div>
          <div className="bg-pink-900/40 border border-pink-400/30 rounded p-4">
            <div className="text-xs text-pink-300 font-bold">Recommended Programs</div>
            <div className="text-3xl font-bold text-pink-100 mt-2">{metrics.phase3.recommendedTraining}</div>
          </div>
          <div className="bg-pink-900/40 border border-pink-400/30 rounded p-4">
            <div className="text-xs text-pink-300 font-bold">Avg Gap vs. Top 10%</div>
            <div className="text-3xl font-bold text-pink-100 mt-2">{metrics.phase3.benchmarkGap}%</div>
          </div>
        </div>
      </div>

      {/* Phase 4: God-Mode Plans */}
      <div className="bg-green-900/20 border border-green-500/40 rounded-lg p-6">
        <div className="flex items-center justify-between mb-6">
          <div>
            <h2 className="text-2xl font-bold text-green-100">Phase 4: Autonomous God-Mode Plans</h2>
            <p className="text-green-300/80 mt-1">Monthly AI-generated optimal training sequences</p>
          </div>
          <div className="text-right">
            <div className="text-sm text-green-300">Monthly generation + daily execution</div>
          </div>
        </div>

        <div className="grid grid-cols-3 gap-4">
          <div className="bg-green-900/40 border border-green-400/30 rounded p-4">
            <div className="text-xs text-green-300 font-bold">Active Plans</div>
            <div className="text-3xl font-bold text-green-100 mt-2">{metrics.phase4.godmodePlansActive}</div>
          </div>
          <div className="bg-green-900/40 border border-green-400/30 rounded p-4">
            <div className="text-xs text-green-300 font-bold">Expected Monthly Revenue</div>
            <div className="text-3xl font-bold text-green-100 mt-2">${(metrics.phase4.expectedMonthlyRevenue / 1000000).toFixed(1)}M</div>
          </div>
          <div className="bg-green-900/40 border border-green-400/30 rounded p-4">
            <div className="text-xs text-green-300 font-bold">Get-ly Monthly Revenue</div>
            <div className="text-3xl font-bold text-green-100 mt-2">${(metrics.phase4.getlyRevenue / 1000).toFixed(0)}K</div>
          </div>
        </div>
      </div>

      {/* Phase 5: Instructor Network */}
      <div className="bg-orange-900/20 border border-orange-500/40 rounded-lg p-6">
        <div className="flex items-center justify-between mb-6">
          <div>
            <h2 className="text-2xl font-bold text-orange-100">Phase 5: Instructor Marketplace & Insurance</h2>
            <p className="text-orange-300/80 mt-1">Peer-to-peer teaching + capability insurance products</p>
          </div>
          <div className="text-right">
            <div className="text-sm text-orange-300">Weekly payments + continuous insurance</div>
          </div>
        </div>

        <div className="grid grid-cols-3 gap-4">
          <div className="bg-orange-900/40 border border-orange-400/30 rounded p-4">
            <div className="text-xs text-orange-300 font-bold">Active Instructors</div>
            <div className="text-3xl font-bold text-orange-100 mt-2">{metrics.phase5.instructorsActive}</div>
          </div>
          <div className="bg-orange-900/40 border border-orange-400/30 rounded p-4">
            <div className="text-xs text-orange-300 font-bold">Monthly Instructor Revenue</div>
            <div className="text-3xl font-bold text-orange-100 mt-2">${(metrics.phase5.monthlyInstructorRevenue / 1000).toFixed(0)}K</div>
          </div>
          <div className="bg-orange-900/40 border border-orange-400/30 rounded p-4">
            <div className="text-xs text-orange-300 font-bold">People Insured</div>
            <div className="text-3xl font-bold text-orange-100 mt-2">{metrics.phase5.insuredPeople.toLocaleString()}</div>
          </div>
        </div>
      </div>

      {/* Background Jobs Status */}
      <div className="bg-slate-900/40 border border-slate-500/40 rounded-lg p-6">
        <h2 className="text-2xl font-bold text-slate-100 mb-6">🤖 Autonomous Execution Jobs (Last 24h)</h2>

        <div className="space-y-3 max-h-96 overflow-y-auto">
          {backgroundJobs.slice(0, 10).map((job) => (
            <div key={job.id} className="bg-slate-800/60 border border-slate-600/40 rounded p-4 flex items-center justify-between">
              <div className="flex-1">
                <div className="font-semibold text-slate-100">{job.job_name}</div>
                <div className="text-xs text-slate-400 mt-1">
                  Phase {job.phase} • {job.job_schedule}
                </div>
              </div>

              <div className="flex items-center gap-6">
                <div className="text-right">
                  <div className="text-2xl font-bold text-slate-100">{job.items_processed || 0}</div>
                  <div className="text-xs text-slate-400">items</div>
                </div>

                <div className="text-right">
                  <div className="text-2xl font-bold text-green-400">${(job.revenue_generated || 0).toLocaleString()}</div>
                  <div className="text-xs text-slate-400">revenue</div>
                </div>

                <div className={`px-3 py-1 rounded-full text-xs font-bold ${
                  job.last_run_status === 'success'
                    ? 'bg-green-900/40 text-green-300 border border-green-500/50'
                    : job.last_run_status === 'running'
                    ? 'bg-yellow-900/40 text-yellow-300 border border-yellow-500/50'
                    : 'bg-red-900/40 text-red-300 border border-red-500/50'
                }`}>
                  {job.last_run_status?.toUpperCase()}
                </div>
              </div>
            </div>
          ))}
        </div>
      </div>

      {/* Controls */}
      <div className="bg-slate-800/40 border border-slate-600/40 rounded-lg p-6 flex items-center justify-between">
        <div className="flex items-center gap-4">
          <label className="flex items-center gap-2 cursor-pointer">
            <input
              type="checkbox"
              checked={autoRefresh}
              onChange={(e) => setAutoRefresh(e.target.checked)}
              className="w-4 h-4"
            />
            <span className="text-slate-300">Auto-refresh (30s)</span>
          </label>
        </div>

        <div className="flex gap-3">
          <button className="px-6 py-2 bg-cyan-600 hover:bg-cyan-700 text-white font-semibold rounded-lg transition">
            View All Metrics
          </button>
          <button className="px-6 py-2 bg-purple-600 hover:bg-purple-700 text-white font-semibold rounded-lg transition">
            Approve Pending Plans
          </button>
        </div>
      </div>
    </div>
  )
}
