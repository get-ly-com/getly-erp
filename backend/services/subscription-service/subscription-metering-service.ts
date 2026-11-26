/**
 * Subscription Metering Service
 * Tracks business events (invoices, employees, etc.) and calculates charges
 */

import { createClient } from '@supabase/supabase-js';

export interface Event {
  id: string;
  subscriptionId: string;
  eventType: string; // 'invoice_created', 'employee_hired', 'inventory_transaction', etc.
  quantity: number;
  metadata?: Record<string, any>;
  createdAt: Date;
}

export interface MeteringRules {
  code: string;
  name: string;
  tiers: {
    name: string;
    maxEvents: number; // -1 for unlimited
    baseFee: number; // Monthly base fee in cents
    perEventFee: number; // Cost per event in cents
    overageFee: number; // Cost per event over limit
  }[];
}

export interface SubscriptionMeteringState {
  subscriptionId: string;
  tenantId: string;
  tierId: string;
  currentTier: {
    name: string;
    maxEvents: number;
    baseFee: number;
    perEventFee: number;
    overageFee: number;
  };
  billingPeriodStart: Date;
  billingPeriodEnd: Date;
  eventsThisPeriod: number;
  estimatedChargeThisPeriod: number;
  eventBreakdown: Record<string, number>; // Count by event type
  predictedNextMonth: number; // Forecasted usage
  isOverLimit: boolean;
  overageEvents: number;
}

export interface DailyReconciliation {
  subscriptionId: string;
  tenantId: string;
  billingDate: Date;
  eventsUsed: number;
  baseCharge: number;
  overageCharge: number;
  totalCharge: number;
  tierChangeSuggested?: {
    fromTier: string;
    toTier: string;
    savings: number;
  };
  shouldCharge: boolean;
}

export class SubscriptionMeteringService {
  private supabase: ReturnType<typeof createClient>;

  constructor(supabaseUrl: string, supabaseKey: string) {
    this.supabase = createClient(supabaseUrl, supabaseKey);
  }

  /**
   * Track a business event (called from various modules when things happen)
   */
  async trackEvent(
    subscriptionId: string,
    tenantId: string,
    eventType: string,
    quantity: number = 1,
    metadata?: Record<string, any>
  ): Promise<void> {
    const { error } = await this.supabase
      .from('subscription_events')
      .insert({
        subscription_id: subscriptionId,
        tenant_id: tenantId,
        event_type: eventType,
        quantity,
        metadata,
        created_at: new Date()
      });

    if (error) {
      throw new Error(`Failed to track event: ${error.message}`);
    }
  }

  /**
   * Get current metering state for a subscription
   */
  async getMeteringState(subscriptionId: string): Promise<SubscriptionMeteringState> {
    // Get subscription details
    const { data: subscription, error: subError } = await this.supabase
      .from('subscriptions')
      .select('id, tenant_id, tier_id, billing_period_start, billing_period_end')
      .eq('id', subscriptionId)
      .single();

    if (subError || !subscription) {
      throw new Error('Subscription not found');
    }

    // Get tier details
    const { data: tier, error: tierError } = await this.supabase
      .from('subscription_tiers')
      .select('id, name, max_events, base_fee, per_event_fee, overage_fee')
      .eq('id', subscription.tier_id)
      .single();

    if (tierError || !tier) {
      throw new Error('Tier not found');
    }

    // Count events this period
    const { data: events, error: eventsError } = await this.supabase
      .from('subscription_events')
      .select('event_type, quantity')
      .eq('subscription_id', subscriptionId)
      .gte('created_at', subscription.billing_period_start)
      .lte('created_at', subscription.billing_period_end);

    if (eventsError) {
      throw new Error('Failed to fetch events');
    }

    // Aggregate events by type and calculate totals
    let totalEvents = 0;
    const breakdown: Record<string, number> = {};

    for (const event of events || []) {
      breakdown[event.event_type] = (breakdown[event.event_type] || 0) + event.quantity;
      totalEvents += event.quantity;
    }

    // Calculate charges
    const isOverLimit = tier.max_events > 0 && totalEvents > tier.max_events;
    const overageEvents = isOverLimit ? totalEvents - tier.max_events : 0;

    const baseCharge = tier.base_fee;
    const eventCharge = Math.min(totalEvents, tier.max_events) * tier.per_event_fee;
    const overageCharge = overageEvents * tier.overage_fee;
    const estimatedTotal = baseCharge + eventCharge + overageCharge;

    // Forecast next month (simple linear trend)
    const daysRemaining = Math.ceil(
      (new Date(subscription.billing_period_end).getTime() - Date.now()) / (1000 * 60 * 60 * 24)
    );
    const totalDays = Math.ceil(
      (new Date(subscription.billing_period_end).getTime() - new Date(subscription.billing_period_start).getTime()) / (1000 * 60 * 60 * 24)
    );
    const dailyRate = totalEvents / (totalDays - daysRemaining || 1);
    const predictedNextMonth = Math.round(dailyRate * totalDays);

    return {
      subscriptionId,
      tenantId: subscription.tenant_id,
      tierId: subscription.tier_id,
      currentTier: {
        name: tier.name,
        maxEvents: tier.max_events,
        baseFee: tier.base_fee,
        perEventFee: tier.per_event_fee,
        overageFee: tier.overage_fee
      },
      billingPeriodStart: new Date(subscription.billing_period_start),
      billingPeriodEnd: new Date(subscription.billing_period_end),
      eventsThisPeriod: totalEvents,
      estimatedChargeThisPeriod: estimatedTotal,
      eventBreakdown: breakdown,
      predictedNextMonth,
      isOverLimit,
      overageEvents
    };
  }

  /**
   * Run daily reconciliation for all subscriptions (called by pg_cron at 05:45 UTC)
   */
  async runDailyReconciliation(): Promise<DailyReconciliation[]> {
    const results: DailyReconciliation[] = [];

    // Find all subscriptions that need charging today
    const { data: subscriptions, error } = await this.supabase
      .from('subscriptions')
      .select('id, tenant_id, tier_id, last_charged_date, billing_cycle_days')
      .eq('status', 'active');

    if (error || !subscriptions) {
      throw new Error('Failed to fetch subscriptions');
    }

    for (const sub of subscriptions) {
      const lastCharged = new Date(sub.last_charged_date);
      const daysSinceCharge = Math.floor((Date.now() - lastCharged.getTime()) / (1000 * 60 * 60 * 24));

      // Only charge if billing cycle has passed
      if (daysSinceCharge < sub.billing_cycle_days) {
        continue;
      }

      const metering = await this.getMeteringState(sub.id);
      const { shouldCharge, charge, tierSuggestion } = this.calculateCharge(metering);

      const result: DailyReconciliation = {
        subscriptionId: sub.id,
        tenantId: sub.tenant_id,
        billingDate: new Date(),
        eventsUsed: metering.eventsThisPeriod,
        baseCharge: metering.currentTier.baseFee,
        overageCharge: metering.overageEvents * metering.currentTier.overageFee,
        totalCharge: charge,
        shouldCharge,
        tierChangeSuggested: tierSuggestion
      };

      results.push(result);
    }

    return results;
  }

  /**
   * Determine if charge should happen and calculate amount
   */
  private calculateCharge(state: SubscriptionMeteringState): {
    shouldCharge: boolean;
    charge: number;
    tierSuggestion?: { fromTier: string; toTier: string; savings: number };
  } {
    const baseCharge = state.currentTier.baseFee;
    const eventCharge = Math.min(state.eventsThisPeriod, state.currentTier.maxEvents) * state.currentTier.perEventFee;
    const overageCharge = state.overageEvents * state.currentTier.overageFee;
    const totalCharge = baseCharge + eventCharge + overageCharge;

    // Suggest tier upgrade if approaching limit
    let tierSuggestion: { fromTier: string; toTier: string; savings: number } | undefined;

    if (state.isOverLimit && state.overageCharge > state.currentTier.baseFee * 0.5) {
      // Overage is significant; suggest upgrade
      tierSuggestion = {
        fromTier: state.currentTier.name,
        toTier: 'Professional', // Would need to look up next tier
        savings: state.overageCharge
      };
    }

    return {
      shouldCharge: totalCharge > 0,
      charge: totalCharge,
      tierSuggestion
    };
  }

  /**
   * Get usage dashboard data
   */
  async getDashboardData(subscriptionId: string) {
    const metering = await this.getMeteringState(subscriptionId);

    return {
      usage: {
        current: metering.eventsThisPeriod,
        limit: metering.currentTier.maxEvents === -1 ? 'Unlimited' : metering.currentTier.maxEvents,
        percentage: metering.currentTier.maxEvents > 0
          ? Math.round((metering.eventsThisPeriod / metering.currentTier.maxEvents) * 100)
          : 0,
        isOverLimit: metering.isOverLimit
      },
      billing: {
        currentCharge: metering.estimatedChargeThisPeriod,
        nextChargeDate: metering.billingPeriodEnd,
        tier: metering.currentTier.name
      },
      forecast: {
        predictedUsageNextMonth: metering.predictedNextMonth,
        predictedChargeNextMonth: this.estimateCharge(
          metering.predictedNextMonth,
          metering.currentTier
        )
      },
      breakdown: metering.eventBreakdown
    };
  }

  private estimateCharge(events: number, tier: SubscriptionMeteringState['currentTier']): number {
    const eventCharge = Math.min(events, tier.maxEvents) * tier.perEventFee;
    const overageCharge = Math.max(0, events - tier.maxEvents) * tier.overageFee;
    return tier.baseFee + eventCharge + overageCharge;
  }
}
