/**
 * PHASE 3: Automatic Contract Enforcement
 * Terms enforced by code, not support tickets
 */

import { createClient } from '@supabase/supabase-js';

export interface ContractTerms {
  subscriptionId: string;

  // Trial
  trialDays?: number;
  trialEndsDate?: Date;
  autoConvertOnTrialEnd: boolean;

  // Lock-in
  commitmentMonths?: number; // 12 for annual
  earlyTerminationFee?: number; // in cents

  // Limits & enforcement
  maxEvents: number; // -1 for unlimited
  hardCapEnabled: boolean; // Block usage over limit? Or just charge overage?

  // Auto-renewal
  autoRenews: boolean;
  renewalNoticeDay?: number; // Send reminder N days before
  cancellationDeadline?: number; // Must cancel N days before renewal

  // Seasonal pause
  pauseAllowed: boolean;
  pauseMonths?: string[]; // ['06', '07'] for June-July

  // Custom fields
  metadata?: Record<string, any>;
}

export class Phase3ContractEnforcementService {
  private supabase: ReturnType<typeof createClient>;

  constructor(supabaseUrl: string, supabaseKey: string) {
    this.supabase = createClient(supabaseUrl, supabaseKey);
  }

  /**
   * Enforce contract on subscription creation
   */
  async enforceOnCreation(subscriptionId: string, terms: ContractTerms): Promise<void> {
    const now = new Date();

    // Set trial end date if trial period
    let trialEndsDate = terms.trialEndsDate;
    if (terms.trialDays && !trialEndsDate) {
      trialEndsDate = new Date(now.getTime() + terms.trialDays * 24 * 60 * 60 * 1000);
    }

    // Set commitment end date
    let commitmentEndsDate: Date | undefined;
    if (terms.commitmentMonths) {
      commitmentEndsDate = new Date(now.getTime() + terms.commitmentMonths * 30 * 24 * 60 * 60 * 1000);
    }

    // Store contract
    await this.supabase
      .from('subscription_contracts')
      .insert({
        subscription_id: subscriptionId,
        created_date: now,
        trial_ends_date: trialEndsDate,
        trial_auto_convert: terms.autoConvertOnTrialEnd,
        commitment_ends_date: commitmentEndsDate,
        early_termination_fee_cents: terms.earlyTerminationFee,
        max_events: terms.maxEvents,
        hard_cap_enabled: terms.hardCapEnabled,
        auto_renews: terms.autoRenews,
        renewal_notice_day: terms.renewalNoticeDay,
        cancellation_deadline_days: terms.cancellationDeadline,
        pause_allowed: terms.pauseAllowed,
        pause_months: terms.pauseMonths,
        terms_json: terms.metadata
      });
  }

  /**
   * Check contract compliance on every action
   */
  async checkCompliance(subscriptionId: string, action: 'create_invoice' | 'add_user' | 'access_report'): Promise<{
    allowed: boolean;
    reason?: string;
    action?: string; // 'charge_overage', 'block', 'warn'
  }> {
    const { data: contract } = await this.supabase
      .from('subscription_contracts')
      .select('*')
      .eq('subscription_id', subscriptionId)
      .single();

    if (!contract) {
      return { allowed: true }; // No contract = no restrictions
    }

    const now = new Date();

    // 1. Trial period: free usage, block after trial unless converted
    if (contract.trial_ends_date) {
      if (now < new Date(contract.trial_ends_date)) {
        return { allowed: true, reason: 'Trial period' };
      } else if (contract.trial_auto_convert) {
        // Should have auto-converted; check if it did
        const { data: sub } = await this.supabase
          .from('subscriptions')
          .select('status')
          .eq('id', subscriptionId)
          .single();

        if (sub.status !== 'active') {
          return {
            allowed: false,
            reason: 'Trial ended and auto-conversion failed',
            action: 'block'
          };
        }
      }
    }

    // 2. Commitment: prevent cancellation within commitment period
    if (contract.commitment_ends_date && now < new Date(contract.commitment_ends_date)) {
      if (action === 'cancel_subscription') {
        return {
          allowed: false,
          reason: `Commitment until ${contract.commitment_ends_date}. Early termination fee: $${(contract.early_termination_fee_cents / 100).toFixed(2)}`,
          action: 'charge_early_termination_fee'
        };
      }
    }

    // 3. Event limits: enforce hard cap
    if (contract.max_events > 0 && contract.hard_cap_enabled && action === 'create_invoice') {
      const { data: events } = await this.supabase
        .from('subscription_events')
        .select('quantity')
        .eq('subscription_id', subscriptionId);

      const totalEvents = (events || []).reduce((sum, e) => sum + e.quantity, 0);

      if (totalEvents >= contract.max_events) {
        return {
          allowed: false,
          reason: `Reached event limit of ${contract.max_events}. Upgrade to Professional for unlimited.`,
          action: 'block'
        };
      }
    }

    // 4. Seasonal pause: allow usage during pause months
    if (contract.pause_allowed && contract.pause_months) {
      const currentMonth = String(now.getMonth() + 1).padStart(2, '0');
      const { data: pauseConfig } = await this.supabase
        .from('subscription_seasonal_pauses')
        .select('id')
        .eq('subscription_id', subscriptionId)
        .contains('pause_months', [currentMonth])
        .single();

      if (pauseConfig) {
        return {
          allowed: false,
          reason: 'Subscription paused for this month',
          action: 'block'
        };
      }
    }

    return { allowed: true };
  }

  /**
   * RPC: Check if invoice creation is allowed (called before INSERT in invoicing)
   */
  async canCreateInvoice(subscriptionId: string): Promise<boolean> {
    const compliance = await this.checkCompliance(subscriptionId, 'create_invoice');
    return compliance.allowed;
  }

  /**
   * Auto-convert trial to paid
   */
  async autoConvertTrial(subscriptionId: string): Promise<void> {
    const { data: contract } = await this.supabase
      .from('subscription_contracts')
      .select('*')
      .eq('subscription_id', subscriptionId)
      .single();

    if (!contract || !contract.trial_auto_convert) return;

    const now = new Date();
    if (now <= new Date(contract.trial_ends_date)) return; // Still in trial

    // Charge first month
    const { data: processor } = await this.supabase.rpc('subscriptions.daily_charge_reconciliation');

    // Update subscription status
    await this.supabase
      .from('subscriptions')
      .update({ status: 'active', billing_period_start: now })
      .eq('id', subscriptionId);

    // Send email
    await this.sendEmail(subscriptionId, 'trial_converted', {
      trialEndsDate: contract.trial_ends_date,
      firstChargeAmount: 29900 // TODO: get actual amount
    });
  }

  /**
   * Handle auto-renewal (called 30 days before commitment/renewal date)
   */
  async handleAutoRenewal(subscriptionId: string): Promise<void> {
    const { data: contract } = await this.supabase
      .from('subscription_contracts')
      .select('*')
      .eq('subscription_id', subscriptionId)
      .single();

    if (!contract || !contract.auto_renews) return;

    const now = new Date();
    const renewalDate = new Date(contract.commitment_ends_date || contract.created_date);

    // Check if within renewal notice period
    const daysUntilRenewal = Math.floor((renewalDate.getTime() - now.getTime()) / (24 * 60 * 60 * 1000));
    const noticeDay = contract.renewal_notice_day || 30;

    if (daysUntilRenewal === noticeDay) {
      // Send reminder: "Your subscription renews in N days. Cancel by [date] if you don't want to renew."
      await this.sendEmail(subscriptionId, 'renewal_reminder', {
        renewalDate,
        cancellationDeadline: new Date(renewalDate.getTime() - (contract.cancellation_deadline_days || 0) * 24 * 60 * 60 * 1000)
      });
    }

    // Auto-renew on renewal date
    if (daysUntilRenewal === 0) {
      // Extend commitment by another period
      await this.supabase
        .from('subscription_contracts')
        .update({
          commitment_ends_date: new Date(renewalDate.getTime() + 365 * 24 * 60 * 60 * 1000)
        })
        .eq('subscription_id', subscriptionId);

      await this.sendEmail(subscriptionId, 'renewed', { renewalDate });
    }
  }

  /**
   * Enforce cancellation deadline
   */
  async enforcesCancellationDeadline(subscriptionId: string): Promise<{ canCancel: boolean; deadline?: Date }> {
    const { data: contract } = await this.supabase
      .from('subscription_contracts')
      .select('*')
      .eq('subscription_id', subscriptionId)
      .single();

    if (!contract || !contract.commitment_ends_date) {
      return { canCancel: true };
    }

    const now = new Date();
    const commitmentEnds = new Date(contract.commitment_ends_date);
    const cancellationDeadline = new Date(
      commitmentEnds.getTime() - (contract.cancellation_deadline_days || 30) * 24 * 60 * 60 * 1000
    );

    if (now > cancellationDeadline) {
      return {
        canCancel: false,
        deadline: cancellationDeadline
      };
    }

    return { canCancel: true, deadline: cancellationDeadline };
  }

  /**
   * Handle seasonal pause (enable/disable)
   */
  async setPause(subscriptionId: string, months: string[], enabled: boolean): Promise<void> {
    const { data: contract } = await this.supabase
      .from('subscription_contracts')
      .select('pause_allowed')
      .eq('subscription_id', subscriptionId)
      .single();

    if (!contract?.pause_allowed) {
      throw new Error('Seasonal pause not allowed for this subscription');
    }

    if (enabled) {
      await this.supabase
        .from('subscription_seasonal_pauses')
        .insert({
          subscription_id: subscriptionId,
          pause_months: months,
          enabled: true
        });
    } else {
      await this.supabase
        .from('subscription_seasonal_pauses')
        .delete()
        .eq('subscription_id', subscriptionId);
    }
  }

  /**
   * Send contract-related emails
   */
  private async sendEmail(subscriptionId: string, template: string, data: any): Promise<void> {
    // Get company email
    const { data: sub } = await this.supabase
      .from('subscriptions')
      .select('tenant_id')
      .eq('id', subscriptionId)
      .single();

    const { data: company } = await this.supabase
      .from('companies')
      .select('email')
      .eq('id', sub.tenant_id)
      .single();

    // Send via Resend or similar
    // await sendEmail({ to: company.email, template, data });
  }
}
