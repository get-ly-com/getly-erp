'use client';

import React, { useState, useEffect } from 'react';
import { ChevronRight, Zap, TrendingUp, AlertTriangle, CheckCircle } from 'lucide-react';

interface AiCopilotInsight {
  industryId: number;
  countryCode: string;
  predictions: any[];
  recommendations: string[];
  tokensUsed: number;
}

interface RegulatoryForecast {
  industry: string;
  country: string;
  windowStart: string;
  windowEnd: string;
  predictedChanges: any[];
  keyRisks: string[];
  recommendedActions: string[];
  confidence: number;
}

export default function GovernancePhase3Dashboard() {
  const [loading, setLoading] = useState(false);
  const [copilotRunning, setCopilotRunning] = useState(false);
  const [industryId, setIndustryId] = useState(1);
  const [countryCode, setCountryCode] = useState('US');
  const [insights, setInsights] = useState<AiCopilotInsight[]>([]);
  const [forecast, setForecast] = useState<RegulatoryForecast | null>(null);

  const runCopilot = async () => {
    setCopilotRunning(true);
    try {
      const response = await fetch('/api/governance/phase3/copilot', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          action: 'run',
          industryId,
          countryCode
        })
      });
      const data = await response.json();
      if (data.success) {
        // Fetch updated insights
        await loadInsights();
        await loadForecast();
      }
    } finally {
      setCopilotRunning(false);
    }
  };

  const loadInsights = async () => {
    setLoading(true);
    try {
      const response = await fetch(
        `/api/governance/phase3/copilot?industryId=${industryId}&countryCode=${countryCode}`
      );
      const data = await response.json();
      if (data.success) {
        setInsights(data.data || []);
      }
    } finally {
      setLoading(false);
    }
  };

  const loadForecast = async () => {
    try {
      const response = await fetch(
        `/api/governance/phase3/forecast?industryId=${industryId}&countryCode=${countryCode}`
      );
      const data = await response.json();
      if (data.success) {
        setForecast(data.data);
      }
    } catch (error) {
      console.error('Failed to load forecast:', error);
    }
  };

  useEffect(() => {
    loadInsights();
    loadForecast();
  }, [industryId, countryCode]);

  return (
    <div className="p-8 bg-gray-50 min-h-screen">
      {/* Header */}
      <div className="mb-8">
        <h1 className="text-3xl font-bold text-gray-900 mb-2">Phase 3: AI Co-Pilot Governance</h1>
        <p className="text-gray-600">Autonomous regulatory intelligence for 1,350 industries × 189 countries</p>
      </div>

      {/* Controls */}
      <div className="bg-white rounded-lg shadow p-6 mb-8">
        <div className="grid grid-cols-1 md:grid-cols-4 gap-4">
          <div>
            <label className="block text-sm font-medium text-gray-700 mb-2">Industry</label>
            <select
              value={industryId}
              onChange={(e) => setIndustryId(Number(e.target.value))}
              className="w-full px-3 py-2 border border-gray-300 rounded-md"
            >
              <option value={1}>Construction</option>
              <option value={2}>Healthcare</option>
              <option value={3}>Financial Services</option>
              <option value={4}>Retail</option>
              <option value={5}>Manufacturing</option>
              <option value={6}>Technology</option>
              <option value={7}>Real Estate</option>
              <option value={8}>Energy</option>
            </select>
          </div>

          <div>
            <label className="block text-sm font-medium text-gray-700 mb-2">Country</label>
            <select
              value={countryCode}
              onChange={(e) => setCountryCode(e.target.value)}
              className="w-full px-3 py-2 border border-gray-300 rounded-md"
            >
              <option value="US">United States</option>
              <option value="GB">United Kingdom</option>
              <option value="AE">UAE</option>
              <option value="SG">Singapore</option>
              <option value="AU">Australia</option>
              <option value="CA">Canada</option>
              <option value="DE">Germany</option>
              <option value="FR">France</option>
              <option value="JP">Japan</option>
              <option value="IN">India</option>
            </select>
          </div>

          <div className="flex items-end">
            <button
              onClick={runCopilot}
              disabled={copilotRunning}
              className="w-full bg-blue-600 hover:bg-blue-700 disabled:bg-gray-400 text-white px-4 py-2 rounded-md flex items-center justify-center gap-2"
            >
              <Zap size={18} />
              {copilotRunning ? 'Running...' : 'Run AI Copilot'}
            </button>
          </div>

          <div className="flex items-end">
            <button
              onClick={loadInsights}
              className="w-full bg-gray-200 hover:bg-gray-300 text-gray-900 px-4 py-2 rounded-md"
            >
              Refresh
            </button>
          </div>
        </div>
      </div>

      {/* 90-Day Regulatory Forecast */}
      {forecast && (
        <div className="bg-white rounded-lg shadow p-6 mb-8">
          <div className="flex items-center gap-2 mb-4">
            <TrendingUp className="text-purple-600" size={24} />
            <h2 className="text-xl font-bold">90-Day Regulatory Forecast</h2>
            <span className="ml-auto text-sm text-gray-600">
              {forecast.windowStart} to {forecast.windowEnd}
            </span>
          </div>

          <div className="mb-6 p-4 bg-purple-50 rounded-lg">
            <div className="flex items-center gap-2 mb-2">
              <span className="text-sm font-medium">Confidence Level:</span>
              <div className="w-32 bg-gray-200 rounded h-2">
                <div
                  className="bg-purple-600 h-2 rounded"
                  style={{ width: `${forecast.confidence * 100}%` }}
                />
              </div>
              <span className="text-sm font-bold">{Math.round(forecast.confidence * 100)}%</span>
            </div>
          </div>

          {forecast.predictedChanges?.length > 0 && (
            <div className="mb-6">
              <h3 className="font-semibold mb-3">Predicted Regulatory Changes</h3>
              <div className="space-y-3">
                {forecast.predictedChanges.slice(0, 5).map((change, i) => (
                  <div key={i} className="border-l-4 border-orange-400 pl-4 py-2">
                    <p className="font-medium">{change.title}</p>
                    <p className="text-sm text-gray-600">{change.description}</p>
                    <div className="flex gap-4 mt-2 text-sm">
                      <span>📅 {change.implementation_date}</span>
                      <span>🏢 {change.affected_companies} companies</span>
                      <span>💰 ${change.estimated_cost_usd?.toLocaleString()}</span>
                    </div>
                  </div>
                ))}
              </div>
            </div>
          )}

          {forecast.keyRisks?.length > 0 && (
            <div className="mb-6">
              <h3 className="font-semibold mb-3 flex items-center gap-2">
                <AlertTriangle size={18} className="text-red-500" />
                Key Risks Identified
              </h3>
              <ul className="space-y-2">
                {forecast.keyRisks.map((risk, i) => (
                  <li key={i} className="text-sm text-gray-700 flex gap-2">
                    <span>⚠️</span> {risk}
                  </li>
                ))}
              </ul>
            </div>
          )}

          {forecast.recommendedActions?.length > 0 && (
            <div>
              <h3 className="font-semibold mb-3 flex items-center gap-2">
                <CheckCircle size={18} className="text-green-500" />
                Recommended Actions
              </h3>
              <ul className="space-y-2">
                {forecast.recommendedActions.map((action, i) => (
                  <li key={i} className="text-sm text-gray-700 flex gap-2">
                    <span>✓</span> {action}
                  </li>
                ))}
              </ul>
            </div>
          )}
        </div>
      )}

      {/* Recent AI Insights */}
      <div className="bg-white rounded-lg shadow p-6">
        <h2 className="text-xl font-bold mb-4">Recent AI Insights</h2>
        {loading ? (
          <p className="text-gray-600">Loading insights...</p>
        ) : insights.length === 0 ? (
          <p className="text-gray-600">No insights yet. Run the AI copilot to generate predictions.</p>
        ) : (
          <div className="space-y-4">
            {insights.map((insight, i) => (
              <div key={i} className="border rounded-lg p-4 hover:bg-gray-50">
                <div className="flex justify-between items-start mb-3">
                  <div>
                    <p className="font-semibold">Industry {insight.industryId} - {insight.countryCode}</p>
                    <p className="text-sm text-gray-600">{insight.predictions.length} predictions</p>
                  </div>
                  <span className="text-xs bg-blue-100 text-blue-800 px-2 py-1 rounded">
                    Tokens: {insight.tokensUsed}
                  </span>
                </div>
                <div className="space-y-2">
                  {insight.recommendations.slice(0, 3).map((rec, j) => (
                    <p key={j} className="text-sm text-gray-700 flex gap-2">
                      <ChevronRight size={16} /> {rec}
                    </p>
                  ))}
                </div>
              </div>
            ))}
          </div>
        )}
      </div>
    </div>
  );
}
