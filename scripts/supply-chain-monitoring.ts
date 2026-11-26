/**
 * Supply Chain OS - Real-time Monitoring & KPI Dashboard
 * Tracks metrics across all 4 layers
 */

import { createClient } from '@supabase/supabase-js';

const supabase = createClient(process.env.SUPABASE_URL, process.env.SUPABASE_SERVICE_KEY);

interface SCMetrics {
  timestamp: Date;
  auctions_last_24h: number;
  avg_cost_savings_pct: number;
  disruptions_caught_early: number;
  financing_approval_rate: number;
  compliance_errors: number;
  avg_supplier_rank_score: number;
  active_suppliers: number;
  companies_active: number;
}

class SupplyChainMonitor {
  private metrics: SCMetrics[] = [];

  async getMetrics(): Promise<SCMetrics> {
    const [auctions, savings, disruptions, financing, compliance, scores, suppliers, companies] = await Promise.all([
      this.countAuctionsLast24h(),
      this.calculateAvgCostSavings(),
      this.countEarlyDisruptionDetections(),
      this.getFinancingApprovalRate(),
      this.countComplianceErrors(),
      this.getAvgSupplierScore(),
      this.countActiveSuppliers(),
      this.countActiveCompanies(),
    ]);

    const metrics: SCMetrics = {
      timestamp: new Date(),
      auctions_last_24h: auctions,
      avg_cost_savings_pct: savings,
      disruptions_caught_early: disruptions,
      financing_approval_rate: financing,
      compliance_errors: compliance,
      avg_supplier_rank_score: scores,
      active_suppliers: suppliers,
      companies_active: companies,
    };

    this.metrics.push(metrics);
    return metrics;
  }

  private async countAuctionsLast24h(): Promise<number> {
    const { data, error } = await supabase
      .from('supply_mesh.auctions')
      .select('id', { count: 'exact', head: true })
      .gte('created_at', new Date(Date.now() - 24 * 60 * 60 * 1000).toISOString());

    return error ? 0 : data?.length || 0;
  }

  private async calculateAvgCostSavings(): Promise<number> {
    const { data, error } = await supabase.rpc('supply_mesh.calculate_avg_savings', {});
    return error ? 0 : (data?.[0]?.avg_savings || 0);
  }

  private async countEarlyDisruptionDetections(): Promise<number> {
    const { data, error } = await supabase
      .from('disruption.events')
      .select('id', { count: 'exact', head: true })
      .gte('detection_days_early', 60)
      .gte('created_at', new Date(Date.now() - 24 * 60 * 60 * 1000).toISOString());

    return error ? 0 : data?.length || 0;
  }

  private async getFinancingApprovalRate(): Promise<number> {
    const { data: approved } = await supabase
      .from('capital.financing_offers')
      .select('id', { count: 'exact', head: true })
      .eq('status', 'approved');

    const { data: total } = await supabase
      .from('capital.financing_offers')
      .select('id', { count: 'exact', head: true });

    const totalCount = total?.length || 1;
    const approvedCount = approved?.length || 0;
    return (approvedCount / totalCount) * 100;
  }

  private async countComplianceErrors(): Promise<number> {
    const { data, error } = await supabase
      .from('industry.audit_trail')
      .select('id', { count: 'exact', head: true })
      .eq('error_type', 'compliance_violation')
      .gte('created_at', new Date(Date.now() - 24 * 60 * 60 * 1000).toISOString());

    return error ? 0 : data?.length || 0;
  }

  private async getAvgSupplierScore(): Promise<number> {
    const { data, error } = await supabase.rpc('supply_mesh.get_avg_supplier_score', {});
    return error ? 0 : (data?.[0]?.avg_score || 0);
  }

  private async countActiveSuppliers(): Promise<number> {
    const { data, error } = await supabase
      .from('supply_mesh.suppliers')
      .select('id', { count: 'exact', head: true })
      .eq('is_active', true);

    return error ? 0 : data?.length || 0;
  }

  private async countActiveCompanies(): Promise<number> {
    const { data, error } = await supabase
      .from('public.tenant_members')
      .select('tenant_id', { count: 'exact', head: true });

    return error ? 0 : data?.length || 0;
  }

  async exportMetrics(): Promise<string> {
    return JSON.stringify(this.metrics, null, 2);
  }

  async createAlerts(metrics: SCMetrics): Promise<string[]> {
    const alerts: string[] = [];

    if (metrics.auctions_last_24h === 0) {
      alerts.push('⚠️ No auctions in last 24h - check system health');
    }

    if (metrics.avg_cost_savings_pct < 10) {
      alerts.push(`⚠️ Cost savings low (${metrics.avg_cost_savings_pct.toFixed(1)}%) - review supplier scores`);
    }

    if (metrics.financing_approval_rate < 80) {
      alerts.push(`⚠️ Financing approval rate low (${metrics.financing_approval_rate.toFixed(1)}%) - review risk model`);
    }

    if (metrics.compliance_errors > 5) {
      alerts.push(`⚠️ ${metrics.compliance_errors} compliance errors - audit industry templates`);
    }

    if (metrics.avg_supplier_rank_score < 50) {
      alerts.push('⚠️ Supplier scores low - refresh supplier data');
    }

    return alerts;
  }

  async logToBoard(metrics: SCMetrics, alerts: string[]): Promise<void> {
    const boardPost = `
🚀 **Supply Chain OS - 24h Metrics**

📊 **Performance Metrics:**
- Auctions Completed: ${metrics.auctions_last_24h}
- Avg Cost Savings: ${metrics.avg_cost_savings_pct.toFixed(1)}%
- Disruptions Caught Early: ${metrics.disruptions_caught_early}
- Financing Approval Rate: ${metrics.financing_approval_rate.toFixed(1)}%
- Compliance Errors: ${metrics.compliance_errors}
- Avg Supplier Score: ${metrics.avg_supplier_rank_score.toFixed(1)}/100

👥 **Network:**
- Active Suppliers: ${metrics.active_suppliers}
- Active Companies: ${metrics.companies_active}

${alerts.length > 0 ? `\n⚠️ **Alerts:**\n${alerts.join('\n')}` : '✅ **All Systems Green**'}
    `;

    console.log(boardPost);
    // TODO: Post to Getly Board/Slack
  }
}

// Main execution
async function main() {
  const monitor = new SupplyChainMonitor();

  // Run every 6 hours
  setInterval(async () => {
    try {
      const metrics = await monitor.getMetrics();
      const alerts = await monitor.createAlerts(metrics);
      await monitor.logToBoard(metrics, alerts);

      console.log(`[${new Date().toISOString()}] Metrics collected successfully`);
    } catch (error) {
      console.error('Monitoring error:', error);
    }
  }, 6 * 60 * 60 * 1000);

  // Initial run
  const metrics = await monitor.getMetrics();
  const alerts = await monitor.createAlerts(metrics);
  await monitor.logToBoard(metrics, alerts);
}

main().catch(console.error);
