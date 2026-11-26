/**
 * PHASE 1: Predictive Billing + Pre-Charging
 * Customer knows exactly what they'll owe; Getly gets paid before consumption
 */

import { createClient } from '@supabase/supabase-js';

export interface PredictiveCharge {
  subscriptionId: string;
  currentMonthActual: number;
  predictedNextMonth: number;
  confidenceLevel: 'low' | 'medium' | 'high'; // Based on data points
  recommendation: {
    preChargeAmount?: number; // Lock-in price
    variableChargeOption?: number; // True-up at end of month
    savings?: number;
  };
}

export class Phase1PredictiveBillingService {
  private supabase: ReturnType<typeof createClient>;

  constructor(supabaseUrl: string, supabaseKey: string) {
    this.supabase = createClient(supabaseUrl, supabaseKey);
  }

  /**
   * ML-based usage forecasting: predict next month from daily trends
   */
  async forecastUsage(subscriptionId: string): Promise<number> {
    // Get last 90 days of event data
    const { data: events, error } = await this.supabase
      .from('subscription_events')
      .select('created_at, quantity')
      .eq('subscription_id', subscriptionId)
      .gte('created_at', new Date(Date.now() - 90 * 24 * 60 * 60 * 1000))
      .order('created_at', { ascending: true });

    if (error || !events || events.length === 0) return 0;

    // Aggregate by day
    const dailyUsage = new Map<string, number>();
    for (const event of events) {
      const day = new Date(event.created_at).toISOString().split('T')[0];
      dailyUsage.set(day, (dailyUsage.get(day) || 0) + event.quantity);
    }

    const days = Array.from(dailyUsage.values());
    if (days.length < 7) return days.reduce((a, b) => a + b, 0); // Not enough data

    // Simple linear regression + trend detection
    const trend = this.calculateTrend(days);
    const avgDaily = days.reduce((a, b) => a + b, 0) / days.length;
    const seasonality = this.detectSeasonality(days);

    // Forecast: (avg daily × 30) + (trend × 30) + seasonal adjustment
    const forecast = (avgDaily * 30) + (trend * 30 * seasonality);

    return Math.round(Math.max(0, forecast));
  }

  /**
   * Calculate usage trend (slope)
   */
  private calculateTrend(days: number[]): number {
    const n = days.length;
    const sumX = (n * (n + 1)) / 2;
    const sumY = days.reduce((a, b) => a + b, 0);
    const sumXY = days.reduce((sum, y, i) => sum + (i + 1) * y, 0);
    const sumX2 = (n * (n + 1) * (2 * n + 1)) / 6;

    const slope = (n * sumXY - sumX * sumY) / (n * sumX2 - sumX * sumX);
    return slope;
  }

  /**
   * Detect weekly seasonality (weekdays vs weekends)
   */
  private detectSeasonality(days: number[]): number {
    if (days.length < 14) return 1.0; // Not enough data

    // Compare last 7 days vs previous 7 days
    const recent7 = days.slice(-7).reduce((a, b) => a + b, 0);
    const previous7 = days.slice(-14, -7).reduce((a, b) => a + b, 0);

    return recent7 / (previous7 || 1);
  }

  /**
   * Get predictive charge recommendation
   */
  async getPredictiveCharge(subscriptionId: string): Promise<PredictiveCharge> {
    // Get current month's actual usage
    const { data: subscription } = await this.supabase
      .from('subscriptions')
      .select('id, billing_period_start, billing_period_end')
      .eq('id', subscriptionId)
      .single();

    const { data: currentEvents } = await this.supabase
      .from('subscription_events')
      .select('quantity')
      .eq('subscription_id', subscriptionId)
      .gte('created_at', subscription.billing_period_start)
      .lt('created_at', subscription.billing_period_end);

    const currentUsage = (currentEvents || []).reduce((sum, e) => sum + e.quantity, 0);

    // Forecast next month
    const predictedNext = await this.forecastUsage(subscriptionId);

    // Get tier pricing
    const { data: tierData } = await this.supabase
      .from('subscriptions')
      .select('tiers(base_fee_cents, per_event_fee_cents, overage_fee_cents, max_events)')
      .eq('id', subscriptionId)
      .single();

    const tier = tierData?.tiers;
    const predictedCharge = this.calculateCharge(predictedNext, tier);

    // Confidence: higher if we have more historical data
    const { count: eventCount } = await this.supabase
      .from('subscription_events')
      .select('*', { count: 'exact', head: true })
      .eq('subscription_id', subscriptionId);

    const confidence = eventCount! > 100 ? 'high' : eventCount! > 20 ? 'medium' : 'low';

    return {
      subscriptionId,
      currentMonthActual: currentUsage,
      predictedNextMonth: predictedNext,
      confidenceLevel: confidence,
      recommendation: {
        preChargeAmount: predictedCharge,
        variableChargeOption: predictedCharge, // True-up at EOMonth if usage differs
        savings: predictedCharge > 0 ? Math.round(predictedCharge * 0.1) : 0 // 10% discount for pre-pay
      }
    };
  }

  /**
   * Calculate charge for predicted usage
   */
  private calculateCharge(events: number, tier: any): number {
    if (!tier) return 0;

    const baseCharge = tier.base_fee_cents;
    const eventCharge = Math.min(events, tier.max_events) * tier.per_event_fee_cents;
    const overageCharge = Math.max(0, events - tier.max_events) * tier.overage_fee_cents;

    return baseCharge + eventCharge + overageCharge;
  }

  /**
   * RPC-compatible function for dashboard
   */
  async getDashboardPrediction(subscriptionId: string) {
    const prediction = await this.getPredictiveCharge(subscriptionId);

    return {
      current: prediction.currentMonthActual,
      forecast: prediction.predictedNextMonth,
      confidence: prediction.confidenceLevel,
      chargeNow: prediction.recommendation.preChargeAmount,
      discount: prediction.recommendation.savings,
      message: `Pay ${(prediction.recommendation.preChargeAmount! / 100).toFixed(2)} now and lock in your rate. We'll refund any difference.`
    };
  }
}
