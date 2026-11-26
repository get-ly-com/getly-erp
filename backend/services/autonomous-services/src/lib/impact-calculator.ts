import { getDatabase } from './database';
import { logger } from './logger';

export interface ImpactEstimate {
  revenueImpact: number;
  efficiencyGains: number;
  costSavings: number;
  riskLevel: 'low' | 'medium' | 'high';
  roiPercentage: number;
  timeToRoi: string;
  confidence: number; // 0-1
}

export interface ImpactMetrics {
  totalRevenueGenerated: number;
  totalCostSavings: number;
  averageAccuracy: number;
  implementedRecommendations: number;
  rejectedRecommendations: number;
  currentMRR: number;
  projectedMRR: number;
}

export class ImpactCalculator {
  private db = getDatabase();

  async calculateImpact(
    tenantId: string,
    recommendationData: any,
    agentType: string,
  ): Promise<ImpactEstimate> {
    try {
      // Get historical data for similar recommendations
      const { data: similarRecs } = await this.db
        .from('autonomous_recommendations')
        .select('estimated_impact, status')
        .eq('tenant_id', tenantId)
        .eq('agent_type', agentType)
        .eq('status', 'executed')
        .limit(10);

      // Get current MRR
      const { data: companyData } = await this.db
        .from('companies')
        .select('monthly_recurring_revenue')
        .eq('id', tenantId)
        .single();

      const currentMRR = companyData?.monthly_recurring_revenue || 0;

      // Calculate base impact
      const baseRevenue = this.calculateBaseRevenueImpact(agentType, recommendationData, currentMRR);
      const efficiencyGain = this.calculateEfficiencyGains(agentType, recommendationData);
      const costSaving = this.calculateCostSavings(agentType, recommendationData);

      // Adjust by historical accuracy
      const accuracyMultiplier = similarRecs && similarRecs.length > 0
        ? (similarRecs.filter(r => r.estimated_impact > 0).length / similarRecs.length)
        : 0.7;

      const riskLevel = this.assessRisk(agentType, recommendationData);
      const riskMultiplier = riskLevel === 'low' ? 1 : riskLevel === 'medium' ? 0.8 : 0.5;

      const adjustedRevenue = baseRevenue * accuracyMultiplier * riskMultiplier;
      const totalImpact = adjustedRevenue + efficiencyGain + costSaving;

      // Calculate ROI
      const implementationCost = this.estimateImplementationCost(agentType);
      const roi = implementationCost > 0 ? (totalImpact / implementationCost) * 100 : 0;
      const timeToRoi = this.estimateTimeToRoi(totalImpact, agentType);

      return {
        revenueImpact: adjustedRevenue,
        efficiencyGains: efficiencyGain,
        costSavings: costSaving,
        riskLevel,
        roiPercentage: roi,
        timeToRoi,
        confidence: Math.min(0.95, 0.5 + (accuracyMultiplier * 0.4)),
      };
    } catch (error) {
      logger.error('Impact calculation failed', error, { tenantId, agentType });
      return {
        revenueImpact: 0,
        efficiencyGains: 0,
        costSavings: 0,
        riskLevel: 'medium',
        roiPercentage: 0,
        timeToRoi: 'Unknown',
        confidence: 0,
      };
    }
  }

  private calculateBaseRevenueImpact(agentType: string, data: any, currentMRR: number): number {
    switch (agentType) {
      case 'growth':
        // Recommend 2-5% revenue increase
        return currentMRR * (0.02 + Math.random() * 0.03);
      case 'revenue':
        // No-show fees, late fees: 1-3% of MRR
        return currentMRR * (0.01 + Math.random() * 0.02);
      case 'payroll':
        // Tax optimizations: 0.5-1.5% savings
        return currentMRR * (0.005 + Math.random() * 0.01);
      default:
        return 0;
    }
  }

  private calculateEfficiencyGains(agentType: string, data: any): number {
    // Hours saved * hourly rate estimate
    switch (agentType) {
      case 'compliance':
        // Compliance automation: ~5 hours/month saved * $75/hr = $375
        return 375;
      case 'payroll':
        // Payroll automation: ~8 hours/month * $75 = $600
        return 600;
      case 'tax':
        // Tax automation: ~10 hours/month * $75 = $750
        return 750;
      default:
        return 100;
    }
  }

  private calculateCostSavings(agentType: string, data: any): number {
    // Penalty avoidance, reduced risk
    switch (agentType) {
      case 'compliance':
        // Penalty avoidance potential: $500-$5000
        return 2000;
      case 'tax':
        // Tax overpayment prevention: $200-$1000
        return 500;
      default:
        return 0;
    }
  }

  private assessRisk(agentType: string, data: any): 'low' | 'medium' | 'high' {
    // Risk assessment based on agent type and data
    if (agentType === 'compliance' && data.regulatory_body) {
      // Higher risk for direct regulatory impacts
      return 'high';
    }
    if (agentType === 'revenue' && data.price_adjustment) {
      return 'medium';
    }
    return 'low';
  }

  private estimateImplementationCost(agentType: string): number {
    // Platform cost per recommendation execution
    switch (agentType) {
      case 'compliance':
        return 50;
      case 'payroll':
        return 100;
      case 'tax':
        return 150;
      case 'growth':
        return 25;
      case 'revenue':
        return 30;
      default:
        return 50;
    }
  }

  private estimateTimeToRoi(totalImpact: number, agentType: string): string {
    if (totalImpact < 100) return 'Not ROI positive';
    if (totalImpact < 500) return '90 days';
    if (totalImpact < 2000) return '30 days';
    return '7 days';
  }

  async getMetrics(tenantId: string): Promise<ImpactMetrics> {
    try {
      const { data: executed } = await this.db
        .from('autonomous_recommendations')
        .select('estimated_impact')
        .eq('tenant_id', tenantId)
        .eq('status', 'executed');

      const { data: rejected } = await this.db
        .from('autonomous_recommendations')
        .select('id')
        .eq('tenant_id', tenantId)
        .eq('status', 'rejected');

      const { data: models } = await this.db
        .from('ai_models')
        .select('accuracy_score')
        .eq('status', 'active');

      const { data: company } = await this.db
        .from('companies')
        .select('monthly_recurring_revenue')
        .eq('id', tenantId)
        .single();

      const currentMRR = company?.monthly_recurring_revenue || 0;
      const totalRevenue = (executed || []).reduce((sum, r) => sum + (r.estimated_impact || 0), 0);
      const avgAccuracy = models && models.length > 0
        ? models.reduce((sum, m) => sum + m.accuracy_score, 0) / models.length
        : 0;

      return {
        totalRevenueGenerated: totalRevenue,
        totalCostSavings: totalRevenue * 0.3, // Estimate
        averageAccuracy: avgAccuracy,
        implementedRecommendations: executed?.length || 0,
        rejectedRecommendations: rejected?.length || 0,
        currentMRR,
        projectedMRR: currentMRR + (totalRevenue / 12),
      };
    } catch (error) {
      logger.error('Failed to get impact metrics', error, { tenantId });
      return {
        totalRevenueGenerated: 0,
        totalCostSavings: 0,
        averageAccuracy: 0,
        implementedRecommendations: 0,
        rejectedRecommendations: 0,
        currentMRR: 0,
        projectedMRR: 0,
      };
    }
  }
}

export const impactCalculator = new ImpactCalculator();
