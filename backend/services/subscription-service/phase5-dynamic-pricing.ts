/**
 * PHASE 5: Dynamic Pricing + Optimization Engine
 * ML-driven tier recommendations, churn prediction, auto-discounts
 */

import { createClient } from '@supabase/supabase-js';

export interface DynamicPricingRecommendation {
  subscriptionId: string;
  currentTier: string;
  recommendedTier: string;
  reasoning: string;
  estimatedSavings: number; // in cents
  riskLevel: 'low' | 'medium' | 'high';
  actionType: 'upgrade' | 'downgrade' | 'consolidate' | 'nothing';
}

export interface ChurnPrediction {
  subscriptionId: string;
  churnRiskScore: number; // 0-100
  riskLevel: 'low' | 'medium' | 'high';
  reasons: string[];
  interventions: Array<{
    type: 'discount' | 'feature_unlock' | 'personalized_training' | 'direct_outreach';
    expectedImpact: number; // % chance to prevent churn
    cost: number; // in cents
  }>;
}

export interface BenchmarkData {
  industry: string;
  usageMedian: number;
  usageP75: number;
  usageP90: number;
  avgTier: string;
  avgMonthlySpend: number;
}

export class Phase5DynamicPricingService {
  private supabase: ReturnType<typeof createClient>;

  constructor(supabaseUrl: string, supabaseKey: string) {
    this.supabase = createClient(supabaseUrl, supabaseKey);
  }

  /**
   * ML Model: Predict churn risk
   */
  async predictChurnRisk(subscriptionId: string): Promise<ChurnPrediction> {
    const { data: sub } = await this.supabase
      .from('subscriptions')
      .select(`
        id, tenant_id, last_charged_date,
        companies(industry)
      `)
      .eq('id', subscriptionId)
      .single();

    // Gather signals
    const signals = await this.gatherChurnSignals(subscriptionId);

    // ML scoring
    const churnScore = this.scoreChurnRisk(signals);

    // Determine interventions
    const interventions = this.recommendInterventions(churnScore, signals);

    const reasons: string[] = [];
    if (signals.usageDropPercent > 40) reasons.push('Usage dropped 40%+ in last 2 weeks');
    if (signals.failedPaymentCount > 0) reasons.push(`${signals.failedPaymentCount} failed payment attempts`);
    if (signals.supportTicketCount > 3) reasons.push('Multiple support tickets (possible dissatisfaction)');
    if (signals.daysInactive > 7) reasons.push('No activity for 7+ days');
    if (signals.onboardingIncomplete) reasons.push('Onboarding not completed');

    return {
      subscriptionId,
      churnRiskScore: churnScore,
      riskLevel: churnScore > 70 ? 'high' : churnScore > 40 ? 'medium' : 'low',
      reasons,
      interventions
    };
  }

  /**
   * Gather signals for churn prediction
   */
  private async gatherChurnSignals(subscriptionId: string): Promise<Record<string, any>> {
    const { data: sub } = await this.supabase
      .from('subscriptions')
      .select('id, last_charged_date, created_at')
      .eq('id', subscriptionId)
      .single();

    // Usage trend (last 14 days vs previous 14 days)
    const { data: recentEvents } = await this.supabase
      .from('subscription_events')
      .select('created_at')
      .eq('subscription_id', subscriptionId)
      .gte('created_at', new Date(Date.now() - 14 * 24 * 60 * 60 * 1000));

    const { data: previousEvents } = await this.supabase
      .from('subscription_events')
      .select('created_at')
      .eq('subscription_id', subscriptionId)
      .gte('created_at', new Date(Date.now() - 28 * 24 * 60 * 60 * 1000))
      .lt('created_at', new Date(Date.now() - 14 * 24 * 60 * 60 * 1000));

    const usageDropPercent = (1 - (recentEvents?.length || 0) / Math.max((previousEvents?.length || 1), 1)) * 100;

    // Failed payments
    const { data: failedCharges } = await this.supabase
      .from('subscription_charge_logs')
      .select('id')
      .eq('subscription_id', subscriptionId)
      .eq('status', 'failed');

    // Support tickets
    const { data: supportTickets } = await this.supabase
      .from('support_tickets')
      .select('id')
      .eq('subscription_id', subscriptionId)
      .gte('created_at', new Date(Date.now() - 30 * 24 * 60 * 60 * 1000));

    // Days inactive
    const lastActivity = recentEvents?.[recentEvents.length - 1]?.created_at || sub.last_charged_date;
    const daysInactive = Math.floor((Date.now() - new Date(lastActivity).getTime()) / (24 * 60 * 60 * 1000));

    // Onboarding completion
    const { data: onboarding } = await this.supabase
      .from('onboarding_progress')
      .select('completed_steps')
      .eq('subscription_id', subscriptionId)
      .single();

    const onboardingIncomplete = !onboarding || (onboarding.completed_steps || []).length < 3;

    return {
      usageDropPercent,
      failedPaymentCount: failedCharges?.length || 0,
      supportTicketCount: supportTickets?.length || 0,
      daysInactive,
      onboardingIncomplete,
      ageInDays: Math.floor((Date.now() - new Date(sub.created_at).getTime()) / (24 * 60 * 60 * 1000))
    };
  }

  /**
   * Score churn risk (0-100)
   */
  private scoreChurnRisk(signals: Record<string, any>): number {
    let score = 0;

    // Usage drop: 0-30 points
    score += Math.min(30, (signals.usageDropPercent / 100) * 30);

    // Failed payments: 0-25 points
    score += Math.min(25, signals.failedPaymentCount * 10);

    // Support tickets: 0-15 points
    score += Math.min(15, (signals.supportTicketCount / 5) * 15);

    // Inactivity: 0-20 points
    score += Math.min(20, (signals.daysInactive / 14) * 20);

    // Incomplete onboarding: -5 points (early stage, forgivable)
    if (signals.onboardingIncomplete && signals.ageInDays < 7) {
      score -= 5;
    }

    // New customer: -10 points (give them time)
    if (signals.ageInDays < 14) {
      score -= 10;
    }

    return Math.max(0, Math.min(100, score));
  }

  /**
   * Recommend interventions based on churn risk
   */
  private recommendInterventions(
    churnScore: number,
    signals: Record<string, any>
  ): Array<{
    type: 'discount' | 'feature_unlock' | 'personalized_training' | 'direct_outreach';
    expectedImpact: number;
    cost: number;
  }> {
    const interventions: Array<any> = [];

    if (churnScore > 70) {
      // High risk: aggressive intervention

      if (signals.failedPaymentCount > 0) {
        interventions.push({
          type: 'discount',
          expectedImpact: 40, // 40% chance to retain
          cost: 5000 // $50 discount
        });
      }

      if (signals.onboardingIncomplete) {
        interventions.push({
          type: 'personalized_training',
          expectedImpact: 50,
          cost: 0 // Free training call
        });
      }

      interventions.push({
        type: 'direct_outreach',
        expectedImpact: 60,
        cost: 0 // Personal email from founder
      });
    } else if (churnScore > 40) {
      // Medium risk: gentle nudge

      if (signals.usageDropPercent > 30) {
        interventions.push({
          type: 'feature_unlock',
          expectedImpact: 30,
          cost: 0 // Temporary unlock of premium feature
        });
      }

      interventions.push({
        type: 'personalized_training',
        expectedImpact: 25,
        cost: 0
      });
    }

    return interventions;
  }

  /**
   * Recommend tier changes based on usage patterns
   */
  async recommendTierChange(subscriptionId: string): Promise<DynamicPricingRecommendation | null> {
    const { data: sub } = await this.supabase
      .from('subscriptions')
      .select(`
        id, tier_id, tenant_id,
        tiers(id, name, max_events, base_fee_cents),
        companies(industry)
      `)
      .eq('id', subscriptionId)
      .single();

    // Get usage
    const { data: events } = await this.supabase
      .from('subscription_events')
      .select('quantity')
      .eq('subscription_id', subscriptionId)
      .gte('created_at', new Date(Date.now() - 30 * 24 * 60 * 60 * 1000));

    const monthlyUsage = (events || []).reduce((sum, e) => sum + e.quantity, 0);

    // Get all tiers
    const { data: allTiers } = await this.supabase
      .from('subscriptions.tiers')
      .select('*')
      .eq('active', true)
      .order('max_events');

    // Get industry benchmarks
    const benchmarks = await this.getBenchmarks(sub.companies.industry);

    // Find best tier for usage
    let recommendedTier = sub.tiers;
    let reasoning = '';
    let savings = 0;

    // 1. Usage significantly below limit? Suggest downgrade
    if (sub.tiers.max_events > 0 && monthlyUsage < sub.tiers.max_events * 0.3) {
      const lowerTier = allTiers.find(t => t.max_events > monthlyUsage && t.max_events < sub.tiers.max_events);
      if (lowerTier) {
        recommendedTier = lowerTier;
        reasoning = `You're only using ${monthlyUsage}/${sub.tiers.max_events} events. The ${lowerTier.name} tier is perfect for your usage.`;
        savings = sub.tiers.base_fee_cents - lowerTier.base_fee_cents;
      }
    }

    // 2. Usage close to limit? Suggest upgrade
    if (sub.tiers.max_events > 0 && monthlyUsage > sub.tiers.max_events * 0.85) {
      const higherTier = allTiers.find(t => t.max_events > monthlyUsage);
      if (higherTier) {
        const currentOverageCost = Math.max(0, monthlyUsage - sub.tiers.max_events) * (sub.tiers.overage_fee_cents || 50);
        const upgradeCost = higherTier.base_fee_cents - sub.tiers.base_fee_cents;
        const upgradeSavings = currentOverageCost - upgradeCost;

        recommendedTier = higherTier;
        reasoning = `You're hitting ${(monthlyUsage / sub.tiers.max_events * 100).toFixed(0)}% of your ${sub.tiers.name} limit. Upgrade to ${higherTier.name} to save $${(upgradeSavings / 100).toFixed(2)}/month on overages.`;
        savings = upgradeSavings;
      }
    }

    // 3. Compare with industry peers
    if (monthlyUsage < benchmarks.usageMedian * 0.5) {
      reasoning = `The median business in ${sub.companies.industry} uses ${benchmarks.usageMedian} events/month. You're at ${monthlyUsage}. Consider using more features!`;
    }

    // 4. Check for feature pack overlaps
    const { data: addOns } = await this.supabase
      .from('subscription_add_ons')
      .select('id, name, monthly_price_cents, tier_id')
      .eq('subscription_id', subscriptionId)
      .eq('active', true);

    const redundantPacks = this.findRedundantPacks(addOns || []);
    if (redundantPacks.length > 0) {
      reasoning += `\n\nYou have overlapping packs (${redundantPacks.map(p => p.name).join(', ')}). Consolidate to save $${this.calculatePackSavings(redundantPacks) / 100}.`;
    }

    if (recommendedTier.id === sub.tiers.id && savings === 0) {
      return null; // No recommendation
    }

    return {
      subscriptionId,
      currentTier: sub.tiers.name,
      recommendedTier: recommendedTier.name,
      reasoning,
      estimatedSavings: savings,
      riskLevel: savings > 0 ? 'low' : 'medium',
      actionType: savings > 0 ? 'downgrade' : 'upgrade'
    };
  }

  /**
   * Get industry benchmarks
   */
  private async getBenchmarks(industry: string): Promise<BenchmarkData> {
    const { data: benchmarks } = await this.supabase
      .from('industry_benchmarks')
      .select('*')
      .eq('industry', industry)
      .single();

    return benchmarks || {
      industry,
      usageMedian: 500,
      usageP75: 1000,
      usageP90: 2000,
      avgTier: 'Professional',
      avgMonthlySpend: 49900
    };
  }

  /**
   * Find redundant add-on packs
   */
  private findRedundantPacks(addOns: any[]): any[] {
    // Simple heuristic: HR + People + Talent have overlaps
    const hrPacks = addOns.filter(p => ['hr', 'people', 'talent', 'recruitment'].some(x => p.name.toLowerCase().includes(x)));
    return hrPacks.length > 2 ? hrPacks.slice(1) : [];
  }

  /**
   * Calculate savings from consolidating packs
   */
  private calculatePackSavings(redundantPacks: any[]): number {
    return redundantPacks.reduce((sum, p) => sum + p.monthly_price_cents, 0) * 0.4; // 40% consolidation discount
  }

  /**
   * Run daily: check all subscriptions for optimization opportunities
   */
  async runDailyOptimization(): Promise<{
    churnPredictions: ChurnPrediction[];
    tierRecommendations: DynamicPricingRecommendation[];
    interventionsLaunched: number;
  }> {
    // Get all active subscriptions
    const { data: subscriptions } = await this.supabase
      .from('subscriptions')
      .select('id')
      .eq('status', 'active');

    const churnPredictions: ChurnPrediction[] = [];
    const tierRecommendations: DynamicPricingRecommendation[] = [];
    let interventionsLaunched = 0;

    for (const sub of subscriptions || []) {
      // Predict churn
      const churnPrediction = await this.predictChurnRisk(sub.id);
      churnPredictions.push(churnPrediction);

      // If high risk, launch interventions
      if (churnPrediction.riskLevel === 'high') {
        for (const intervention of churnPrediction.interventions) {
          await this.launchIntervention(sub.id, intervention);
          interventionsLaunched++;
        }
      }

      // Recommend tier change
      const tierRec = await this.recommendTierChange(sub.id);
      if (tierRec) {
        tierRecommendations.push(tierRec);

        // Auto-offer to customer
        await this.offerTierRecommendation(sub.id, tierRec);
      }
    }

    return {
      churnPredictions,
      tierRecommendations,
      interventionsLaunched
    };
  }

  /**
   * Launch intervention (discount, training, etc.)
   */
  private async launchIntervention(subscriptionId: string, intervention: any): Promise<void> {
    if (intervention.type === 'discount') {
      // Create discount code
      await this.supabase
        .from('subscription_discounts')
        .insert({
          subscription_id: subscriptionId,
          type: 'churn_prevention',
          amount_cents: intervention.cost,
          valid_until: new Date(Date.now() + 7 * 24 * 60 * 60 * 1000),
          active: true
        });
    } else if (intervention.type === 'direct_outreach') {
      // Queue email to founder
      await this.supabase
        .from('outreach_queue')
        .insert({
          subscription_id: subscriptionId,
          type: 'churn_prevention_email',
          scheduled_for: new Date(),
          status: 'pending'
        });
    }
  }

  /**
   * Show tier recommendation to customer
   */
  private async offerTierRecommendation(subscriptionId: string, rec: DynamicPricingRecommendation): Promise<void> {
    // Store recommendation for dashboard
    await this.supabase
      .from('subscription_recommendations')
      .insert({
        subscription_id: subscriptionId,
        type: 'tier_change',
        recommendation: rec,
        dismissed: false,
        created_at: new Date()
      });

    // Send email
    // await sendEmail({ to: customer.email, template: 'tier_recommendation', data: rec });
  }
}
