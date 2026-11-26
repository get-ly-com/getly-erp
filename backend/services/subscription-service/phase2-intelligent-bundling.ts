/**
 * PHASE 2: Intelligent Charge Bundling
 * ONE invoice with itemized breakdown: base + overages + add-ons + tax + splits
 */

import { createClient } from '@supabase/supabase-js';

export interface LineItem {
  code: string;
  description: string;
  quantity: number;
  unitPrice: number; // in cents
  totalPrice: number; // in cents
  taxable: boolean;
}

export interface BundledCharge {
  subscriptionId: string;
  invoiceId: string;
  currency: string;
  billingDate: Date;

  lineItems: LineItem[];

  subtotal: number; // in cents
  discount: number; // in cents

  taxLines: Array<{
    name: string; // 'VAT', 'GST', etc.
    rate: number; // 0.05 for 5%
    amount: number; // in cents
  }>;

  revenueSplits?: Array<{
    party: string; // 'platform', 'reseller', 'vendor'
    percentage: number;
    amount: number; // in cents
  }>;

  total: number; // in cents

  // PDF + accounting export
  pdfUrl?: string;
  accountingExport?: {
    journalEntries: Array<{
      account: string;
      debit: number;
      credit: number;
      taxCode?: string;
    }>;
  };
}

export class Phase2IntelligentBundlingService {
  private supabase: ReturnType<typeof createClient>;

  constructor(supabaseUrl: string, supabaseKey: string) {
    this.supabase = createClient(supabaseUrl, supabaseKey);
  }

  /**
   * Build itemized invoice from metering data
   */
  async buildBundledCharge(subscriptionId: string): Promise<BundledCharge> {
    // Get subscription + tier details
    const { data: sub } = await this.supabase
      .from('subscriptions')
      .select(`
        id, tenant_id, tier_id, billing_period_start, billing_period_end,
        tiers(base_fee_cents, per_event_fee_cents, overage_fee_cents, max_events, name)
      `)
      .eq('id', subscriptionId)
      .single();

    // Count events by type
    const { data: events } = await this.supabase
      .from('subscription_events')
      .select('event_type, quantity')
      .eq('subscription_id', subscriptionId)
      .gte('created_at', sub.billing_period_start)
      .lt('created_at', sub.billing_period_end);

    const eventsByType = new Map<string, number>();
    let totalEvents = 0;
    for (const event of events || []) {
      eventsByType.set(event.event_type, (eventsByType.get(event.event_type) || 0) + event.quantity);
      totalEvents += event.quantity;
    }

    // Get add-on packs (industry packs, templates, etc.)
    const { data: addOns } = await this.supabase
      .from('subscription_add_ons')
      .select('id, name, monthly_price_cents')
      .eq('subscription_id', subscriptionId)
      .eq('active', true);

    // Get company location for tax
    const { data: company } = await this.supabase
      .from('companies')
      .select('country, tax_id')
      .eq('id', sub.tenant_id)
      .single();

    // Build line items
    const lineItems: LineItem[] = [];

    // 1. Base subscription tier
    lineItems.push({
      code: 'TIER_BASE',
      description: `${sub.tiers.name} Tier - Monthly Subscription`,
      quantity: 1,
      unitPrice: sub.tiers.base_fee_cents,
      totalPrice: sub.tiers.base_fee_cents,
      taxable: true
    });

    // 2. Event-based charges (by type)
    for (const [eventType, qty] of eventsByType) {
      const withinLimit = sub.tiers.max_events === -1 ? true : (qty <= sub.tiers.max_events);

      if (withinLimit && sub.tiers.per_event_fee_cents > 0) {
        lineItems.push({
          code: `EVENT_${eventType.toUpperCase()}`,
          description: `${qty} × ${eventType}`,
          quantity: qty,
          unitPrice: sub.tiers.per_event_fee_cents,
          totalPrice: qty * sub.tiers.per_event_fee_cents,
          taxable: true
        });
      }
    }

    // 3. Overage charges
    if (sub.tiers.max_events > 0 && totalEvents > sub.tiers.max_events) {
      const overageQty = totalEvents - sub.tiers.max_events;
      lineItems.push({
        code: 'OVERAGE',
        description: `Overage: ${overageQty} events over limit`,
        quantity: overageQty,
        unitPrice: sub.tiers.overage_fee_cents,
        totalPrice: overageQty * sub.tiers.overage_fee_cents,
        taxable: true
      });
    }

    // 4. Add-on packs
    for (const addon of addOns || []) {
      lineItems.push({
        code: `ADDON_${addon.id}`,
        description: addon.name,
        quantity: 1,
        unitPrice: addon.monthly_price_cents,
        totalPrice: addon.monthly_price_cents,
        taxable: true
      });
    }

    // Calculate subtotal and taxes
    const subtotal = lineItems.reduce((sum, li) => sum + li.totalPrice, 0);
    const taxableAmount = lineItems
      .filter(li => li.taxable)
      .reduce((sum, li) => sum + li.totalPrice, 0);

    // Get tax rules by country (VAT, GST, etc.)
    const { data: taxRules } = await this.supabase
      .from('tax_rules')
      .select('name, rate')
      .eq('country', company.country)
      .eq('active', true);

    const taxLines = (taxRules || []).map(rule => ({
      name: rule.name,
      rate: rule.rate / 100,
      amount: Math.round(taxableAmount * (rule.rate / 100))
    }));

    const totalTax = taxLines.reduce((sum, t) => sum + t.amount, 0);

    // Check for discounts (loyalty, prepay, volume)
    let discount = 0;
    const { data: discountRecord } = await this.supabase
      .from('subscription_discounts')
      .select('code, amount_cents, percentage')
      .eq('subscription_id', subscriptionId)
      .eq('active', true)
      .single();

    if (discountRecord) {
      discount = discountRecord.amount_cents || Math.round((subtotal + totalTax) * (discountRecord.percentage / 100));
    }

    const total = subtotal + totalTax - discount;

    // Revenue splits (if reseller or multi-party)
    const revenueSplits = await this.buildRevenueSplits(sub.tenant_id, total);

    // Create invoice record
    const invoiceId = `INV_${subscriptionId}_${Date.now()}`;

    const bundledCharge: BundledCharge = {
      subscriptionId,
      invoiceId,
      currency: 'AED',
      billingDate: new Date(),
      lineItems,
      subtotal,
      discount,
      taxLines,
      revenueSplits,
      total,
      pdfUrl: `https://api.get-ly.com/invoices/${invoiceId}.pdf`,
      accountingExport: await this.buildAccountingExport(
        sub.tenant_id,
        lineItems,
        taxLines,
        discount,
        total
      )
    };

    // Store in database
    await this.supabase
      .from('subscription_invoices')
      .insert({
        id: invoiceId,
        subscription_id: subscriptionId,
        tenant_id: sub.tenant_id,
        billing_period_start: sub.billing_period_start,
        billing_period_end: sub.billing_period_end,
        line_items: lineItems,
        subtotal,
        discount,
        tax_lines: taxLines,
        total,
        status: 'draft',
        created_at: new Date()
      });

    return bundledCharge;
  }

  /**
   * Build revenue splits (platform + reseller + vendor)
   */
  private async buildRevenueSplits(tenantId: string, totalAmount: number): Promise<Array<any>> {
    const { data: config } = await this.supabase
      .from('revenue_split_configs')
      .select('platform_pct, reseller_pct, vendor_pct')
      .eq('tenant_id', tenantId)
      .single();

    if (!config) return [];

    return [
      {
        party: 'platform',
        percentage: config.platform_pct,
        amount: Math.round(totalAmount * (config.platform_pct / 100))
      },
      {
        party: 'reseller',
        percentage: config.reseller_pct,
        amount: Math.round(totalAmount * (config.reseller_pct / 100))
      },
      {
        party: 'vendor',
        percentage: config.vendor_pct,
        amount: Math.round(totalAmount * (config.vendor_pct / 100))
      }
    ];
  }

  /**
   * Generate accounting export (journal entries)
   */
  private async buildAccountingExport(
    tenantId: string,
    lineItems: LineItem[],
    taxLines: Array<{ name: string; amount: number }>,
    discount: number,
    total: number
  ): Promise<BundledCharge['accountingExport']> {
    // Get account codes from company settings
    const { data: accountCodes } = await this.supabase
      .from('company_account_mappings')
      .select('revenue_account, tax_liability_account, receivables_account')
      .eq('tenant_id', tenantId)
      .single();

    const journalEntries = [
      // Debit AR (accounts receivable)
      {
        account: accountCodes?.receivables_account || '1200',
        debit: total,
        credit: 0,
        taxCode: undefined
      },
      // Credit revenue (by line item category)
      {
        account: accountCodes?.revenue_account || '4000',
        debit: 0,
        credit: lineItems.reduce((sum, li) => sum + li.totalPrice, 0),
        taxCode: 'REVENUE'
      },
      // Credit tax liability
      ...(taxLines.length > 0 ? [{
        account: accountCodes?.tax_liability_account || '2110',
        debit: 0,
        credit: taxLines.reduce((sum, t) => sum + t.amount, 0),
        taxCode: 'TAX'
      }] : [])
    ];

    return { journalEntries };
  }

  /**
   * Export to customer's accounting software (Xero, QuickBooks, SAP)
   */
  async exportToAccountingSoftware(bundledCharge: BundledCharge): Promise<void> {
    // Get customer's accounting software integration
    const { data: integration } = await this.supabase
      .from('accounting_integrations')
      .select('platform, api_token')
      .eq('subscription_id', bundledCharge.subscriptionId)
      .single();

    if (!integration) return;

    if (integration.platform === 'xero') {
      await this.exportToXero(bundledCharge, integration.api_token);
    } else if (integration.platform === 'quickbooks') {
      await this.exportToQuickBooks(bundledCharge, integration.api_token);
    }
    // ... etc for other platforms
  }

  private async exportToXero(charge: BundledCharge, apiToken: string): Promise<void> {
    // Xero API: Create invoice
    const payload = {
      Invoices: [{
        Type: 'ACCREC',
        ContactName: 'Getly',
        DueDate: new Date(Date.now() + 30 * 24 * 60 * 60 * 1000),
        Status: 'DRAFT',
        LineItems: charge.lineItems.map(li => ({
          Description: li.description,
          Quantity: li.quantity,
          UnitAmount: li.unitPrice / 100,
          AccountCode: '200' // Revenue account
        }))
      }]
    };

    await fetch('https://api.xero.com/api.xro/2.0/Invoices', {
      method: 'POST',
      headers: { Authorization: `Bearer ${apiToken}`, 'Content-Type': 'application/json' },
      body: JSON.stringify(payload)
    });
  }

  private async exportToQuickBooks(charge: BundledCharge, apiToken: string): Promise<void> {
    // QuickBooks API: Create invoice
    // Similar pattern...
  }
}
