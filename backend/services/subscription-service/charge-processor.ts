/**
 * Subscription Charge Processor
 * Orchestrates daily billing: reconciliation → charge attempt → retry/dunning logic
 */

import { createClient } from '@supabase/supabase-js';
import {
  GatewayFactory,
  GatewayAdapter,
  GatewayConfig,
  ChargeRequest,
  ChargeResponse
} from './gateway-abstraction';
import {
  SubscriptionMeteringService,
  DailyReconciliation
} from './subscription-metering-service';

export interface SubscriptionAccount {
  id: string;
  tenantId: string;
  gatewayCode: string;
  gatewayMode: 'test' | 'live';
  gatewayApiKey: string;
  gatewayApiSecret?: string;
  gatewayCustomConfig?: Record<string, any>;
  gatewayCustomerId?: string; // Customer ID in the gateway
}

export interface ChargeLog {
  id: string;
  subscriptionId: string;
  tenantId: string;
  amountCents: number;
  currency: string;
  gatewayCode: string;
  transactionId?: string;
  status: 'attempted' | 'succeeded' | 'failed' | 'retrying' | 'dunning';
  errorMessage?: string;
  errorCode?: string;
  attemptNumber: number;
  nextRetryDate?: Date;
  createdAt: Date;
  raw?: Record<string, any>;
}

export interface ChargeReport {
  date: Date;
  totalAttempted: number;
  totalSucceeded: number;
  totalFailed: number;
  totalRevenue: number;
  failureBreakdown: Record<string, number>;
  charges: ChargeLog[];
}

export class SubscriptionChargeProcessor {
  private supabase: ReturnType<typeof createClient>;
  private gatewayFactory = new GatewayFactory();
  private meteringService: SubscriptionMeteringService;

  constructor(
    supabaseUrl: string,
    supabaseKey: string,
    meteringService: SubscriptionMeteringService
  ) {
    this.supabase = createClient(supabaseUrl, supabaseKey);
    this.meteringService = meteringService;
  }

  /**
   * Main entry point: run daily billing cycle
   * Called by pg_cron at 05:45 UTC every day
   */
  async processDaily(): Promise<ChargeReport> {
    console.log('[SubscriptionChargeProcessor] Starting daily charge cycle');

    // Get reconciliation data
    const reconciliations = await this.meteringService.runDailyReconciliation();
    console.log(`[SubscriptionChargeProcessor] Found ${reconciliations.length} subscriptions to process`);

    const charges: ChargeLog[] = [];
    let totalSucceeded = 0;
    let totalRevenue = 0;
    const failureBreakdown: Record<string, number> = {};

    for (const reconciliation of reconciliations) {
      if (!reconciliation.shouldCharge) {
        console.log(`[Subscription ${reconciliation.subscriptionId}] No charge needed`);
        continue;
      }

      console.log(
        `[Subscription ${reconciliation.subscriptionId}] Processing charge: ${reconciliation.totalCharge} cents`
      );

      const chargeLog = await this.chargeSubscription(reconciliation);
      charges.push(chargeLog);

      if (chargeLog.status === 'succeeded') {
        totalSucceeded++;
        totalRevenue += reconciliation.totalCharge;
      } else {
        failureBreakdown[chargeLog.errorCode || 'unknown'] =
          (failureBreakdown[chargeLog.errorCode || 'unknown'] || 0) + 1;
      }
    }

    const report: ChargeReport = {
      date: new Date(),
      totalAttempted: reconciliations.length,
      totalSucceeded,
      totalFailed: reconciliations.length - totalSucceeded,
      totalRevenue,
      failureBreakdown,
      charges
    };

    console.log(`[SubscriptionChargeProcessor] Cycle complete: ${totalSucceeded}/${reconciliations.length} succeeded`);

    return report;
  }

  /**
   * Charge a single subscription
   */
  private async chargeSubscription(reconciliation: DailyReconciliation): Promise<ChargeLog> {
    const startTime = Date.now();

    try {
      // Get subscription account & gateway config
      const account = await this.getSubscriptionAccount(reconciliation.subscriptionId);
      if (!account) {
        throw new Error('No gateway configured for this subscription');
      }

      // Create gateway adapter
      const gatewayAdapter = this.gatewayFactory.createAdapter({
        code: account.gatewayCode,
        mode: account.gatewayMode,
        apiKey: account.gatewayApiKey,
        apiSecret: account.gatewayApiSecret,
        customConfig: account.gatewayCustomConfig
      });

      // Build charge request
      const chargeRequest: ChargeRequest = {
        tenantId: reconciliation.tenantId,
        subscriptionId: reconciliation.subscriptionId,
        customerId: account.gatewayCustomerId || `cust_${reconciliation.tenantId}`,
        amount: reconciliation.totalCharge,
        currency: 'AED', // TODO: Get from subscription settings
        description: `Subscription charge for ${reconciliation.eventsUsed} events (Base: ${reconciliation.baseCharge}, Overage: ${reconciliation.overageCharge})`,
        metadata: {
          events_used: reconciliation.eventsUsed.toString(),
          base_charge: reconciliation.baseCharge.toString(),
          overage_charge: reconciliation.overageCharge.toString()
        },
        idempotencyKey: `sub_${reconciliation.subscriptionId}_${reconciliation.billingDate.toISOString().split('T')[0]}`
      };

      // Attempt charge
      console.log(`[Subscription ${reconciliation.subscriptionId}] Charging ${reconciliation.totalCharge} via ${account.gatewayCode}`);
      const chargeResponse = await gatewayAdapter.charge(chargeRequest);

      // Log the attempt
      const chargeLog = await this.logCharge({
        subscriptionId: reconciliation.subscriptionId,
        tenantId: reconciliation.tenantId,
        amount: reconciliation.totalCharge,
        currency: 'AED',
        gatewayCode: account.gatewayCode,
        response: chargeResponse
      });

      if (chargeResponse.success) {
        // Update subscription last_charged_date
        await this.supabase
          .from('subscriptions')
          .update({
            last_charged_date: new Date(),
            billing_period_start: new Date(), // Start new period
            billing_period_end: this.getNextBillingDate()
          })
          .eq('id', reconciliation.subscriptionId);

        console.log(`[Subscription ${reconciliation.subscriptionId}] ✓ Charge succeeded: ${chargeResponse.transactionId}`);
      } else {
        console.error(
          `[Subscription ${reconciliation.subscriptionId}] ✗ Charge failed: ${chargeResponse.errorMessage}`
        );

        // Schedule retry
        const nextRetry = this.getNextRetryDate(1); // First retry
        await this.supabase
          .from('subscription_charge_logs')
          .update({
            status: 'retrying',
            next_retry_date: nextRetry,
            attempt_number: 1
          })
          .eq('id', chargeLog.id);
      }

      return chargeLog;
    } catch (error) {
      console.error(
        `[Subscription ${reconciliation.subscriptionId}] Exception during charge:`,
        error
      );

      return {
        id: `err_${Date.now()}`,
        subscriptionId: reconciliation.subscriptionId,
        tenantId: reconciliation.tenantId,
        amountCents: reconciliation.totalCharge,
        currency: 'AED',
        gatewayCode: 'unknown',
        status: 'failed',
        errorMessage: error instanceof Error ? error.message : 'Unknown error',
        attemptNumber: 1,
        createdAt: new Date()
      };
    }
  }

  /**
   * Log a charge attempt
   */
  private async logCharge(params: {
    subscriptionId: string;
    tenantId: string;
    amount: number;
    currency: string;
    gatewayCode: string;
    response: ChargeResponse;
  }): Promise<ChargeLog> {
    const log: ChargeLog = {
      id: `charge_${Date.now()}_${Math.random().toString(36).substr(2, 9)}`,
      subscriptionId: params.subscriptionId,
      tenantId: params.tenantId,
      amountCents: params.amount,
      currency: params.currency,
      gatewayCode: params.gatewayCode,
      transactionId: params.response.transactionId || undefined,
      status: params.response.success ? 'succeeded' : 'failed',
      errorMessage: params.response.errorMessage,
      errorCode: params.response.errorCode,
      attemptNumber: 1,
      createdAt: new Date(),
      raw: params.response.raw
    };

    // Store in database
    const { error } = await this.supabase
      .from('subscription_charge_logs')
      .insert({
        id: log.id,
        subscription_id: log.subscriptionId,
        tenant_id: log.tenantId,
        amount_cents: log.amountCents,
        currency: log.currency,
        gateway_code: log.gatewayCode,
        transaction_id: log.transactionId,
        status: log.status,
        error_message: log.errorMessage,
        error_code: log.errorCode,
        attempt_number: log.attemptNumber,
        created_at: log.createdAt,
        raw: log.raw
      });

    if (error) {
      console.error('[logCharge] Failed to store log:', error);
    }

    return log;
  }

  /**
   * Get subscription's gateway configuration
   */
  private async getSubscriptionAccount(subscriptionId: string): Promise<SubscriptionAccount | null> {
    const { data: subscription, error: subError } = await this.supabase
      .from('subscriptions')
      .select('id, tenant_id')
      .eq('id', subscriptionId)
      .single();

    if (subError || !subscription) {
      return null;
    }

    // Get gateway config from company settings
    const { data: settings, error: settingsError } = await this.supabase
      .from('company_payment_settings')
      .select(
        'payment_gateway_code, payment_gateway_mode, payment_gateway_api_key, payment_gateway_api_secret, payment_gateway_custom_config, payment_gateway_customer_id'
      )
      .eq('tenant_id', subscription.tenant_id)
      .single();

    if (settingsError || !settings) {
      return null;
    }

    return {
      id: subscriptionId,
      tenantId: subscription.tenant_id,
      gatewayCode: settings.payment_gateway_code,
      gatewayMode: settings.payment_gateway_mode,
      gatewayApiKey: this.decrypt(settings.payment_gateway_api_key),
      gatewayApiSecret: settings.payment_gateway_api_secret
        ? this.decrypt(settings.payment_gateway_api_secret)
        : undefined,
      gatewayCustomConfig: settings.payment_gateway_custom_config,
      gatewayCustomerId: settings.payment_gateway_customer_id
    };
  }

  /**
   * Retry failed charges (called daily, finds charges from yesterday that failed)
   */
  async processRetries(): Promise<ChargeLog[]> {
    // Find failed charges that should be retried
    const { data: failedCharges, error } = await this.supabase
      .from('subscription_charge_logs')
      .select('id, subscription_id, attempt_number, next_retry_date')
      .in('status', ['retrying', 'failed'])
      .lt('next_retry_date', new Date());

    if (error || !failedCharges) {
      return [];
    }

    const results: ChargeLog[] = [];

    for (const charge of failedCharges) {
      if (charge.attempt_number >= 3) {
        // Max 3 retries; move to dunning
        await this.supabase
          .from('subscription_charge_logs')
          .update({ status: 'dunning' })
          .eq('id', charge.id);
        continue;
      }

      // TODO: Re-attempt charge
      console.log(`[Retry] Attempting retry for ${charge.subscription_id} (attempt ${charge.attempt_number + 1})`);
    }

    return results;
  }

  /**
   * Helper: get next billing date (30 days from now)
   */
  private getNextBillingDate(): Date {
    const date = new Date();
    date.setDate(date.getDate() + 30);
    return date;
  }

  /**
   * Helper: get next retry date (exponential backoff)
   */
  private getNextRetryDate(attemptNumber: number): Date {
    const date = new Date();
    const backoffDays = Math.pow(2, attemptNumber - 1); // 1, 2, 4 days
    date.setDate(date.getDate() + backoffDays);
    return date;
  }

  /**
   * Placeholder for decryption (use your actual encryption key)
   */
  private decrypt(encrypted: string): string {
    // TODO: Implement proper decryption with your encryption key
    return encrypted;
  }
}
