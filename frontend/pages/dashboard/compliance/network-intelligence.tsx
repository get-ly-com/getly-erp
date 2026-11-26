/**
 * Dashboard: Network Intelligence Module
 * URL: /dashboard/compliance/network-intelligence
 * Shows patterns from 1,000+ businesses, success rates, and audit outcomes
 */

import { useState, useEffect } from 'react'
import { useRouter } from 'next/router'
import Head from 'next/head'

interface Pattern {
  pattern_id: string
  pattern_type: string
  country: string
  industry: string
  success_rate: number
  total_cases: number
  companies_using_pattern?: number
  recommended?: boolean
}

interface Prediction {
  country: string
  predicted_change: string
  probability: number
  affected_companies: number
  impact_severity: string
  recommended_preparation: string
}

interface NetworkStats {
  total_patterns: number
  total_audit_logs: number
  average_success_rate: number
  countries_covered: number
  industries_covered: number
  model_version: string
  last_training: string
}

export default function NetworkIntelligence() {
  const router = useRouter()
  const [loading, setLoading] = useState(true)
  const [activeTab, setActiveTab] = useState<'patterns' | 'predictions' | 'analytics' | 'learning'>('patterns')

  // Pattern Explorer State
  const [patterns, setPatterns] = useState<Pattern[]>([])
  const [filterCountry, setFilterCountry] = useState('')
  const [filterIndustry, setFilterIndustry] = useState('')

  // Predictions State
  const [predictions, setPredictions] = useState<Prediction[]>([])
  const [predictionCountry, setPredictionCountry] = useState('')

  // Analytics State
  const [stats, setStats] = useState<NetworkStats | null>(null)
  const [topPatterns, setTopPatterns] = useState<Pattern[]>([])

  // Audit logs (learning feed)
  const [auditLogs, setAuditLogs] = useState<any[]>([])

  useEffect(() => {
    loadData()
  }, [])

  const loadData = async () => {
    try {
      setLoading(true)

      // Load network insights
      const insightsRes = await fetch('/api/compliance/network-insights')
      const insightsData = await insightsRes.json()
      if (insightsData.success) {
        setPatterns(insightsData.insights)
      }

      // Load statistics
      const statsRes = await fetch('/api/compliance/network-insights?type=statistics')
      const statsData = await statsRes.json()
      if (statsData.success) {
        setStats(statsData.statistics)
      }

      setLoading(false)
    } catch (error) {
      console.error('Failed to load network intelligence:', error)
      setLoading(false)
    }
  }

  const loadPredictions = async () => {
    if (!predictionCountry) return
    try {
      const res = await fetch(
        `/api/compliance/network-insights?type=predictions&country=${predictionCountry}`
      )
      const data = await res.json()
      if (data.success) {
        setPredictions(data.predictions)
      }
    } catch (error) {
      console.error('Failed to load predictions:', error)
    }
  }

  const loadTopPatterns = async () => {
    if (!filterCountry || !filterIndustry) return
    try {
      const res = await fetch(
        `/api/compliance/network-insights?type=top_patterns&country=${filterCountry}&industry=${filterIndustry}&limit=10`
      )
      const data = await res.json()
      if (data.success) {
        setTopPatterns(data.patterns)
      }
    } catch (error) {
      console.error('Failed to load top patterns:', error)
    }
  }

  if (loading) {
    return (
      <div className="flex items-center justify-center min-h-screen">
        <div className="text-center">
          <div className="animate-spin rounded-full h-12 w-12 border-b-2 border-blue-500 mx-auto"></div>
          <p className="mt-4 text-gray-600">Loading Network Intelligence...</p>
        </div>
      </div>
    )
  }

  return (
    <>
      <Head>
        <title>Network Intelligence - Compliance</title>
      </Head>

      <div className="min-h-screen bg-gray-50">
        {/* Header */}
        <div className="bg-white border-b border-gray-200">
          <div className="max-w-7xl mx-auto px-4 sm:px-6 lg:px-8 py-6">
            <div className="flex justify-between items-start">
              <div>
                <h1 className="text-3xl font-bold text-gray-900">Network Intelligence</h1>
                <p className="mt-2 text-gray-600">
                  Learn compliance patterns from 1,000+ businesses across your network
                </p>
              </div>
              {stats && (
                <div className="text-right">
                  <div className="text-2xl font-bold text-green-600">
                    {(stats.average_success_rate * 100).toFixed(1)}%
                  </div>
                  <div className="text-sm text-gray-600">Network Success Rate</div>
                </div>
              )}
            </div>
          </div>
        </div>

        {/* Tab Navigation */}
        <div className="bg-white border-b border-gray-200">
          <div className="max-w-7xl mx-auto px-4 sm:px-6 lg:px-8">
            <nav className="flex space-x-8" aria-label="Tabs">
              {['patterns', 'predictions', 'analytics', 'learning'].map((tab) => (
                <button
                  key={tab}
                  onClick={() => setActiveTab(tab as any)}
                  className={`py-4 px-1 border-b-2 font-medium text-sm capitalize ${
                    activeTab === tab
                      ? 'border-blue-500 text-blue-600'
                      : 'border-transparent text-gray-500 hover:text-gray-700 hover:border-gray-300'
                  }`}
                >
                  {tab === 'learning' ? 'Learning Feed' : tab.charAt(0).toUpperCase() + tab.slice(1)}
                </button>
              ))}
            </nav>
          </div>
        </div>

        {/* Content */}
        <div className="max-w-7xl mx-auto px-4 sm:px-6 lg:px-8 py-8">
          {/* Patterns Tab */}
          {activeTab === 'patterns' && (
            <div className="space-y-6">
              <div className="bg-white rounded-lg shadow p-6">
                <h2 className="text-lg font-semibold mb-4">Pattern Explorer</h2>

                <div className="grid grid-cols-1 md:grid-cols-2 gap-4 mb-6">
                  <input
                    type="text"
                    placeholder="Filter by country (e.g., US, UK, UAE)"
                    value={filterCountry}
                    onChange={(e) => setFilterCountry(e.target.value)}
                    className="px-4 py-2 border border-gray-300 rounded-lg focus:ring-2 focus:ring-blue-500 focus:border-transparent"
                  />
                  <input
                    type="text"
                    placeholder="Filter by industry (e.g., ecommerce, software)"
                    value={filterIndustry}
                    onChange={(e) => setFilterIndustry(e.target.value)}
                    className="px-4 py-2 border border-gray-300 rounded-lg focus:ring-2 focus:ring-blue-500 focus:border-transparent"
                  />
                </div>

                <button
                  onClick={loadTopPatterns}
                  disabled={!filterCountry || !filterIndustry}
                  className="mb-6 px-4 py-2 bg-blue-500 text-white rounded-lg hover:bg-blue-600 disabled:bg-gray-400 disabled:cursor-not-allowed"
                >
                  Search Patterns
                </button>

                {/* Patterns Grid */}
                {topPatterns.length > 0 ? (
                  <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
                    {topPatterns.map((pattern) => (
                      <div
                        key={pattern.pattern_id}
                        className="border border-gray-200 rounded-lg p-4 hover:shadow-lg transition"
                      >
                        <div className="flex justify-between items-start mb-2">
                          <div>
                            <span className="inline-block bg-blue-100 text-blue-800 text-xs px-2 py-1 rounded mb-2">
                              {pattern.pattern_type}
                            </span>
                            {pattern.recommended && (
                              <span className="ml-2 inline-block bg-green-100 text-green-800 text-xs px-2 py-1 rounded">
                                Recommended
                              </span>
                            )}
                          </div>
                        </div>
                        <div className="mt-3 space-y-2">
                          <div className="flex justify-between text-sm">
                            <span className="text-gray-600">Success Rate:</span>
                            <span className="font-semibold text-green-600">
                              {(pattern.success_rate * 100).toFixed(1)}%
                            </span>
                          </div>
                          <div className="flex justify-between text-sm">
                            <span className="text-gray-600">Cases:</span>
                            <span className="font-semibold">{pattern.total_cases}</span>
                          </div>
                          {pattern.companies_using_pattern && (
                            <div className="flex justify-between text-sm">
                              <span className="text-gray-600">Companies Using:</span>
                              <span className="font-semibold">{pattern.companies_using_pattern}</span>
                            </div>
                          )}
                        </div>
                      </div>
                    ))}
                  </div>
                ) : filterCountry && filterIndustry ? (
                  <div className="text-center py-8 text-gray-500">
                    No patterns found for this combination
                  </div>
                ) : (
                  <div className="text-center py-8 text-gray-500">
                    Select country and industry to view patterns
                  </div>
                )}
              </div>
            </div>
          )}

          {/* Predictions Tab */}
          {activeTab === 'predictions' && (
            <div className="space-y-6">
              <div className="bg-white rounded-lg shadow p-6">
                <h2 className="text-lg font-semibold mb-4">90-Day Regulatory Forecast</h2>

                <div className="mb-6">
                  <label className="block text-sm font-medium text-gray-700 mb-2">
                    Select Country
                  </label>
                  <div className="flex gap-2">
                    <input
                      type="text"
                      placeholder="Enter country code (e.g., US, UK)"
                      value={predictionCountry}
                      onChange={(e) => setPredictionCountry(e.target.value.toUpperCase())}
                      className="flex-1 px-4 py-2 border border-gray-300 rounded-lg focus:ring-2 focus:ring-blue-500 focus:border-transparent"
                    />
                    <button
                      onClick={loadPredictions}
                      disabled={!predictionCountry}
                      className="px-6 py-2 bg-blue-500 text-white rounded-lg hover:bg-blue-600 disabled:bg-gray-400 disabled:cursor-not-allowed"
                    >
                      Load Forecast
                    </button>
                  </div>
                </div>

                {predictions.length > 0 ? (
                  <div className="space-y-4">
                    {predictions.map((pred, idx) => (
                      <div
                        key={idx}
                        className="border-l-4 border-orange-500 bg-orange-50 p-4 rounded"
                      >
                        <div className="flex justify-between items-start mb-2">
                          <div>
                            <h3 className="font-semibold text-gray-900">{pred.predicted_change}</h3>
                            <span className={`inline-block mt-1 text-xs px-2 py-1 rounded ${
                              pred.impact_severity === 'high'
                                ? 'bg-red-100 text-red-800'
                                : pred.impact_severity === 'medium'
                                ? 'bg-yellow-100 text-yellow-800'
                                : 'bg-green-100 text-green-800'
                            }`}>
                              {pred.impact_severity.toUpperCase()} IMPACT
                            </span>
                          </div>
                          <div className="text-right">
                            <div className="text-2xl font-bold text-orange-600">
                              {(pred.probability * 100).toFixed(0)}%
                            </div>
                            <div className="text-xs text-gray-600">Probability</div>
                          </div>
                        </div>
                        <div className="mt-3 grid grid-cols-2 gap-4 text-sm">
                          <div>
                            <span className="text-gray-600">Affected Companies:</span>
                            <div className="font-semibold">{pred.affected_companies}</div>
                          </div>
                          <div>
                            <span className="text-gray-600">Preparation:</span>
                            <div className="font-semibold">{pred.recommended_preparation}</div>
                          </div>
                        </div>
                      </div>
                    ))}
                  </div>
                ) : predictionCountry ? (
                  <div className="text-center py-8 text-gray-500">
                    No predictions available yet
                  </div>
                ) : (
                  <div className="text-center py-8 text-gray-500">
                    Enter a country to view predictions
                  </div>
                )}
              </div>
            </div>
          )}

          {/* Analytics Tab */}
          {activeTab === 'analytics' && stats && (
            <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-4">
              <div className="bg-white rounded-lg shadow p-6">
                <div className="text-gray-600 text-sm font-medium">Total Patterns</div>
                <div className="text-3xl font-bold text-gray-900 mt-2">{stats.total_patterns}</div>
                <p className="text-xs text-gray-500 mt-2">Network patterns tracked</p>
              </div>

              <div className="bg-white rounded-lg shadow p-6">
                <div className="text-gray-600 text-sm font-medium">Audit Logs</div>
                <div className="text-3xl font-bold text-gray-900 mt-2">{stats.total_audit_logs}</div>
                <p className="text-xs text-gray-500 mt-2">Audit outcomes recorded</p>
              </div>

              <div className="bg-white rounded-lg shadow p-6">
                <div className="text-gray-600 text-sm font-medium">Success Rate</div>
                <div className="text-3xl font-bold text-green-600 mt-2">
                  {(stats.average_success_rate * 100).toFixed(1)}%
                </div>
                <p className="text-xs text-gray-500 mt-2">Network average</p>
              </div>

              <div className="bg-white rounded-lg shadow p-6">
                <div className="text-gray-600 text-sm font-medium">Countries Covered</div>
                <div className="text-3xl font-bold text-gray-900 mt-2">{stats.countries_covered}</div>
                <p className="text-xs text-gray-500 mt-2">Jurisdictions analyzed</p>
              </div>

              <div className="bg-white rounded-lg shadow p-6">
                <div className="text-gray-600 text-sm font-medium">Industries Covered</div>
                <div className="text-3xl font-bold text-gray-900 mt-2">{stats.industries_covered}</div>
                <p className="text-xs text-gray-500 mt-2">Industry sectors</p>
              </div>

              <div className="bg-white rounded-lg shadow p-6">
                <div className="text-gray-600 text-sm font-medium">Model Version</div>
                <div className="text-lg font-bold text-gray-900 mt-2">{stats.model_version}</div>
                <p className="text-xs text-gray-500 mt-2">Last trained: {new Date(stats.last_training).toLocaleDateString()}</p>
              </div>
            </div>
          )}

          {/* Learning Feed Tab */}
          {activeTab === 'learning' && (
            <div className="bg-white rounded-lg shadow p-6">
              <h2 className="text-lg font-semibold mb-4">Real-Time Learning Feed</h2>
              <p className="text-gray-600 mb-4">
                Watch how the network learns from audit outcomes and improves predictions in real-time
              </p>
              <div className="text-center py-8 text-gray-500">
                <p>Audit outcomes will appear here as companies complete audits</p>
                <p className="text-sm mt-2">The network automatically updates predictions based on new data</p>
              </div>
            </div>
          )}
        </div>
      </div>
    </>
  )
}
