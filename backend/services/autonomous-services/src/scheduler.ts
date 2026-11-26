import cron from 'node-cron';
import { logger } from './lib/logger';
import { getDatabase } from './lib/database';
import { aiTraining } from './lib/ai-training';
import { approvalWorkflow } from './lib/approval-workflow';
import { complianceAgent } from './agents/compliance-agent';
import { growthAgent } from './agents/growth-agent';
import { revenueAgent } from './agents/revenue-agent';

export class Scheduler {
  private db = getDatabase();
  private tasks: Map<string, NodeJS.Timer> = new Map();

  initialize(): void {
    logger.info('Initializing autonomous services scheduler');

    // 2 AM UTC: Collect metrics and train models
    this.tasks.set(
      'training',
      cron.schedule('0 2 * * *', () => {
        this.runTrainingCycle();
      }, { timezone: 'UTC' }),
    );

    // 12 PM UTC: Generate recommendations
    this.tasks.set(
      'recommendations',
      cron.schedule('0 12 * * *', () => {
        this.generateRecommendations();
      }, { timezone: 'UTC' }),
    );

    // 8 PM UTC: Execute approved actions
    this.tasks.set(
      'execution',
      cron.schedule('0 20 * * *', () => {
        this.executeApprovedActions();
      }, { timezone: 'UTC' }),
    );

    // Every hour: Check compliance deadlines (continuous monitoring)
    this.tasks.set(
      'compliance-check',
      cron.schedule('0 * * * *', () => {
        this.checkCompliance();
      }, { timezone: 'UTC' }),
    );

    logger.info('Scheduler initialized with 4 tasks');
  }

  private async runTrainingCycle(): Promise<void> {
    logger.info('Starting training cycle');
    try {
      await aiTraining.collectTrainingData();

      const agents = ['compliance', 'growth', 'revenue', 'payroll', 'tax'];
      for (const agent of agents) {
        try {
          await aiTraining.trainModels(agent);
          await aiTraining.trainPerCountry(agent);
        } catch (error) {
          logger.warn(`Training failed for agent: ${agent}`, error);
        }
      }

      const stats = await aiTraining.getModelStats();
      logger.info('Training cycle completed', { stats });
    } catch (error) {
      logger.error('Training cycle failed', error);
    }
  }

  private async generateRecommendations(): Promise<void> {
    logger.info('Starting recommendation generation');
    try {
      // Get all active companies
      const { data: companies } = await this.db
        .from('companies')
        .select('id, country, industry')
        .eq('status', 'active');

      let recommendationsGenerated = 0;

      for (const company of companies || []) {
        try {
          // Run all agents for this company
          await complianceAgent.analyzeCompliance(company.id);
          await growthAgent.analyzeGrowthOpportunities(company.id);
          await revenueAgent.analyzeRevenueOptimization(company.id);

          recommendationsGenerated++;
        } catch (error) {
          logger.warn('Recommendation generation failed for company', error, {
            companyId: company.id,
          });
        }
      }

      logger.info('Recommendation generation completed', {
        companiesProcessed: recommendationsGenerated,
      });
    } catch (error) {
      logger.error('Recommendation generation cycle failed', error);
    }
  }

  private async executeApprovedActions(): Promise<void> {
    logger.info('Starting approved action execution');
    try {
      // Get all active companies
      const { data: companies } = await this.db
        .from('companies')
        .select('id')
        .eq('status', 'active');

      let totalExecuted = 0;

      for (const company of companies || []) {
        try {
          const executed = await approvalWorkflow.executeApprovedRecommendations(company.id);
          totalExecuted += executed;
        } catch (error) {
          logger.warn('Action execution failed for company', error, {
            companyId: company.id,
          });
        }
      }

      logger.info('Action execution completed', {
        totalActionsExecuted: totalExecuted,
      });
    } catch (error) {
      logger.error('Action execution cycle failed', error);
    }
  }

  private async checkCompliance(): Promise<void> {
    try {
      // Get critical compliance deadlines (within 48 hours)
      const { data: criticalDeadlines } = await this.db
        .from('compliance_deadlines')
        .select('*')
        .eq('status', 'pending')
        .eq('priority', 'critical')
        .lt('deadline_date', new Date(Date.now() + 48 * 60 * 60 * 1000).toISOString());

      if (criticalDeadlines && criticalDeadlines.length > 0) {
        logger.warn('Critical compliance deadlines detected', {
          count: criticalDeadlines.length,
        });

        // Send alerts
        for (const deadline of criticalDeadlines) {
          // Store alert
          await this.db.from('compliance_alerts').insert([
            {
              tenant_id: deadline.tenant_id,
              deadline_id: deadline.id,
              alert_type: 'critical_deadline',
              message: `Critical deadline: ${deadline.regulation} in ${deadline.country}`,
              created_at: new Date().toISOString(),
            },
          ]).catch(err => logger.warn('Failed to create alert', err));
        }
      }
    } catch (error) {
      logger.warn('Compliance check failed', error);
    }
  }

  async manualRun(taskName: string): Promise<boolean> {
    logger.info('Running manual task', { taskName });
    try {
      switch (taskName) {
        case 'training':
          await this.runTrainingCycle();
          break;
        case 'recommendations':
          await this.generateRecommendations();
          break;
        case 'execution':
          await this.executeApprovedActions();
          break;
        case 'compliance':
          await this.checkCompliance();
          break;
        default:
          return false;
      }
      return true;
    } catch (error) {
      logger.error('Manual task execution failed', error, { taskName });
      return false;
    }
  }

  stop(): void {
    logger.info('Stopping scheduler');
    for (const [name, task] of this.tasks.entries()) {
      task.stop();
      logger.info('Stopped task', { task: name });
    }
    this.tasks.clear();
  }
}

export const scheduler = new Scheduler();
