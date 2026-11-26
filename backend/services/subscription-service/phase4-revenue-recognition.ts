/**
 * PHASE 4: Revenue Recognition + Accounting Integration
 * Auto-post to customer's accounting software by GAAP/IFRS rules
 */

import { createClient } from '@supabase/supabase-js';

export interface RevenueRecognitionRule {
  code: string;
  name: string;
  recognitionMethod: 'immediate' | 'ratable' | 'milestone' | 'completion';

  // Ratable: recognize ratably over period
  ratablePeriodDays?: number;

  // Milestone: recognize on completion
  milestoneChecks?: string[]; // ['invoice_sent', 'payment_received', 'work_completed']

  // Completion: recognize when 100% done
  completionIndicator?: string; // SQL condition to check completion

  country?: string; // Apply to subscriptions in this country
  industry?: string; // Apply to subscriptions in this industry
}

export interface JournalEntry {
  id: string;
  date: Date;
  reference: string; // Invoice ID, subscription ID, etc.

  entries: Array<{
    accountCode: string;
    accountName: string;
    debit: number; // in cents
    credit: number; // in cents
    taxCode?: string;
    dimensions?: Record<string, string>; // Cost center, project, etc.
  }>;

  currency: string;
  status: 'draft' | 'posted' | 'reconciled';
  exportedTo?: string[]; // ['xero', 'quickbooks']
}

export class Phase4RevenueRecognitionService {
  private supabase: ReturnType<typeof createClient>;

  constructor(supabaseUrl: string, supabaseKey: string) {
    this.supabase = createClient(supabaseUrl, supabaseKey);
  }

  /**
   * Recognize revenue when invoice is created
   */
  async recognizeOnInvoiceCreation(invoiceId: string): Promise<JournalEntry> {
    const { data: invoice } = await this.supabase
      .from('subscription_invoices')
      .select('*, subscriptions(*, companies(country))')
      .eq('id', invoiceId)
      .single();

    // Get recognition rule for this subscription's industry
    const rule = await this.getRecognitionRule(
      invoice.subscriptions.tenant_id,
      invoice.subscriptions.companies.country
    );

    const journalEntry: JournalEntry = {
      id: `JE_${invoiceId}_${Date.now()}`,
      date: new Date(),
      reference: invoiceId,
      entries: [],
      currency: 'AED',
      status: 'draft'
    };

    // Get account mappings
    const { data: accounts } = await this.supabase
      .from('company_account_mappings')
      .select('*')
      .eq('tenant_id', invoice.subscriptions.tenant_id)
      .single();

    if (rule.recognitionMethod === 'immediate') {
      // Full recognition immediately
      journalEntry.entries = [
        {
          accountCode: accounts.receivables_account || '1200',
          accountName: 'Accounts Receivable',
          debit: invoice.total,
          credit: 0
        },
        {
          accountCode: accounts.revenue_account || '4000',
          accountName: 'Subscription Revenue',
          debit: 0,
          credit: invoice.total,
          taxCode: 'REVENUE'
        }
      ];
    } else if (rule.recognitionMethod === 'ratable') {
      // Recognize ratably over period
      const ratableDays = rule.ratablePeriodDays || 30;
      const dailyAmount = Math.round(invoice.total / ratableDays);

      // Record entire AR, but only recognize revenue for today's portion
      journalEntry.entries = [
        {
          accountCode: accounts.receivables_account || '1200',
          accountName: 'Accounts Receivable',
          debit: invoice.total,
          credit: 0
        },
        {
          accountCode: accounts.deferred_revenue_account || '2300',
          accountName: 'Deferred Revenue',
          debit: 0,
          credit: invoice.total - dailyAmount,
          taxCode: 'DEFERRED'
        },
        {
          accountCode: accounts.revenue_account || '4000',
          accountName: 'Subscription Revenue',
          debit: 0,
          credit: dailyAmount,
          taxCode: 'REVENUE'
        }
      ];

      // Schedule daily recognition
      await this.scheduleRatableRecognition(invoiceId, ratableDays, dailyAmount);
    } else if (rule.recognitionMethod === 'milestone') {
      // Don't recognize yet; wait for milestones
      journalEntry.entries = [
        {
          accountCode: accounts.receivables_account || '1200',
          accountName: 'Accounts Receivable',
          debit: invoice.total,
          credit: 0
        },
        {
          accountCode: accounts.deferred_revenue_account || '2300',
          accountName: 'Deferred Revenue - Milestone Based',
          debit: 0,
          credit: invoice.total,
          taxCode: 'DEFERRED'
        }
      ];
    }

    // Store journal entry
    await this.storeJournalEntry(journalEntry);

    // Export to customer's accounting software
    await this.exportJournalEntry(journalEntry, invoice.subscriptions.tenant_id);

    return journalEntry;
  }

  /**
   * Recognize milestone (e.g., payment received)
   */
  async recognizeOnMilestone(invoiceId: string, milestone: string): Promise<JournalEntry | null> {
    const { data: invoice } = await this.supabase
      .from('subscription_invoices')
      .select('*')
      .eq('id', invoiceId)
      .single();

    const rule = await this.getRecognitionRule(
      invoice.tenant_id,
      'AED' // TODO: get country
    );

    if (!rule.milestoneChecks || !rule.milestoneChecks.includes(milestone)) {
      return null;
    }

    // Create reversal + recognition entry
    const { data: accounts } = await this.supabase
      .from('company_account_mappings')
      .select('*')
      .eq('tenant_id', invoice.tenant_id)
      .single();

    const journalEntry: JournalEntry = {
      id: `JE_${invoiceId}_${milestone}_${Date.now()}`,
      date: new Date(),
      reference: `${invoiceId}:${milestone}`,
      entries: [
        {
          accountCode: accounts.deferred_revenue_account || '2300',
          accountName: 'Deferred Revenue',
          debit: invoice.total,
          credit: 0
        },
        {
          accountCode: accounts.revenue_account || '4000',
          accountName: 'Subscription Revenue',
          debit: 0,
          credit: invoice.total,
          taxCode: 'REVENUE'
        }
      ],
      currency: 'AED',
      status: 'draft'
    };

    await this.storeJournalEntry(journalEntry);
    await this.exportJournalEntry(journalEntry, invoice.tenant_id);

    return journalEntry;
  }

  /**
   * Schedule daily ratable recognition
   */
  private async scheduleRatableRecognition(invoiceId: string, ratableDays: number, dailyAmount: number): Promise<void> {
    for (let day = 1; day <= ratableDays; day++) {
      const recognitionDate = new Date();
      recognitionDate.setDate(recognitionDate.getDate() + day);

      await this.supabase
        .from('revenue_recognition_schedule')
        .insert({
          invoice_id: invoiceId,
          recognition_date: recognitionDate,
          amount_cents: dailyAmount,
          status: 'pending'
        });
    }
  }

  /**
   * Process daily revenue recognition (called by pg_cron)
   */
  async processDailyRecognition(): Promise<JournalEntry[]> {
    const { data: scheduled } = await this.supabase
      .from('revenue_recognition_schedule')
      .select('*')
      .eq('status', 'pending')
      .lte('recognition_date', new Date());

    const entries: JournalEntry[] = [];

    for (const item of scheduled || []) {
      const { data: invoice } = await this.supabase
        .from('subscription_invoices')
        .select('*')
        .eq('id', item.invoice_id)
        .single();

      const { data: accounts } = await this.supabase
        .from('company_account_mappings')
        .select('*')
        .eq('tenant_id', invoice.tenant_id)
        .single();

      const journalEntry: JournalEntry = {
        id: `JE_${item.invoice_id}_daily_${item.recognition_date}`,
        date: new Date(item.recognition_date),
        reference: `${item.invoice_id}:daily`,
        entries: [
          {
            accountCode: accounts.deferred_revenue_account || '2300',
            accountName: 'Deferred Revenue',
            debit: item.amount_cents,
            credit: 0
          },
          {
            accountCode: accounts.revenue_account || '4000',
            accountName: 'Subscription Revenue',
            debit: 0,
            credit: item.amount_cents,
            taxCode: 'REVENUE'
          }
        ],
        currency: 'AED',
        status: 'draft'
      };

      await this.storeJournalEntry(journalEntry);
      entries.push(journalEntry);

      // Mark as processed
      await this.supabase
        .from('revenue_recognition_schedule')
        .update({ status: 'recognized' })
        .eq('id', item.id);
    }

    return entries;
  }

  /**
   * Store journal entry in database
   */
  private async storeJournalEntry(entry: JournalEntry): Promise<void> {
    await this.supabase
      .from('journal_entries')
      .insert({
        id: entry.id,
        date: entry.date,
        reference: entry.reference,
        entries: entry.entries,
        currency: entry.currency,
        status: entry.status
      });
  }

  /**
   * Export to customer's accounting software
   */
  async exportJournalEntry(entry: JournalEntry, tenantId: string): Promise<void> {
    const { data: integrations } = await this.supabase
      .from('accounting_integrations')
      .select('platform, api_token')
      .eq('tenant_id', tenantId);

    for (const integration of integrations || []) {
      if (integration.platform === 'xero') {
        await this.exportToXero(entry, integration.api_token);
      } else if (integration.platform === 'quickbooks') {
        await this.exportToQuickBooks(entry, integration.api_token);
      } else if (integration.platform === 'sap') {
        await this.exportToSAP(entry, integration.api_token);
      }
    }

    // Mark as exported
    await this.supabase
      .from('journal_entries')
      .update({ exported_to: integrations?.map(i => i.platform) || [] })
      .eq('id', entry.id);
  }

  private async exportToXero(entry: JournalEntry, apiToken: string): Promise<void> {
    const payload = {
      Journals: [{
        Status: 'DRAFT',
        LineItems: entry.entries.map(e => ({
          LineItemID: `${entry.id}_${e.accountCode}`,
          Description: `${entry.reference}: ${e.accountName}`,
          AccountCode: e.accountCode,
          Tracking: e.dimensions ? Object.entries(e.dimensions).map(([k, v]) => ({ Name: k, Option: v })) : [],
          DebitAmount: e.debit / 100,
          CreditAmount: e.credit / 100,
          TaxType: e.taxCode || 'Tax on Sales'
        }))
      }]
    };

    await fetch('https://api.xero.com/api.xro/2.0/Journals', {
      method: 'POST',
      headers: { Authorization: `Bearer ${apiToken}`, 'Content-Type': 'application/json' },
      body: JSON.stringify(payload)
    });
  }

  private async exportToQuickBooks(entry: JournalEntry, apiToken: string): Promise<void> {
    // QuickBooks API: Create journal entry
    // Similar pattern...
  }

  private async exportToSAP(entry: JournalEntry, apiToken: string): Promise<void> {
    // SAP API: Create journal entry
    // Similar pattern...
  }

  /**
   * Get recognition rule for subscription
   */
  private async getRecognitionRule(tenantId: string, country: string): Promise<RevenueRecognitionRule> {
    const { data: rule } = await this.supabase
      .from('revenue_recognition_rules')
      .select('*')
      .eq('tenant_id', tenantId)
      .eq('country', country)
      .single();

    if (rule) return rule;

    // Default: immediate recognition
    return {
      code: 'default',
      name: 'Immediate Recognition',
      recognitionMethod: 'immediate',
      country
    };
  }
}
