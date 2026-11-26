// APE Autopilot Dashboard Component
// Real-time project management with autonomous decision engine
// Features: Risk visualization, decision log, benchmark comparison, pricing
// Applied: 2026-11-26

import React, { useEffect, useState } from 'react'
import { createClient } from '@supabase/supabase-js'

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!
)

interface ProjectData {
  project_id: number
  project_name: string
  ape_enabled: boolean
  pending_decisions: any[]
  current_risk: number
  next_recommendation: any
  timeline_status: string
  budget_status: string
  team_capacity: number
}

interface APEDecision {
  decision_id: number
  type: string
  confidence: number
  created_at: string
}

interface RiskForecast {
  days_remaining: number
  budget_forecast: {
    current_burn_rate_per_day: number
    projected_total_burn: number
    budget_remaining: number
    will_run_out_of_budget: boolean
  }
  timeline_forecast: {
    '7_days': string
    '14_days': string
    '30_days': string
  }
}

export const ProjectsAutopilotDashboard: React.FC<{ tenantId: string }> = ({ tenantId }) => {
  const [projects, setProjects] = useState<ProjectData[]>([])
  const [selectedProject, setSelectedProject] = useState<ProjectData | null>(null)
  const [forecast, setForecast] = useState<RiskForecast | null>(null)
  const [benchmark, setBenchmark] = useState<any>(null)
  const [pricing, setPricing] = useState<any>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)

  // Fetch APE Dashboard
  useEffect(() => {
    const fetchDashboard = async () => {
      try {
        setLoading(true)
        const response = await fetch('/api/projects/autopilot/dashboard', {
          method: 'GET',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ tenant_id: tenantId, limit: 10 })
        })

        const result = await response.json()
        if (result.success) {
          setProjects(result.data || [])
          if (result.data?.[0]) {
            setSelectedProject(result.data[0])
          }
        } else {
          setError(result.error)
        }
      } catch (err) {
        setError(err instanceof Error ? err.message : 'Failed to fetch dashboard')
      } finally {
        setLoading(false)
      }
    }

    fetchDashboard()
  }, [tenantId])

  // Fetch Risk Forecast when project selected
  useEffect(() => {
    if (!selectedProject) return

    const fetchForecast = async () => {
      try {
        const response = await fetch(
          `/api/projects/autopilot/risk/forecast?tenant_id=${tenantId}&project_id=${selectedProject.project_id}`
        )
        const result = await response.json()
        if (result.success) {
          setForecast(result.data)
        }
      } catch (err) {
        console.error('Failed to fetch forecast:', err)
      }
    }

    const fetchBenchmark = async () => {
      try {
        const response = await fetch(
          `/api/projects/autopilot/benchmark?tenant_id=${tenantId}&project_id=${selectedProject.project_id}`
        )
        const result = await response.json()
        if (result.success) {
          setBenchmark(result.data)
        }
      } catch (err) {
        console.error('Failed to fetch benchmark:', err)
      }
    }

    fetchForecast()
    fetchBenchmark()
  }, [selectedProject, tenantId])

  const handleExecuteDecision = async (decisionId: number) => {
    try {
      const response = await fetch(`/api/projects/autopilot/decision/${decisionId}/execute`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' }
      })
      const result = await response.json()
      if (result.success) {
        // Refresh dashboard
        window.location.reload()
      }
    } catch (err) {
      console.error('Failed to execute decision:', err)
    }
  }

  const getRiskColor = (risk: number) => {
    if (risk >= 0.75) return 'bg-red-100 text-red-900'
    if (risk >= 0.5) return 'bg-yellow-100 text-yellow-900'
    return 'bg-green-100 text-green-900'
  }

  const getStatusColor = (status: string) => {
    if (status.includes('CRITICAL')) return 'bg-red-100 text-red-900'
    if (status.includes('AT RISK')) return 'bg-yellow-100 text-yellow-900'
    return 'bg-green-100 text-green-900'
  }

  if (loading) {
    return (
      <div className="flex justify-center items-center h-96">
        <div className="text-center">
          <div className="animate-spin rounded-full h-12 w-12 border-b-2 border-blue-600 mx-auto mb-4"></div>
          <p>Loading APE Autopilot...</p>
        </div>
      </div>
    )
  }

  if (error) {
    return (
      <div className="bg-red-50 p-4 rounded-lg">
        <p className="text-red-800">Error: {error}</p>
      </div>
    )
  }

  return (
    <div className="space-y-6 p-6 bg-gray-50">
      {/* Header */}
      <div className="bg-white rounded-lg p-6 shadow">
        <h1 className="text-3xl font-bold text-gray-900">🤖 APE Autopilot Dashboard</h1>
        <p className="text-gray-600 mt-2">Autonomous Project Execution - Real-time AI management</p>
        <div className="mt-4 flex gap-4">
          <div className="bg-blue-50 px-4 py-2 rounded">
            <p className="text-sm text-gray-600">Active Projects</p>
            <p className="text-2xl font-bold text-blue-600">{projects.length}</p>
          </div>
          <div className="bg-purple-50 px-4 py-2 rounded">
            <p className="text-sm text-gray-600">Pending Decisions</p>
            <p className="text-2xl font-bold text-purple-600">
              {projects.reduce((sum, p) => sum + (p.pending_decisions?.length || 0), 0)}
            </p>
          </div>
          <div className="bg-orange-50 px-4 py-2 rounded">
            <p className="text-sm text-gray-600">High Risk Projects</p>
            <p className="text-2xl font-bold text-orange-600">
              {projects.filter(p => p.current_risk > 0.6).length}
            </p>
          </div>
        </div>
      </div>

      <div className="grid grid-cols-3 gap-6">
        {/* Projects List */}
        <div className="col-span-1 space-y-3">
          <h2 className="text-xl font-bold text-gray-900">Projects</h2>
          <div className="space-y-2 max-h-96 overflow-y-auto">
            {projects.map(project => (
              <button
                key={project.project_id}
                onClick={() => setSelectedProject(project)}
                className={`w-full p-3 rounded-lg text-left transition ${
                  selectedProject?.project_id === project.project_id
                    ? 'bg-blue-600 text-white'
                    : 'bg-white text-gray-900 hover:bg-gray-100'
                }`}
              >
                <div className="font-semibold truncate">{project.project_name}</div>
                <div className="flex justify-between items-center mt-1">
                  <span className={`text-xs px-2 py-1 rounded ${getRiskColor(project.current_risk)}`}>
                    Risk: {(project.current_risk * 100).toFixed(0)}%
                  </span>
                  <span className="text-xs">{project.pending_decisions?.length || 0} decisions</span>
                </div>
              </button>
            ))}
          </div>
        </div>

        {/* Selected Project Details */}
        {selectedProject && (
          <div className="col-span-2 space-y-6">
            {/* Overview Cards */}
            <div className="grid grid-cols-2 gap-4">
              <div className="bg-white p-4 rounded-lg shadow">
                <p className="text-sm text-gray-600">Timeline Status</p>
                <div className={`mt-2 px-3 py-2 rounded font-semibold text-sm ${getStatusColor(selectedProject.timeline_status)}`}>
                  {selectedProject.timeline_status}
                </div>
              </div>

              <div className="bg-white p-4 rounded-lg shadow">
                <p className="text-sm text-gray-600">Budget Status</p>
                <div className={`mt-2 px-3 py-2 rounded font-semibold text-sm ${getStatusColor(selectedProject.budget_status)}`}>
                  {selectedProject.budget_status}
                </div>
              </div>

              <div className="bg-white p-4 rounded-lg shadow">
                <p className="text-sm text-gray-600">Team Capacity</p>
                <div className="mt-2">
                  <div className="flex justify-between items-center mb-1">
                    <span className="font-semibold">{(selectedProject.team_capacity || 0).toFixed(0)}%</span>
                  </div>
                  <div className="w-full bg-gray-200 rounded-full h-2">
                    <div
                      className={`h-2 rounded-full ${
                        (selectedProject.team_capacity || 0) > 95
                          ? 'bg-red-500'
                          : (selectedProject.team_capacity || 0) > 80
                          ? 'bg-yellow-500'
                          : 'bg-green-500'
                      }`}
                      style={{ width: `${selectedProject.team_capacity || 0}%` }}
                    ></div>
                  </div>
                </div>
              </div>

              <div className="bg-white p-4 rounded-lg shadow">
                <p className="text-sm text-gray-600">APE Status</p>
                <div className="mt-2 flex items-center gap-2">
                  <div className={`w-3 h-3 rounded-full ${selectedProject.ape_enabled ? 'bg-green-500' : 'bg-gray-300'}`}></div>
                  <span className="font-semibold">{selectedProject.ape_enabled ? 'ACTIVE' : 'INACTIVE'}</span>
                </div>
              </div>
            </div>

            {/* Risk Forecast */}
            {forecast && (
              <div className="bg-white p-4 rounded-lg shadow">
                <h3 className="font-bold text-gray-900 mb-3">📊 Risk Forecast</h3>
                <div className="space-y-2 text-sm">
                  <div className="flex justify-between">
                    <span className="text-gray-600">Days Remaining</span>
                    <span className="font-semibold">{forecast.days_remaining}</span>
                  </div>
                  <div className="flex justify-between">
                    <span className="text-gray-600">Daily Burn Rate</span>
                    <span className="font-semibold">${forecast.budget_forecast.current_burn_rate_per_day.toFixed(2)}</span>
                  </div>
                  <div className="flex justify-between">
                    <span className="text-gray-600">Projected Total Burn</span>
                    <span className="font-semibold">${forecast.budget_forecast.projected_total_burn.toFixed(0)}</span>
                  </div>
                  <div className="flex justify-between">
                    <span className="text-gray-600">Budget Remaining</span>
                    <span className={`font-semibold ${forecast.budget_forecast.budget_remaining < 0 ? 'text-red-600' : 'text-green-600'}`}>
                      ${forecast.budget_forecast.budget_remaining.toFixed(0)}
                    </span>
                  </div>
                  {forecast.budget_forecast.will_run_out_of_budget && (
                    <div className="mt-2 p-2 bg-red-50 rounded border border-red-200">
                      <p className="text-red-700 text-xs font-semibold">⚠️ Budget will be exhausted - action required</p>
                    </div>
                  )}
                </div>
              </div>
            )}

            {/* Benchmark Comparison */}
            {benchmark && (
              <div className="bg-white p-4 rounded-lg shadow">
                <h3 className="font-bold text-gray-900 mb-3">📈 Industry Benchmark</h3>
                <div className="space-y-2 text-sm">
                  <div className="flex justify-between">
                    <span className="text-gray-600">Your Budget vs Industry</span>
                    <span className={`font-semibold ${benchmark.comparison_vs_industry.budget.variance_pct > 0 ? 'text-orange-600' : 'text-green-600'}`}>
                      {benchmark.comparison_vs_industry.budget.variance_pct > 0 ? '+' : ''}{benchmark.comparison_vs_industry.budget.variance_pct}%
                    </span>
                  </div>
                  <div className="flex justify-between">
                    <span className="text-gray-600">Success Probability</span>
                    <span className="font-semibold">{benchmark.success_probability}</span>
                  </div>
                </div>
              </div>
            )}

            {/* Pending Decisions */}
            {selectedProject.pending_decisions && selectedProject.pending_decisions.length > 0 && (
              <div className="bg-white p-4 rounded-lg shadow">
                <h3 className="font-bold text-gray-900 mb-3">🤖 Pending AI Decisions ({selectedProject.pending_decisions.length})</h3>
                <div className="space-y-2">
                  {selectedProject.pending_decisions.map((decision: APEDecision) => (
                    <div key={decision.decision_id} className="flex justify-between items-center p-2 bg-blue-50 rounded">
                      <div>
                        <p className="font-semibold text-sm">{decision.type}</p>
                        <p className="text-xs text-gray-600">
                          Confidence: {(decision.confidence * 100).toFixed(0)}%
                        </p>
                      </div>
                      <button
                        onClick={() => handleExecuteDecision(decision.decision_id)}
                        className="px-3 py-1 bg-blue-600 text-white text-xs rounded hover:bg-blue-700 transition"
                      >
                        Execute
                      </button>
                    </div>
                  ))}
                </div>
              </div>
            )}

            {/* Next Recommendation */}
            {selectedProject.next_recommendation && (
              <div className="bg-gradient-to-r from-blue-500 to-purple-600 text-white p-4 rounded-lg shadow">
                <h3 className="font-bold mb-2">💡 AI Recommendation</h3>
                <p className="text-sm mb-3">{selectedProject.next_recommendation.reasoning}</p>
                {selectedProject.next_recommendation.options && (
                  <div className="space-y-2">
                    {selectedProject.next_recommendation.options.map((option: any, idx: number) => (
                      <div key={idx} className="text-xs bg-white bg-opacity-20 p-2 rounded">
                        <p className="font-semibold">{option.option}</p>
                        <p className="text-xs text-gray-100">{option.impact}</p>
                      </div>
                    ))}
                  </div>
                )}
              </div>
            )}
          </div>
        )}
      </div>

      {/* Footer Info */}
      <div className="bg-blue-50 p-4 rounded-lg border border-blue-200">
        <p className="text-sm text-blue-900">
          <strong>💡 Tip:</strong> APE Autopilot runs continuously. Decisions with confidence &gt; threshold are auto-executed.
          High-confidence decisions require no human approval. Enable APE on each project to get started.
        </p>
      </div>
    </div>
  )
}

export default ProjectsAutopilotDashboard
