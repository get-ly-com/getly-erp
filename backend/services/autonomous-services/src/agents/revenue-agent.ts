import { getDatabase } from '../lib/database';
import { logger } from '../lib/logger';
import { approvalWorkflow } from '../lib/approval-workflow';

export class RevenueAgent {
  private db = getDatabase();

  async analyzeRevenueOptimization(tenantId: string): Promise<void> {
    try {
      const { data: company } = await this.db
        .from('companies')
        .select('*')
        .eq('id', tenantId)
        .single();

      if (!company) {
        logger.warn('Company not found', { tenantId });
        return;
      }

      await this.analyzePricingStrategy(tenantId, company);
      await this.analyzeNoShowFees(tenantId, company);
      await this.analyzeLateFees(tenantId, company);
      await this.analyzeRevenueLeaks(tenantId, company);
      await this.analyzeRevenueStacking(tenantId, company);
      await this.analyzeDynamicPricing(tenantId, company);
    } catch (error) {
      logger.error('Revenue analysis failed', error, { tenantId });
    }
  }

  private async analyzePricingStrategy(tenantId: string, company: any): Promise<void> {
    try {
      const { data: transactions } = await this.db
        .from('transactions')
        .select('amount, service_type')
        .eq('tenant_id', tenantId)
        .gte('created_at', new Date(Date.now() - 90 * 24 * 60 * 60 * 1000).toISOString());

      if (!transactions || transactions.length === 0) {
        return;
      }

      // Analyze price distribution by service
      const serviceGroups: Record<string, number[]> = {};
      for (const t of transactions) {
        if (!serviceGroups[t.service_type]) {
          serviceGroups[t.service_type] = [];
        }
        serviceGroups[t.service_type].push(t.amount);
      }

      // Calculate average price per service
      for (const [service, amounts] of Object.entries(serviceGroups)) {
        const avgPrice = amounts.reduce((a, b) => a + b, 0) / amounts.length;
        const stdDev = this.calculateStdDev(amounts);
        const cv = stdDev / avgPrice; // Coefficient of variation

        // High variation suggests pricing opportunity
        if (cv > 0.3 && amounts.length > 10) {
          const recommendedPrice = this.getRecommendedPrice(amounts, company.industry);

          await approvalWorkflow.queueRecommendation(tenantId, 'revenue', {
            title: `Price optimization for ${service}`,
            description: `Current average: $${avgPrice.toFixed(2)}. Recommended: $${recommendedPrice.toFixed(2)}. This could increase revenue by ${((recommendedPrice - avgPrice) / avgPrice * 100).toFixed(1)}%.`,
            industry: company.industry,
            data: {
              optimization_type: 'pricing',
              service: service,
              current_price: avgPrice,
              recommended_price: recommendedPrice,
              potential_revenue_increase: (recommendedPrice - avgPrice) * amounts.length * 12,
            },
          });
        }
      }
    } catch (error) {
      logger.warn('Pricing strategy analysis failed', error, { tenantId });
    }
  }

  private async analyzeNoShowFees(tenantId: string, company: any): Promise<void> {
    try {
      // Check if appointments/bookings exist
      const { data: bookings } = await this.db
        .from('bookings')
        .select('status')
        .eq('tenant_id', tenantId)
        .gte('created_at', new Date(Date.now() - 30 * 24 * 60 * 60 * 1000).toISOString());

      if (!bookings || bookings.length === 0) {
        return;
      }

      const noShows = bookings.filter(b => b.status === 'no_show').length;
      const noShowRate = noShows / bookings.length;

      if (noShowRate > 0.05) {
        // More than 5% no-show rate
        const avgBookingValue = await this.getAverageBookingValue(tenantId);
        const potentialRevenue = noShows * avgBookingValue * 12; // Annualized

        await approvalWorkflow.queueRecommendation(tenantId, 'revenue', {
          title: 'Implement no-show fee policy',
          description: `No-show rate: ${(noShowRate * 100).toFixed(1)}% (${noShows}/${bookings.length} bookings). Implementing $${avgBookingValue.toFixed(0)} no-show fees could recover $${potentialRevenue.toFixed(0)}/year.`,
          industry: company.industry,
          data: {
            fee_type: 'no_show',
            no_show_rate: noShowRate,
            no_show_count: noShows,
            recommended_fee: avgBookingValue,
            potential_annual_revenue: potentialRevenue,
          },
        });
      }
    } catch (error) {
      logger.warn('No-show fees analysis failed', error, { tenantId });
    }
  }

  private async analyzeLateFees(tenantId: string, company: any): Promise<void> {
    try {
      // Check for late payments
      const { data: payments } = await this.db
        .from('payments')
        .select('due_date, payment_date, amount')
        .eq('tenant_id', tenantId)
        .gte('created_at', new Date(Date.now() - 90 * 24 * 60 * 60 * 1000).toISOString());

      if (!payments || payments.length === 0) {
        return;
      }

      const latePayments = payments.filter(p => {
        const dueDate = new Date(p.due_date);
        const paymentDate = new Date(p.payment_date);
        return paymentDate > dueDate;
      });

      if (latePayments.length > 0) {
        const latePaymentRate = latePayments.length / payments.length;
        const totalLateAmount = latePayments.reduce((sum, p) => sum + p.amount, 0);
        const avgLateFee = (totalLateAmount * 0.02); // 2% late fee

        await approvalWorkflow.queueRecommendation(tenantId, 'revenue', {
          title: 'Implement late payment fees',
          description: `${latePayments.length}/${payments.length} payments were late (${(latePaymentRate * 100).toFixed(1)}%). A 2% late fee could generate $${avgLateFee.toFixed(0)}/month.`,
          industry: company.industry,
          data: {
            fee_type: 'late_payment',
            late_payment_rate: latePaymentRate,
            late_payment_count: latePayments.length,
            potential_monthly_revenue: avgLateFee,
          },
        });
      }
    } catch (error) {
      logger.warn('Late fees analysis failed', error, { tenantId });
    }
  }

  private async analyzeRevenueLeaks(tenantId: string, company: any): Promise<void> {
    try {
      // Check for unpaid invoices
      const { data: unpaidInvoices } = await this.db
        .from('invoices')
        .select('amount, due_date')
        .eq('tenant_id', tenantId)
        .eq('status', 'unpaid')
        .lt('due_date', new Date().toISOString());

      if (unpaidInvoices && unpaidInvoices.length > 0) {
        const totalUnpaid = unpaidInvoices.reduce((sum, inv) => sum + inv.amount, 0);

        await approvalWorkflow.queueRecommendation(tenantId, 'revenue', {
          title: 'Revenue leak: overdue invoices',
          description: `${unpaidInvoices.length} overdue invoices totaling $${totalUnpaid.toFixed(0)}. Automated collection could recover significant revenue.`,
          industry: company.industry,
          data: {
            leak_type: 'overdue_invoices',
            invoice_count: unpaidInvoices.length,
            total_amount: totalUnpaid,
            days_overdue: unpaidInvoices.map(i => Math.floor((Date.now() - new Date(i.due_date).getTime()) / (24 * 60 * 60 * 1000))),
          },
        });
      }

      // Check for subscription churn
      const { data: cancelledSubscriptions } = await this.db
        .from('subscriptions')
        .select('mrr_lost, reason')
        .eq('tenant_id', tenantId)
        .eq('status', 'cancelled')
        .gte('created_at', new Date(Date.now() - 30 * 24 * 60 * 60 * 1000).toISOString());

      if (cancelledSubscriptions && cancelledSubscriptions.length > 0) {
        const totalMRRLost = cancelledSubscriptions.reduce((sum, s) => sum + s.mrr_lost, 0);

        await approvalWorkflow.queueRecommendation(tenantId, 'revenue', {
          title: 'Revenue leak: subscription churn',
          description: `${cancelledSubscriptions.length} subscriptions cancelled (${totalMRRLost.toFixed(0)} MRR lost). Retention campaign could recover revenue.`,
          industry: company.industry,
          data: {
            leak_type: 'churn',
            cancellation_count: cancelledSubscriptions.length,
            mrr_lost: totalMRRLost,
            common_reason: this.getMostCommonReason(cancelledSubscriptions),
          },
        });
      }
    } catch (error) {
      logger.warn('Revenue leaks analysis failed', error, { tenantId });
    }
  }

  private async analyzeRevenueStacking(tenantId: string, company: any): Promise<void> {
    try {
      const { data: services } = await this.db
        .from('services')
        .select('*')
        .eq('tenant_id', tenantId);

      if (!services || services.length < 2) {
        return;
      }

      // Look for cross-sell opportunities
      const { data: usage } = await this.db
        .from('service_usage')
        .select('service_id, user_id')
        .eq('tenant_id', tenantId)
        .gte('created_at', new Date(Date.now() - 30 * 24 * 60 * 60 * 1000).toISOString());

      if (!usage) return;

      // Find users using multiple services
      const userServices: Record<string, Set<string>> = {};
      for (const u of usage) {
        if (!userServices[u.user_id]) {
          userServices[u.user_id] = new Set();
        }
        userServices[u.user_id].add(u.service_id);
      }

      // Calculate penetration by service
      const totalUsers = Object.keys(userServices).length;
      for (const service of services) {
        const usersOfService = Object.values(userServices).filter(s => s.has(service.id)).length;
        const penetration = usersOfService / totalUsers;

        // Recommend low-penetration services to high-penetration user segments
        if (penetration < 0.5) {
          await approvalWorkflow.queueRecommendation(tenantId, 'revenue', {
            title: `Revenue stacking: promote ${service.name}`,
            description: `${service.name} is used by ${(penetration * 100).toFixed(0)}% of users. Cross-sell to ${(100 - penetration * 100).toFixed(0)}% could increase ARR by ${(service.price * (100 - penetration * 100) / 100).toFixed(0)}.`,
            industry: company.industry,
            data: {
              stacking_type: 'cross_sell',
              service_id: service.id,
              service_name: service.name,
              current_penetration: penetration,
              potential_revenue: service.price * (1 - penetration) * totalUsers * 12,
            },
          });
        }
      }
    } catch (error) {
      logger.warn('Revenue stacking analysis failed', error, { tenantId });
    }
  }

  private async analyzeDynamicPricing(tenantId: string, company: any): Promise<void> {
    try {
      const { data: transactions } = await this.db
        .from('transactions')
        .select('amount, service_type, created_at')
        .eq('tenant_id', tenantId)
        .gte('created_at', new Date(Date.now() - 90 * 24 * 60 * 60 * 1000).toISOString());

      if (!transactions || transactions.length < 20) {
        return;
      }

      // Analyze price by day of week and time
      const timeAnalysis: Record<string, number[]> = {};
      for (const t of transactions) {
        const date = new Date(t.created_at);
        const dayOfWeek = date.getDay();
        const hour = date.getHours();
        const key = `${dayOfWeek}-${Math.floor(hour / 4)}`; // 6-hour buckets

        if (!timeAnalysis[key]) timeAnalysis[key] = [];
        timeAnalysis[key].push(t.amount);
      }

      // Find peak pricing times
      let peakPeriod = { period: '', avgPrice: 0 };
      for (const [period, prices] of Object.entries(timeAnalysis)) {
        const avgPrice = prices.reduce((a, b) => a + b, 0) / prices.length;
        if (avgPrice > peakPeriod.avgPrice) {
          peakPeriod = { period, avgPrice };
        }
      }

      if (peakPeriod.avgPrice > 0) {
        await approvalWorkflow.queueRecommendation(tenantId, 'revenue', {
          title: 'Dynamic pricing opportunity',
          description: `Peak demand period ${peakPeriod.period} has ${((peakPeriod.avgPrice / Object.values(timeAnalysis).reduce((a, prices) => a + (prices.reduce((x, y) => x + y, 0) / prices.length), 0) / Object.values(timeAnalysis).length - 1) * 100).toFixed(0)}% higher average price. Implement dynamic pricing to capture ${((peakPeriod.avgPrice * 0.1)).toFixed(0)}/month.`,
          industry: company.industry,
          data: {
            strategy: 'dynamic_pricing',
            peak_period: peakPeriod.period,
            peak_avg_price: peakPeriod.avgPrice,
            potential_revenue_increase: peakPeriod.avgPrice * 0.1 * 12,
          },
        });
      }
    } catch (error) {
      logger.warn('Dynamic pricing analysis failed', error, { tenantId });
    }
  }

  private calculateStdDev(values: number[]): number {
    const mean = values.reduce((a, b) => a + b, 0) / values.length;
    const squareDiffs = values.map(v => Math.pow(v - mean, 2));
    return Math.sqrt(squareDiffs.reduce((a, b) => a + b, 0) / values.length);
  }

  private getRecommendedPrice(prices: number[], industry?: string): number {
    const sorted = prices.sort((a, b) => a - b);
    const q1 = sorted[Math.floor(sorted.length * 0.25)];
    const q3 = sorted[Math.floor(sorted.length * 0.75)];
    return (q1 + q3) / 2; // Interquartile mean
  }

  private async getAverageBookingValue(tenantId: string): Promise<number> {
    const { data: bookings } = await this.db
      .from('bookings')
      .select('amount')
      .eq('tenant_id', tenantId)
      .gte('created_at', new Date(Date.now() - 30 * 24 * 60 * 60 * 1000).toISOString());

    if (!bookings || bookings.length === 0) return 100;
    return bookings.reduce((sum, b) => sum + (b.amount || 0), 0) / bookings.length;
  }

  private getMostCommonReason(subscriptions: any[]): string {
    const reasons: Record<string, number> = {};
    for (const s of subscriptions) {
      reasons[s.reason] = (reasons[s.reason] || 0) + 1;
    }
    return Object.entries(reasons).sort((a, b) => b[1] - a[1])[0]?.[0] || 'unknown';
  }
}

export const revenueAgent = new RevenueAgent();
