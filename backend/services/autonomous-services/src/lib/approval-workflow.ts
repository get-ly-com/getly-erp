import { getDatabase, Recommendation } from './database';
import { logger } from './logger';
import { v4 as uuidv4 } from 'uuid';
import { ImpactEstimate, impactCalculator } from './impact-calculator';

export class ApprovalWorkflow {
  private db = getDatabase();

  async queueRecommendation(
    tenantId: string,
    agentType: string,
    recommendation: {
      title: string;
      description: string;
      country?: string;
      industry?: string;
      data?: Record<string, any>;
    },
  ): Promise<Recommendation> {
    try {
      // Calculate impact
      const impact = await impactCalculator.calculateImpact(
        tenantId,
        recommendation.data || {},
        agentType,
      );

      const rec: Recommendation = {
        id: uuidv4(),
        tenant_id: tenantId,
        agent_type: agentType as any,
        country: recommendation.country,
        industry: recommendation.industry,
        title: recommendation.title,
        description: recommendation.description,
        estimated_impact: impact.revenueImpact + impact.costSavings,
        estimated_impact_currency: 'USD',
        status: 'pending',
        created_at: new Date().toISOString(),
        updated_at: new Date().toISOString(),
      };

      const { error } = await this.db
        .from('autonomous_recommendations')
        .insert([rec]);

      if (error) throw error;

      logger.info('Recommendation queued', {
        tenantId,
        recommendationId: rec.id,
        agentType,
        estimatedImpact: rec.estimated_impact,
      });

      return rec;
    } catch (error) {
      logger.error('Failed to queue recommendation', error, { tenantId, agentType });
      throw error;
    }
  }

  async approveRecommendation(
    tenantId: string,
    recommendationId: string,
    reason: string,
  ): Promise<Recommendation> {
    try {
      const { data: rec, error: fetchError } = await this.db
        .from('autonomous_recommendations')
        .select('*')
        .eq('id', recommendationId)
        .eq('tenant_id', tenantId)
        .single();

      if (fetchError || !rec) {
        throw new Error('Recommendation not found');
      }

      const updated = {
        status: 'approved',
        approval_reason: reason,
        updated_at: new Date().toISOString(),
      };

      const { error } = await this.db
        .from('autonomous_recommendations')
        .update(updated)
        .eq('id', recommendationId);

      if (error) throw error;

      // Log approval
      await this.logAuditTrail(tenantId, 'recommendation', recommendationId, 'approved', {
        reason,
      });

      logger.info('Recommendation approved', {
        tenantId,
        recommendationId,
        reason,
      });

      return { ...rec, ...updated };
    } catch (error) {
      logger.error('Failed to approve recommendation', error, {
        tenantId,
        recommendationId,
      });
      throw error;
    }
  }

  async rejectRecommendation(
    tenantId: string,
    recommendationId: string,
    reason: string,
  ): Promise<Recommendation> {
    try {
      const { data: rec, error: fetchError } = await this.db
        .from('autonomous_recommendations')
        .select('*')
        .eq('id', recommendationId)
        .eq('tenant_id', tenantId)
        .single();

      if (fetchError || !rec) {
        throw new Error('Recommendation not found');
      }

      const updated = {
        status: 'rejected',
        rejection_reason: reason,
        updated_at: new Date().toISOString(),
      };

      const { error } = await this.db
        .from('autonomous_recommendations')
        .update(updated)
        .eq('id', recommendationId);

      if (error) throw error;

      // Log rejection
      await this.logAuditTrail(tenantId, 'recommendation', recommendationId, 'rejected', {
        reason,
      });

      logger.info('Recommendation rejected', {
        tenantId,
        recommendationId,
        reason,
      });

      return { ...rec, ...updated };
    } catch (error) {
      logger.error('Failed to reject recommendation', error, {
        tenantId,
        recommendationId,
      });
      throw error;
    }
  }

  async executeApprovedRecommendations(tenantId: string): Promise<number> {
    try {
      const { data: approved } = await this.db
        .from('autonomous_recommendations')
        .select('*')
        .eq('tenant_id', tenantId)
        .eq('status', 'approved')
        .order('created_at', { ascending: true });

      let executedCount = 0;

      for (const rec of approved || []) {
        try {
          // Create action record
          const { data: action, error: actionError } = await this.db
            .from('autonomous_actions')
            .insert([
              {
                id: uuidv4(),
                tenant_id: tenantId,
                recommendation_id: rec.id,
                action_type: rec.agent_type,
                status: 'executing',
                created_at: new Date().toISOString(),
                updated_at: new Date().toISOString(),
              },
            ])
            .select()
            .single();

          if (actionError) throw actionError;

          // Execute based on agent type
          const result = await this.executeAction(tenantId, rec);

          // Update action status
          await this.db
            .from('autonomous_actions')
            .update({
              status: 'completed',
              result,
              updated_at: new Date().toISOString(),
            })
            .eq('id', action.id);

          // Mark recommendation as executed
          await this.db
            .from('autonomous_recommendations')
            .update({
              status: 'executed',
              executed_at: new Date().toISOString(),
              updated_at: new Date().toISOString(),
            })
            .eq('id', rec.id);

          executedCount++;

          logger.info('Action executed', {
            tenantId,
            recommendationId: rec.id,
            actionType: rec.agent_type,
          });
        } catch (error) {
          logger.error('Action execution failed', error, {
            tenantId,
            recommendationId: rec.id,
          });
        }
      }

      return executedCount;
    } catch (error) {
      logger.error('Failed to execute approved recommendations', error, { tenantId });
      return 0;
    }
  }

  private async executeAction(tenantId: string, rec: any): Promise<Record<string, any>> {
    // Agent-specific execution logic
    switch (rec.agent_type) {
      case 'compliance':
        return await this.executeComplianceAction(tenantId, rec);
      case 'growth':
        return await this.executeGrowthAction(tenantId, rec);
      case 'revenue':
        return await this.executeRevenueAction(tenantId, rec);
      case 'payroll':
        return await this.executePayrollAction(tenantId, rec);
      case 'tax':
        return await this.executeTaxAction(tenantId, rec);
      default:
        return { status: 'completed' };
    }
  }

  private async executeComplianceAction(tenantId: string, rec: any): Promise<Record<string, any>> {
    // Update compliance status in company record
    const { error } = await this.db
      .from('companies')
      .update({
        compliance_status: 'current',
        last_compliance_check: new Date().toISOString(),
      })
      .eq('id', tenantId);

    if (error) throw error;
    return { status: 'compliance_updated' };
  }

  private async executeGrowthAction(tenantId: string, rec: any): Promise<Record<string, any>> {
    // Queue growth initiative
    return { status: 'growth_initiative_queued', recommendation_id: rec.id };
  }

  private async executeRevenueAction(tenantId: string, rec: any): Promise<Record<string, any>> {
    // Apply revenue optimization
    const { error } = await this.db
      .from('companies')
      .update({
        revenue_optimization_active: true,
        last_optimization_applied: new Date().toISOString(),
      })
      .eq('id', tenantId);

    if (error) throw error;
    return { status: 'revenue_optimization_applied' };
  }

  private async executePayrollAction(tenantId: string, rec: any): Promise<Record<string, any>> {
    // Queue payroll automation
    return { status: 'payroll_automation_queued', recommendation_id: rec.id };
  }

  private async executeTaxAction(tenantId: string, rec: any): Promise<Record<string, any>> {
    // Queue tax filing
    return { status: 'tax_filing_queued', recommendation_id: rec.id };
  }

  private async logAuditTrail(
    tenantId: string,
    entityType: string,
    entityId: string,
    action: string,
    changes: Record<string, any>,
  ): Promise<void> {
    try {
      await this.db.from('audit_logs').insert([
        {
          id: uuidv4(),
          tenant_id: tenantId,
          entity_type: entityType,
          entity_id: entityId,
          action,
          changes,
          created_at: new Date().toISOString(),
        },
      ]);
    } catch (error) {
      logger.error('Failed to log audit trail', error);
    }
  }

  async getPendingRecommendations(tenantId: string): Promise<Recommendation[]> {
    try {
      const { data } = await this.db
        .from('autonomous_recommendations')
        .select('*')
        .eq('tenant_id', tenantId)
        .eq('status', 'pending')
        .order('estimated_impact', { ascending: false });

      return data || [];
    } catch (error) {
      logger.error('Failed to get pending recommendations', error, { tenantId });
      return [];
    }
  }
}

export const approvalWorkflow = new ApprovalWorkflow();
