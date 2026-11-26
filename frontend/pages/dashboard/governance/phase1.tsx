/**
 * Phase 1: Predictive Violations & Self-Enforcing Rules
 * 90-day violation forecasting with real-time compliance verification
 */

import React, { useState, useEffect } from "react";
import { rpcPredictViolations90Days, rpcGetComplianceScore } from "../../../../backend/lib/governance-phase1-rpcs";

export default function Phase1Dashboard() {
  const [violations, setViolations] = useState([]);
  const [score, setScore] = useState(null);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    const loadData = async () => {
      try {
        const tenantId = ""; // Get from context
        const companyId = ""; // Get from context
        
        const violationResult = await rpcPredictViolations90Days(tenantId, companyId);
        const scoreResult = await rpcGetComplianceScore(tenantId, companyId);
        
        setViolations(violationResult.predictions || []);
        setScore(scoreResult.scorecard || null);
      } catch (error) {
        console.error("Error loading data:", error);
      } finally {
        setLoading(false);
      }
    };

    loadData();
  }, []);

  if (loading) return <div>Loading...</div>;

  return (
    <div className="min-h-screen bg-gray-50 p-8">
      <h1 className="text-4xl font-bold mb-8">🔮 Phase 1: Predictive Violations</h1>

      {/* Compliance Score */}
      <div className="bg-white p-8 rounded-lg shadow-md mb-8">
        <h2 className="text-2xl font-bold mb-4">Compliance Score</h2>
        {score && (
          <div className="grid grid-cols-4 gap-4">
            <div className="text-center">
              <div className="text-4xl font-bold text-blue-600">{score.overallScore}</div>
              <p className="text-gray-600">Overall</p>
            </div>
            <div className="text-center">
              <div className="text-4xl font-bold text-green-600">{score.regulatoryScore}</div>
              <p className="text-gray-600">Regulatory</p>
            </div>
            <div className="text-center">
              <div className="text-4xl font-bold text-purple-600">{score.auditReadiness}</div>
              <p className="text-gray-600">Audit Ready</p>
            </div>
            <div className="text-center">
              <div className="text-4xl font-bold text-orange-600">{score.violationPrevention}</div>
              <p className="text-gray-600">Prevention</p>
            </div>
          </div>
        )}
      </div>

      {/* 90-Day Violations Forecast */}
      <div className="bg-white p-8 rounded-lg shadow-md">
        <h2 className="text-2xl font-bold mb-4">90-Day Violations Forecast</h2>
        {violations.length === 0 ? (
          <p className="text-gray-600">No violations predicted for the next 90 days. Great job!</p>
        ) : (
          <div className="space-y-4">
            {violations.map((v, idx) => (
              <div key={idx} className="border border-gray-200 p-4 rounded-lg">
                <div className="flex justify-between items-start">
                  <div>
                    <h3 className="font-bold text-gray-900">{v.violationType}</h3>
                    <p className="text-gray-600 text-sm mt-1">{v.description}</p>
                  </div>
                  <span className="bg-yellow-100 text-yellow-800 px-3 py-1 rounded-full text-sm font-semibold">
                    {v.daysAhead} days
                  </span>
                </div>
                <div className="mt-3 grid grid-cols-3 gap-4 text-sm">
                  <div>Confidence: {v.confidenceScore}%</div>
                  <div>Cost: ${v.estimatedCost}</div>
                  <div>Actions: {v.preventionActions?.length || 0}</div>
                </div>
              </div>
            ))}
          </div>
        )}
      </div>
    </div>
  );
}
