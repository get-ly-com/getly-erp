import { getDatabase } from '../lib/database';
import { logger } from '../lib/logger';
import { approvalWorkflow } from '../lib/approval-workflow';

export class GrowthAgent {
  private db = getDatabase();

  async analyzeGrowthOpportunities(tenantId: string): Promise<void> {
    try {
      // Get company metrics
      const { data: company } = await this.db
        .from('companies')
        .select('*, organization_id')
        .eq('id', tenantId)
        .single();

      if (!company) {
        logger.warn('Company not found', { tenantId });
        return;
      }

      // Analyze different growth vectors
      await this.analyzeFeatureAdoption(tenantId, company);
      await this.analyzeUpsellOpportunities(tenantId, company);
      await this.analyzeChurnRisk(tenantId, company);
      await this.analyzeMarketExpansion(tenantId, company);
      await this.analyzeProductExpansion(tenantId, company);
    } catch (error) {
      logger.error('Growth analysis failed', error, { tenantId });
    }
  }

  private async analyzeFeatureAdoption(tenantId: string, company: any): Promise<void> {
    try {
      const { data: features } = await this.db
        .from('feature_usage')
        .select('feature, usage_count')
        .eq('tenant_id', tenantId)
        .gte('created_at', new Date(Date.now() - 30 * 24 * 60 * 60 * 1000).toISOString());

      // Identify unused features
      const unusedFeatures = features?.filter(f => f.usage_count === 0) || [];

      if (unusedFeatures.length > 0) {
        for (const feature of unusedFeatures.slice(0, 3)) {
          const featureName = this.getFeatureDisplayName(feature.feature);
          await approvalWorkflow.queueRecommendation(tenantId, 'growth', {
            title: `Enable unused feature: ${featureName}`,
            description: `The ${featureName} feature is available but unused. Enabling it could unlock new workflows.`,
            industry: company.industry,
            data: {
              feature: feature.feature,
              potential_impact: 'medium',
            },
          });
        }
      }

      // Identify high-usage features for promotion
      const highUsageFeatures = features
        ?.filter(f => f.usage_count > 100)
        .sort((a, b) => b.usage_count - a.usage_count)
        .slice(0, 3) || [];

      for (const feature of highUsageFeatures) {
        const featureName = this.getFeatureDisplayName(feature.feature);
        await approvalWorkflow.queueRecommendation(tenantId, 'growth', {
          title: `Promote high-value feature: ${featureName}`,
          description: `${featureName} is heavily used (${feature.usage_count} times/month). Consider adding this to your main marketing messaging.`,
          industry: company.industry,
          data: {
            feature: feature.feature,
            usage: feature.usage_count,
            potential_impact: 'high',
          },
        });
      }
    } catch (error) {
      logger.warn('Feature adoption analysis failed', error, { tenantId });
    }
  }

  private async analyzeUpsellOpportunities(tenantId: string, company: any): Promise<void> {
    try {
      const { data: transactions } = await this.db
        .from('transactions')
        .select('*')
        .eq('tenant_id', tenantId)
        .gte('created_at', new Date(Date.now() - 90 * 24 * 60 * 60 * 1000).toISOString());

      if (!transactions || transactions.length === 0) {
        return;
      }

      const monthlyRevenue = transactions.reduce((sum, t) => sum + (t.amount || 0), 0) / 3;

      // Check for upsell to premium tier
      const { data: currentPlan } = await this.db
        .from('subscriptions')
        .select('plan')
        .eq('tenant_id', tenantId)
        .single();

      if (currentPlan?.plan === 'starter' && monthlyRevenue > 10000) {
        await approvalWorkflow.queueRecommendation(tenantId, 'growth', {
          title: 'Upsell to Professional plan',
          description: `Current monthly revenue: $${monthlyRevenue.toFixed(0)}. Professional plan includes advanced analytics and priority support.`,
          industry: company.industry,
          data: {
            upsell_type: 'tier_upgrade',
            current_plan: 'starter',
            target_plan: 'professional',
            monthly_revenue: monthlyRevenue,
          },
        });
      }

      if (currentPlan?.plan === 'professional' && monthlyRevenue > 50000) {
        await approvalWorkflow.queueRecommendation(tenantId, 'growth', {
          title: 'Upsell to Enterprise plan',
          description: `Current monthly revenue: $${monthlyRevenue.toFixed(0)}. Enterprise plan includes dedicated support and custom integrations.`,
          industry: company.industry,
          data: {
            upsell_type: 'tier_upgrade',
            current_plan: 'professional',
            target_plan: 'enterprise',
            monthly_revenue: monthlyRevenue,
          },
        });
      }

      // Recommend add-ons
      const { data: enabledAddons } = await this.db
        .from('enabled_addons')
        .select('addon')
        .eq('tenant_id', tenantId);

      const availableAddons = ['advanced_analytics', 'api_access', 'white_label', 'sso'];
      const enabledAddonNames = enabledAddons?.map(a => a.addon) || [];
      const disabledAddons = availableAddons.filter(a => !enabledAddonNames.includes(a));

      for (const addon of disabledAddons.slice(0, 2)) {
        await approvalWorkflow.queueRecommendation(tenantId, 'growth', {
          title: `Add-on opportunity: ${addon}`,
          description: `Based on your usage patterns, the ${addon} add-on could unlock new capabilities.`,
          industry: company.industry,
          data: {
            upsell_type: 'addon',
            addon: addon,
            potential_impact: 'medium',
          },
        });
      }
    } catch (error) {
      logger.warn('Upsell analysis failed', error, { tenantId });
    }
  }

  private async analyzeChurnRisk(tenantId: string, company: any): Promise<void> {
    try {
      const { data: transactions } = await this.db
        .from('transactions')
        .select('created_at, amount')
        .eq('tenant_id', tenantId)
        .order('created_at', { ascending: false })
        .limit(12);

      if (!transactions || transactions.length < 3) {
        return;
      }

      // Calculate trend
      const recent3 = transactions.slice(0, 3).reduce((sum, t) => sum + (t.amount || 0), 0);
      const previous3 = transactions.slice(3, 6).reduce((sum, t) => sum + (t.amount || 0), 0);
      const trendPercent = ((recent3 - previous3) / previous3) * 100;

      if (trendPercent < -20) {
        // Revenue declining
        await approvalWorkflow.queueRecommendation(tenantId, 'growth', {
          title: 'Churn risk detected',
          description: `Revenue has declined ${Math.abs(trendPercent).toFixed(0)}% in recent months. Consider re-engagement campaign.`,
          industry: company.industry,
          data: {
            risk_type: 'churn',
            trend_percent: trendPercent,
            mitigation: 're-engagement_campaign',
          },
        });
      }

      // Check for support ticket spike
      const { data: tickets } = await this.db
        .from('support_tickets')
        .select('*')
        .eq('tenant_id', tenantId)
        .gte('created_at', new Date(Date.now() - 7 * 24 * 60 * 60 * 1000).toISOString());

      const criticalTickets = tickets?.filter(t => t.priority === 'critical').length || 0;
      if (criticalTickets > 2) {
        await approvalWorkflow.queueRecommendation(tenantId, 'growth', {
          title: 'High support volume - churn risk',
          description: `${criticalTickets} critical support tickets in past week. Quick resolution could prevent churn.`,
          industry: company.industry,
          data: {
            risk_type: 'support_issues',
            critical_tickets: criticalTickets,
          },
        });
      }
    } catch (error) {
      logger.warn('Churn risk analysis failed', error, { tenantId });
    }
  }

  private async analyzeMarketExpansion(tenantId: string, company: any): Promise<void> {
    try {
      const { data: users } = await this.db
        .from('users')
        .select('country')
        .eq('tenant_id', tenantId)
        .groupby('country')
        .count();

      // Count active countries
      const activeCountries = users?.length || 0;

      if (activeCountries === 1) {
        await approvalWorkflow.queueRecommendation(tenantId, 'growth', {
          title: 'Geographic expansion opportunity',
          description: `Currently operating in 1 market. Expanding to 1-2 additional markets could increase revenue 50-100%.`,
          industry: company.industry,
          data: {
            expansion_type: 'geographic',
            current_markets: activeCountries,
            potential_markets: 3,
          },
        });
      }

      if (activeCountries > 1 && activeCountries < 5) {
        await approvalWorkflow.queueRecommendation(tenantId, 'growth', {
          title: 'Regional consolidation opportunity',
          description: `Operating in ${activeCountries} markets. Regional consolidation could improve efficiency.`,
          industry: company.industry,
          data: {
            expansion_type: 'consolidation',
            current_markets: activeCountries,
          },
        });
      }
    } catch (error) {
      logger.warn('Market expansion analysis failed', error, { tenantId });
    }
  }

  private async analyzeProductExpansion(tenantId: string, company: any): Promise<void> {
    try {
      const { data: moduleUsage } = await this.db
        .from('module_usage')
        .select('module, usage_count')
        .eq('tenant_id', tenantId)
        .gte('created_at', new Date(Date.now() - 30 * 24 * 60 * 60 * 1000).toISOString());

      const usedModules = moduleUsage?.filter(m => m.usage_count > 0).map(m => m.module) || [];
      const totalModules = 25; // Approximate number of modules

      if (usedModules.length < totalModules * 0.3) {
        await approvalWorkflow.queueRecommendation(tenantId, 'growth', {
          title: 'Product expansion - cross-sell opportunity',
          description: `Currently using ${usedModules.length} of ${totalModules} available modules. Cross-selling additional modules could increase user value.`,
          industry: company.industry,
          data: {
            expansion_type: 'product_expansion',
            used_modules: usedModules.length,
            total_modules: totalModules,
            penetration_rate: (usedModules.length / totalModules) * 100,
          },
        });
      }

      // Recommend module training
      const { data: trainingCompleted } = await this.db
        .from('training_completions')
        .select('*')
        .eq('tenant_id', tenantId);

      if (!trainingCompleted || trainingCompleted.length === 0) {
        await approvalWorkflow.queueRecommendation(tenantId, 'growth', {
          title: 'User training program',
          description: `No training completed yet. Implementing user training could increase module adoption by 30-50%.`,
          industry: company.industry,
          data: {
            recommendation: 'training_program',
            impact: 'high',
          },
        });
      }
    } catch (error) {
      logger.warn('Product expansion analysis failed', error, { tenantId });
    }
  }

  private getFeatureDisplayName(featureId: string): string {
    const featureNames: Record<string, string> = {
      'inventory_management': 'Inventory Management',
      'crm_integration': 'CRM Integration',
      'analytics_dashboard': 'Advanced Analytics',
      'api_access': 'API Access',
      'automation_rules': 'Automation Rules',
      'multi_currency': 'Multi-Currency Support',
      'white_label': 'White Label',
      'sso': 'Single Sign-On',
    };
    return featureNames[featureId] || featureId;
  }
}

export const growthAgent = new GrowthAgent();
