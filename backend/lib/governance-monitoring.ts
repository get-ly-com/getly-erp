/**
 * Governance OS Monitoring & Observability
 * Tracks all 4 phases: violations, AI runs, revenue, compliance scores
 */

import { createClient } from "@supabase/supabase-js";

const supabase = createClient(
  process.env.SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

interface GovernanceMetrics {
  violations_prevented_today: number;
  ai_agents_running: number;
  compliance_score_avg: number;
  revenue_this_month: number;
  ecosystem_partners_active: number;
  tokens_generated_today: number;
}

export async function collectGovernanceMetrics(): Promise<GovernanceMetrics> {
  try {
    const today = new Date();
    today.setHours(0, 0, 0, 0);

    // Count violations prevented today
    const { count: violations_prevented_today } = await supabase
      .from("governance_penalty_prevention_records")
      .select("*", { count: "exact", head: true })
      .gte("prevented_at", today);

    // Count running AI agents
    const { count: ai_agents_running } = await supabase
      .from("governance_ai_copilot_runs")
      .select("*", { count: "exact", head: true })
      .eq("status", "running");

    // Get average compliance score
    const { data: compliance_scores } = await supabase
      .from("governance_outcome_pricing_metrics")
      .select("compliance_score")
      .gte(
        "created_at",
        new Date(Date.now() - 24 * 60 * 60 * 1000)
      );

    const compliance_score_avg =
      compliance_scores && compliance_scores.length > 0
        ? Math.round(
            compliance_scores.reduce((s, c) => s + (c.compliance_score || 0), 0) /
              compliance_scores.length
          )
        : 100;

    // Get revenue this month
    const monthStart = new Date();
    monthStart.setDate(1);
    monthStart.setHours(0, 0, 0, 0);

    const { data: metrics } = await supabase
      .from("governance_outcome_pricing_metrics")
      .select("total_billed")
      .gte("billing_period_start", monthStart);

    const revenue_this_month =
      metrics?.reduce((sum, m) => sum + (m.total_billed || 0), 0) || 0;

    // Count active ecosystem partners
    const { count: ecosystem_partners_active } = await supabase
      .from("governance_ecosystem_partners")
      .select("*", { count: "exact", head: true })
      .eq("status", "active");

    // Count tokens generated today
    const { count: tokens_generated_today } = await supabase
      .from("governance_compliance_tokens")
      .select("*", { count: "exact", head: true })
      .gte("issued_at", today);

    return {
      violations_prevented_today: violations_prevented_today || 0,
      ai_agents_running: ai_agents_running || 0,
      compliance_score_avg,
      revenue_this_month,
      ecosystem_partners_active: ecosystem_partners_active || 0,
      tokens_generated_today: tokens_generated_today || 0,
    };
  } catch (error) {
    console.error("Error collecting governance metrics:", error);
    return {
      violations_prevented_today: 0,
      ai_agents_running: 0,
      compliance_score_avg: 100,
      revenue_this_month: 0,
      ecosystem_partners_active: 0,
      tokens_generated_today: 0,
    };
  }
}

export async function logGovernanceEvent(
  eventType: string,
  eventData: any,
  severity: "info" | "warning" | "error" = "info"
) {
  try {
    console.log(`[Governance] [${severity.toUpperCase()}] ${eventType}`, eventData);

    // Store in database
    // await supabase.from("governance_logs").insert({
    //   event_type: eventType,
    //   event_data: JSON.stringify(eventData),
    //   severity,
    //   timestamp: new Date(),
    // });
  } catch (error) {
    console.error("Error logging governance event:", error);
  }
}

export async function setupHealthCheck() {
  return async () => {
    try {
      // Check database connectivity
      const { data: test } = await supabase
        .from("governance_regulations")
        .select("id")
        .limit(1);

      if (!test) throw new Error("Database query failed");

      // Collect metrics
      const metrics = await collectGovernanceMetrics();

      // Check for critical issues
      if (metrics.compliance_score_avg < 50) {
        await logGovernanceEvent(
          "LOW_COMPLIANCE_SCORE",
          { score: metrics.compliance_score_avg },
          "warning"
        );
      }

      if (metrics.ai_agents_running > 1000) {
        await logGovernanceEvent(
          "HIGH_AI_AGENT_LOAD",
          { running: metrics.ai_agents_running },
          "warning"
        );
      }

      return {
        status: "healthy",
        metrics,
        timestamp: new Date().toISOString(),
      };
    } catch (error) {
      await logGovernanceEvent(
        "HEALTH_CHECK_FAILED",
        { error: String(error) },
        "error"
      );
      return {
        status: "unhealthy",
        error: String(error),
        timestamp: new Date().toISOString(),
      };
    }
  };
}

export async function trackComplianceScoreTrend(tenantId: bigint, days: number = 30) {
  try {
    const startDate = new Date();
    startDate.setDate(startDate.getDate() - days);

    const { data: metrics } = await supabase
      .from("governance_outcome_pricing_metrics")
      .select("compliance_score, created_at")
      .eq("tenant_id", tenantId)
      .gte("created_at", startDate)
      .order("created_at", { ascending: true });

    if (!metrics || metrics.length === 0) {
      return { trend: "unknown", avgScore: 100, maxScore: 100, minScore: 100 };
    }

    const scores = metrics.map((m) => m.compliance_score || 100);
    const avgScore = Math.round(scores.reduce((a, b) => a + b, 0) / scores.length);
    const maxScore = Math.max(...scores);
    const minScore = Math.min(...scores);

    // Determine trend
    const firstHalf = scores.slice(0, Math.floor(scores.length / 2));
    const secondHalf = scores.slice(Math.floor(scores.length / 2));
    const firstAvg = firstHalf.reduce((a, b) => a + b, 0) / firstHalf.length;
    const secondAvg = secondHalf.reduce((a, b) => a + b, 0) / secondHalf.length;

    let trend = "stable";
    if (secondAvg > firstAvg + 5) trend = "improving";
    if (secondAvg < firstAvg - 5) trend = "declining";

    return { trend, avgScore, maxScore, minScore, dataPoints: scores.length };
  } catch (error) {
    console.error("Error tracking compliance trend:", error);
    return { trend: "error", avgScore: 0, maxScore: 0, minScore: 0 };
  }
}

export async function trackAIAgentPerformance(industryId?: bigint) {
  try {
    let query = supabase
      .from("governance_ai_copilot_runs")
      .select("status, predictions_count, insights_generated, execution_start, execution_end");

    if (industryId) {
      query = query.eq("industry_id", industryId);
    }

    const { data: runs } = await query
      .gte("execution_start", new Date(Date.now() - 24 * 60 * 60 * 1000))
      .order("execution_end", { ascending: false })
      .limit(100);

    if (!runs || runs.length === 0) {
      return {
        total_runs: 0,
        successful_runs: 0,
        avg_predictions: 0,
        avg_execution_time_ms: 0,
      };
    }

    const successful = runs.filter((r) => r.status === "completed").length;
    const avgPredictions =
      runs.reduce((sum, r) => sum + (r.predictions_count || 0), 0) / runs.length;
    const avgExecutionTime =
      runs
        .filter((r) => r.execution_end)
        .reduce(
          (sum, r) =>
            sum +
            (new Date(r.execution_end).getTime() -
              new Date(r.execution_start).getTime()),
          0
        ) / runs.length;

    return {
      total_runs: runs.length,
      successful_runs: successful,
      success_rate: Math.round((successful / runs.length) * 100),
      avg_predictions: Math.round(avgPredictions),
      avg_execution_time_ms: Math.round(avgExecutionTime),
    };
  } catch (error) {
    console.error("Error tracking AI performance:", error);
    return {
      total_runs: 0,
      successful_runs: 0,
      avg_predictions: 0,
      avg_execution_time_ms: 0,
    };
  }
}

export async function trackEcosystemHealth() {
  try {
    const { data: partners } = await supabase
      .from("governance_ecosystem_partners")
      .select("id")
      .eq("status", "active");

    const { data: scores } = await supabase
      .from("governance_partner_compliance_scores")
      .select("compliance_score");

    if (!scores || scores.length === 0) {
      return {
        total_partners: 0,
        avg_compliance: 100,
        at_risk_partners: 0,
      };
    }

    const scores_arr = scores.map((s) => s.compliance_score || 100);
    const avgCompliance = Math.round(
      scores_arr.reduce((a, b) => a + b, 0) / scores_arr.length
    );
    const atRiskPartners = scores_arr.filter((s) => s < 50).length;

    return {
      total_partners: partners?.length || 0,
      avg_compliance: avgCompliance,
      at_risk_partners: atRiskPartners,
      health_percentage: Math.round(
        ((scores_arr.length - atRiskPartners) / scores_arr.length) * 100
      ),
    };
  } catch (error) {
    console.error("Error tracking ecosystem health:", error);
    return {
      total_partners: 0,
      avg_compliance: 100,
      at_risk_partners: 0,
      health_percentage: 100,
    };
  }
}

export async function trackRevenueMetrics(tenantId: bigint) {
  try {
    const monthStart = new Date();
    monthStart.setDate(1);
    monthStart.setHours(0, 0, 0, 0);

    const { data: metrics } = await supabase
      .from("governance_outcome_pricing_metrics")
      .select("*")
      .eq("tenant_id", tenantId)
      .gte("billing_period_start", monthStart)
      .order("billing_period_end", { ascending: false });

    if (!metrics || metrics.length === 0) {
      return {
        total_revenue: 0,
        violations_prevented: 0,
        penalties_avoided: 0,
        compliance_score: 100,
      };
    }

    const latest = metrics[0];

    return {
      total_revenue: latest.total_billed || 0,
      violations_prevented: latest.violations_prevented_count || 0,
      penalties_avoided: latest.penalties_prevented_amount || 0,
      compliance_score: latest.compliance_score || 100,
      base_fee: latest.base_fee || 0,
      outcome_revenue: (latest.total_billed || 0) - (latest.base_fee || 0),
    };
  } catch (error) {
    console.error("Error tracking revenue metrics:", error);
    return {
      total_revenue: 0,
      violations_prevented: 0,
      penalties_avoided: 0,
      compliance_score: 100,
    };
  }
}

export default {
  collectGovernanceMetrics,
  logGovernanceEvent,
  setupHealthCheck,
  trackComplianceScoreTrend,
  trackAIAgentPerformance,
  trackEcosystemHealth,
  trackRevenueMetrics,
};
