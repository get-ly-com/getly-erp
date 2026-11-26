import { useCallback, useEffect, useState } from 'react';

export interface ComplianceScore {
  score: number;
  violations: number;
  predicted_violations_90d: number;
  audit_readiness: number;
  last_updated: string;
}

export interface Partner {
  id: string;
  name: string;
  industry: string;
  country: string;
  compliance_score: number;
  status: 'compliant' | 'at_risk' | 'non_compliant';
  blocked: boolean;
}

export interface ViolationPrediction {
  id: string;
  regulation: string;
  confidence: number;
  predicted_date: string;
  prevention_action: string;
  severity: 'low' | 'medium' | 'high' | 'critical';
}

export interface InsurancePolicy {
  id: string;
  tier: string;
  status: string;
  monthly_base: number;
  coverage_amount: number;
  revenue_this_month: number;
  penalties_prevented: number;
}

export interface RevenueMetric {
  violations_prevented: number;
  audit_savings: number;
  penalties_avoided: number;
  total_revenue: number;
  period: string;
}

export const useGovernanceAPI = () => {
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const fetchComplianceScore = useCallback(
    async (tenantId: string): Promise<ComplianceScore | null> => {
      setLoading(true);
      try {
        const res = await fetch(
          `/api/governance/phase1/compliance-score?tenant=${tenantId}`
        );
        if (!res.ok) throw new Error('Failed to fetch compliance score');
        const data = await res.json();
        setError(null);
        return data;
      } catch (err) {
        setError(err instanceof Error ? err.message : 'Unknown error');
        return null;
      } finally {
        setLoading(false);
      }
    },
    []
  );

  const predictViolations = useCallback(
    async (tenantId: string): Promise<ViolationPrediction[]> => {
      setLoading(true);
      try {
        const res = await fetch(
          `/api/governance/phase1/predict?tenant=${tenantId}`
        );
        if (!res.ok) throw new Error('Failed to predict violations');
        const data = await res.json();
        setError(null);
        return data;
      } catch (err) {
        setError(err instanceof Error ? err.message : 'Unknown error');
        return [];
      } finally {
        setLoading(false);
      }
    },
    []
  );

  const fetchEcosystemPartners = useCallback(
    async (tenantId: string): Promise<Partner[]> => {
      setLoading(true);
      try {
        const res = await fetch(
          `/api/governance/phase2/partners?tenant=${tenantId}`
        );
        if (!res.ok) throw new Error('Failed to fetch partners');
        const data = await res.json();
        setError(null);
        return data;
      } catch (err) {
        setError(err instanceof Error ? err.message : 'Unknown error');
        return [];
      } finally {
        setLoading(false);
      }
    },
    []
  );

  const fetchInsurancePolicy = useCallback(
    async (tenantId: string): Promise<InsurancePolicy | null> => {
      setLoading(true);
      try {
        const res = await fetch(
          `/api/governance/phase4/insurance?tenant=${tenantId}`
        );
        if (!res.ok) throw new Error('Failed to fetch insurance');
        const data = await res.json();
        setError(null);
        return data;
      } catch (err) {
        setError(err instanceof Error ? err.message : 'Unknown error');
        return null;
      } finally {
        setLoading(false);
      }
    },
    []
  );

  const fetchRevenueMetrics = useCallback(
    async (tenantId: string): Promise<RevenueMetric | null> => {
      setLoading(true);
      try {
        const res = await fetch(
          `/api/governance/phase4/revenue?tenant=${tenantId}`
        );
        if (!res.ok) throw new Error('Failed to fetch revenue');
        const data = await res.json();
        setError(null);
        return data;
      } catch (err) {
        setError(err instanceof Error ? err.message : 'Unknown error');
        return null;
      } finally {
        setLoading(false);
      }
    },
    []
  );

  return {
    loading,
    error,
    fetchComplianceScore,
    predictViolations,
    fetchEcosystemPartners,
    fetchInsurancePolicy,
    fetchRevenueMetrics,
  };
};
