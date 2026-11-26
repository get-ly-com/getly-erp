'use client';

import { useEffect, useState } from 'react';
import { supabase } from '@/lib/supabase';
import { CircularProgressbar, buildStyles } from 'react-circular-progressbar';
import 'react-circular-progressbar/dist/styles.css';

interface RiskCategory {
  category: string;
  score: number;
  trend: 'up' | 'down' | 'stable';
}

interface PredictedViolation {
  id: string;
  title: string;
  category: string;
  days_until_critical: number;
  penalty: number;
  action_required: string;
  evidence_submitted: number;
  evidence_required: number;
  auto_remediate_available: boolean;
  confidence: number;
}

interface ComplianceEvidence {
  id: string;
  document_type: string;
  status: 'submitted' | 'pending' | 'approved';
  submission_date: string;
  expiry_date: string;
}

interface InsuranceOption {
  id: string;
  type: string;
  coverage: string;
  annual_cost: number;
  risk_reduction: number;
  recommended: boolean;
}

interface PageComplianceState {
  riskScores: RiskCategory[];
  violations: PredictedViolation[];
  evidence: ComplianceEvidence[];
  insurance: InsuranceOption[];
  remediationModal: { visible: boolean; violationId: string | null };
  remediationInProgress: boolean;
  loading: boolean;
  error: string | null;
}

export default function PageCompliance() {
  const [state, setState] = useState<PageComplianceState>({
    riskScores: [],
    violations: [],
    evidence: [],
    insurance: [],
    remediationModal: { visible: false, violationId: null },
    remediationInProgress: false,
    loading: true,
    error: null,
  });

  const fetchComplianceData = async () => {
    try {
      const { data: risksData, error: risksError } = await supabase.rpc('get_compliance_risk_scores');
      if (risksError) throw risksError;

      const { data: violationsData, error: violationsError } = await supabase.rpc('predict_violations', { p_days: 90 });
      if (violationsError) throw violationsError;

      const { data: evidenceData, error: evidenceError } = await supabase.rpc('get_compliance_evidence');
      if (evidenceError) throw evidenceError;

      const { data: insuranceData, error: insuranceError } = await supabase.rpc('get_insurance_opportunities');
      if (insuranceError) throw insuranceError;

      setState(prev => ({
        ...prev,
        riskScores: risksData || [],
        violations: (violationsData || []).sort((a: any, b: any) => a.days_until_critical - b.days_until_critical),
        evidence: evidenceData || [],
        insurance: insuranceData || [],
        loading: false,
      }));
    } catch (err) {
      setState(prev => ({
        ...prev,
        error: err instanceof Error ? err.message : 'Failed to fetch compliance data',
        loading: false,
      }));
    }
  };

  useEffect(() => {
    fetchComplianceData();

    // Real-time subscription
    const channel = supabase
      .channel('compliance-updates')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'compliance_violations' }, fetchComplianceData)
      .subscribe();

    return () => {
      channel.unsubscribe();
    };
  }, []);

  const handleAutoRemediate = async (violationId: string) => {
    setState(prev => ({ ...prev, remediationInProgress: true }));
    try {
      const { error } = await supabase.rpc('auto_remediate_violation', { p_violation_id: violationId });
      if (error) throw error;

      setState(prev => ({
        ...prev,
        remediationModal: { visible: false, violationId: null },
        remediationInProgress: false,
      }));

      fetchComplianceData();
    } catch (err) {
      setState(prev => ({
        ...prev,
        error: err instanceof Error ? err.message : 'Failed to remediate violation',
        remediationInProgress: false,
      }));
    }
  };

  if (state.loading) {
    return (
      <div className="min-h-screen bg-gradient-to-br from-slate-900 via-slate-800 to-slate-900 dark:bg-slate-950 p-6 flex items-center justify-center">
        <div className="animate-pulse text-slate-400">Loading compliance data...</div>
      </div>
    );
  }

  const evidenceProgress = state.evidence.filter(e => e.status === 'approved').length;
  const evidenceTotal = state.evidence.length;
  const evidencePercentage = evidenceTotal > 0 ? (evidenceProgress / evidenceTotal) * 100 : 0;

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-slate-800 to-slate-900 dark:bg-slate-950 p-6">
      <div className="max-w-7xl mx-auto space-y-6">
        {/* Header */}
        <div>
          <h1 className="text-4xl font-bold text-white mb-2">Compliance & Violations</h1>
          <p className="text-slate-400">Risk monitoring, violation alerts, and automated remediation</p>
        </div>

        {state.error && (
          <div className="bg-red-500/10 border border-red-500/50 text-red-200 p-4 rounded-lg">
            {state.error}
          </div>
        )}

        {/* Risk Score Dashboard */}
        <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
          <h2 className="text-xl font-bold text-white mb-4">Risk Score Dashboard (0-100)</h2>
          <div className="grid grid-cols-2 md:grid-cols-4 gap-4">
            {state.riskScores.map((risk, idx) => (
              <div key={idx} className="text-center">
                <div style={{ width: 100, height: 100, margin: '0 auto' }}>
                  <CircularProgressbar
                    value={risk.score}
                    text={`${risk.score}`}
                    styles={buildStyles({
                      rotation: 0.25,
                      strokeLinecap: 'round',
                      textSize: '32px',
                      pathTransitionDuration: 0.5,
                      pathColor:
                        risk.score > 70 ? '#ef4444' :
                        risk.score > 40 ? '#f59e0b' :
                        '#10b981',
                      textColor:
                        risk.score > 70 ? '#fca5a5' :
                        risk.score > 40 ? '#fcd34d' :
                        '#86efac',
                      trailColor: 'rgba(148, 163, 184, 0.2)',
                      backgroundColor: 'rgba(15, 23, 42, 0.5)',
                    })}
                  />
                </div>
                <p className="text-white font-bold mt-2">{risk.category}</p>
                <p className={`text-xs mt-1 ${
                  risk.trend === 'up' ? 'text-red-400' :
                  risk.trend === 'down' ? 'text-green-400' :
                  'text-slate-400'
                }`}>
                  {risk.trend === 'up' ? '📈 Rising' :
                   risk.trend === 'down' ? '📉 Improving' :
                   '➡️ Stable'}
                </p>
              </div>
            ))}
          </div>
        </div>

        {/* Predicted Violations */}
        <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
          <h2 className="text-xl font-bold text-white mb-4">Predicted Violations (Sorted by Urgency)</h2>
          <div className="space-y-3">
            {state.violations.length === 0 ? (
              <p className="text-slate-400 text-center py-6">No violations predicted</p>
            ) : (
              state.violations.map((violation) => {
                const urgencyColor =
                  violation.days_until_critical < 7 ? 'border-red-500/50 bg-red-500/10' :
                  violation.days_until_critical < 30 ? 'border-amber-500/50 bg-amber-500/10' :
                  'border-blue-500/50 bg-blue-500/10';

                const urgencyBadge =
                  violation.days_until_critical < 7 ? 'text-red-300 bg-red-500/20' :
                  violation.days_until_critical < 30 ? 'text-amber-300 bg-amber-500/20' :
                  'text-blue-300 bg-blue-500/20';

                return (
                  <div key={violation.id} className={`p-4 rounded-lg border ${urgencyColor}`}>
                    <div className="flex items-start justify-between mb-3">
                      <div className="flex-1">
                        <h3 className="text-white font-bold mb-1">{violation.title}</h3>
                        <p className="text-slate-300 text-sm">{violation.action_required}</p>
                      </div>
                      <span className={`px-3 py-1 rounded-full text-sm font-bold whitespace-nowrap ml-4 ${urgencyBadge}`}>
                        {violation.days_until_critical} days
                      </span>
                    </div>

                    <div className="grid grid-cols-2 md:grid-cols-4 gap-2 mb-3 text-xs">
                      <div>
                        <p className="text-slate-400">Category</p>
                        <p className="text-white font-semibold">{violation.category}</p>
                      </div>
                      <div>
                        <p className="text-slate-400">Penalty if Late</p>
                        <p className="text-red-400 font-bold">${(violation.penalty / 1000).toFixed(0)}K</p>
                      </div>
                      <div>
                        <p className="text-slate-400">Confidence</p>
                        <p className="text-cyan-400 font-bold">{(violation.confidence * 100).toFixed(0)}%</p>
                      </div>
                      <div>
                        <p className="text-slate-400">Evidence</p>
                        <p className="text-white font-bold">{violation.evidence_submitted}/{violation.evidence_required}</p>
                      </div>
                    </div>

                    {violation.auto_remediate_available && (
                      <button
                        onClick={() => setState(prev => ({
                          ...prev,
                          remediationModal: { visible: true, violationId: violation.id }
                        }))}
                        className="w-full px-3 py-2 bg-green-500/20 hover:bg-green-500/30 text-green-300 rounded-lg font-semibold text-sm transition"
                      >
                        Auto-Remediate (Automated Filing)
                      </button>
                    )}
                  </div>
                );
              })
            )}
          </div>
        </div>

        <div className="grid grid-cols-1 lg:grid-cols-2 gap-6">
          {/* Compliance Evidence Tracker */}
          <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
            <h2 className="text-xl font-bold text-white mb-4">Evidence Tracker</h2>

            <div className="mb-4 p-4 bg-slate-700/30 rounded-lg">
              <div className="flex items-center justify-between mb-2">
                <span className="text-slate-300 font-semibold">{evidenceProgress}/{evidenceTotal} Documents Approved</span>
                <span className={`text-sm font-bold ${evidencePercentage === 100 ? 'text-green-400' : 'text-amber-400'}`}>
                  {evidencePercentage.toFixed(0)}%
                </span>
              </div>
              <div className="w-full bg-slate-600/50 rounded-full h-3">
                <div
                  className={`h-3 rounded-full transition-all ${
                    evidencePercentage === 100 ? 'bg-green-500' : 'bg-amber-500'
                  }`}
                  style={{ width: `${evidencePercentage}%` }}
                />
              </div>
            </div>

            <div className="space-y-2">
              {state.evidence.map((doc) => (
                <div key={doc.id} className="p-3 bg-slate-700/30 rounded border border-slate-600/50">
                  <div className="flex items-center justify-between mb-1">
                    <h4 className="text-white font-semibold text-sm">{doc.document_type}</h4>
                    <span className={`text-xs font-bold px-2 py-1 rounded ${
                      doc.status === 'approved'
                        ? 'bg-green-500/20 text-green-300'
                        : doc.status === 'submitted'
                        ? 'bg-blue-500/20 text-blue-300'
                        : 'bg-amber-500/20 text-amber-300'
                    }`}>
                      {doc.status.charAt(0).toUpperCase() + doc.status.slice(1)}
                    </span>
                  </div>
                  <p className="text-xs text-slate-400">
                    Submitted: {new Date(doc.submission_date).toLocaleDateString()}
                    {doc.expiry_date && ` • Expires: ${new Date(doc.expiry_date).toLocaleDateString()}`}
                  </p>
                </div>
              ))}
            </div>
          </div>

          {/* Insurance Opportunities */}
          <div className="bg-slate-800/50 backdrop-blur border border-slate-700/50 rounded-lg p-6">
            <h2 className="text-xl font-bold text-white mb-4">Insurance Opportunities</h2>
            <div className="space-y-3">
              {state.insurance.map((policy) => (
                <div
                  key={policy.id}
                  className={`p-4 rounded-lg border ${
                    policy.recommended
                      ? 'bg-green-500/10 border-green-500/50'
                      : 'bg-slate-700/30 border-slate-600/50'
                  }`}
                >
                  <div className="flex items-start justify-between mb-2">
                    <div>
                      <h3 className="text-white font-bold">{policy.type}</h3>
                      {policy.recommended && (
                        <span className="text-xs text-green-300 font-semibold">★ Recommended for your industry</span>
                      )}
                    </div>
                    <div className="text-right">
                      <p className="text-2xl font-bold text-cyan-400">${(policy.annual_cost / 1000).toFixed(1)}K</p>
                      <p className="text-xs text-slate-400">/year</p>
                    </div>
                  </div>

                  <p className="text-slate-300 text-sm mb-2">{policy.coverage}</p>

                  <div className="flex items-center justify-between">
                    <span className="text-sm text-slate-400">Risk Reduction</span>
                    <span className="text-sm font-bold text-green-400">{policy.risk_reduction}%</span>
                  </div>

                  <button className="w-full mt-3 px-3 py-2 bg-cyan-500/20 hover:bg-cyan-500/30 text-cyan-300 rounded-lg font-semibold text-sm transition">
                    Learn More
                  </button>
                </div>
              ))}
            </div>
          </div>
        </div>

        {/* Auto-Remediation Modal */}
        {state.remediationModal.visible && (
          <div className="fixed inset-0 bg-black/50 flex items-center justify-center z-50 backdrop-blur-sm">
            <div className="bg-slate-800 rounded-lg border border-slate-700 p-6 max-w-md w-full mx-4">
              <h3 className="text-xl font-bold text-white mb-4">Auto-Remediate Violation</h3>

              <div className="mb-4 p-3 bg-blue-500/10 border border-blue-500/30 rounded-lg">
                <p className="text-sm text-blue-200">
                  Getly will automatically submit required documents and filings on your behalf to your regulatory bodies.
                </p>
              </div>

              <div className="mb-6 p-4 bg-slate-700/30 rounded-lg border border-slate-600/50">
                <h4 className="text-white font-semibold mb-2">What We'll Do:</h4>
                <ul className="space-y-1 text-sm text-slate-300">
                  <li>✓ Compile required documents</li>
                  <li>✓ Sign with your digital certificate</li>
                  <li>✓ Submit to authorities</li>
                  <li>✓ Track confirmation status</li>
                  <li>✓ Archive for audit trail</li>
                </ul>
              </div>

              <div className="flex gap-3">
                <button
                  onClick={() => setState(prev => ({
                    ...prev,
                    remediationModal: { visible: false, violationId: null }
                  }))}
                  className="flex-1 px-4 py-2 bg-slate-700/50 hover:bg-slate-700 text-white rounded-lg font-semibold transition"
                >
                  Cancel
                </button>
                <button
                  onClick={() => {
                    if (state.remediationModal.violationId) {
                      handleAutoRemediate(state.remediationModal.violationId);
                    }
                  }}
                  disabled={state.remediationInProgress}
                  className="flex-1 px-4 py-2 bg-green-500 hover:bg-green-600 disabled:opacity-50 text-white rounded-lg font-semibold transition"
                >
                  {state.remediationInProgress ? 'Processing...' : 'Confirm & File'}
                </button>
              </div>
            </div>
          </div>
        )}
      </div>
    </div>
  );
}
