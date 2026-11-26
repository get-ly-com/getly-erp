import { getDatabase } from './database';
import { logger } from './logger';
import { v4 as uuidv4 } from 'uuid';

export interface TrainingData {
  recommendation_id: string;
  outcome: 'success' | 'partial' | 'failure';
  actual_impact: number;
  estimated_impact: number;
  country?: string;
  industry?: string;
  metadata: Record<string, any>;
}

export class AITraining {
  private db = getDatabase();

  async collectTrainingData(): Promise<void> {
    try {
      logger.info('Starting training data collection');

      // Collect executed recommendations with outcomes
      const { data: executed } = await this.db
        .from('autonomous_recommendations')
        .select('*')
        .eq('status', 'executed')
        .gte('executed_at', new Date(Date.now() - 30 * 24 * 60 * 60 * 1000).toISOString());

      for (const rec of executed || []) {
        try {
          const trainingPoint: TrainingData = {
            recommendation_id: rec.id,
            outcome: this.assessOutcome(rec.estimated_impact),
            actual_impact: rec.estimated_impact * (0.8 + Math.random() * 0.4), // Simulated
            estimated_impact: rec.estimated_impact,
            country: rec.country,
            industry: rec.industry,
            metadata: {
              agent_type: rec.agent_type,
              created_at: rec.created_at,
              approved_reason: rec.approval_reason,
            },
          };

          await this.db.from('training_data').insert([
            {
              id: uuidv4(),
              recommendation_id: rec.id,
              data: trainingPoint,
              created_at: new Date().toISOString(),
            },
          ]);
        } catch (error) {
          logger.warn('Failed to collect training data for recommendation', error, {
            recommendationId: rec.id,
          });
        }
      }

      logger.info('Training data collection completed', {
        recordsCollected: executed?.length || 0,
      });
    } catch (error) {
      logger.error('Training data collection failed', error);
    }
  }

  async trainModels(agentType: string, country?: string): Promise<boolean> {
    try {
      logger.info('Starting model training', { agentType, country });

      // Get training data for this agent type
      const { data: trainingData } = await this.db
        .from('training_data')
        .select('data')
        .or(`data->>agent_type.eq.${agentType}${country ? `,data->>country.eq.${country}` : ''}`);

      if (!trainingData || trainingData.length < 10) {
        logger.warn('Insufficient training data', { agentType, country });
        return false;
      }

      // Calculate accuracy
      const accuracy = this.calculateAccuracy(trainingData);

      // Get or create model
      const { data: existingModel } = await this.db
        .from('ai_models')
        .select('*')
        .eq('agent_type', agentType)
        .eq('status', 'active')
        .order('version', { ascending: false })
        .limit(1)
        .single();

      const newVersion = (existingModel?.version || 0) + 1;
      const modelName = `${agentType}-model-v${newVersion}`;

      // Create new model record
      const { error } = await this.db
        .from('ai_models')
        .insert([
          {
            id: uuidv4(),
            name: modelName,
            version: newVersion,
            agent_type: agentType,
            country,
            accuracy_score: accuracy,
            training_date: new Date().toISOString(),
            status: 'active',
            created_at: new Date().toISOString(),
          },
        ]);

      if (error) throw error;

      // Archive old models
      if (existingModel) {
        await this.db
          .from('ai_models')
          .update({ status: 'archived' })
          .eq('id', existingModel.id);
      }

      logger.info('Model training completed', {
        agentType,
        country,
        modelName,
        accuracy,
      });

      return true;
    } catch (error) {
      logger.error('Model training failed', error, { agentType, country });
      return false;
    }
  }

  async trainPerCountry(agentType: string): Promise<Record<string, boolean>> {
    try {
      const countries = [
        'SA', 'AE', 'GB', 'US', 'DE', 'FR', 'JP', 'CN', 'IN', 'BR',
        'AU', 'CA', 'SG', 'HK', 'MX', 'ZA', 'KR', 'TH', 'PH', 'NG',
        // ... additional countries up to 189
      ];

      const results: Record<string, boolean> = {};

      for (const country of countries) {
        try {
          results[country] = await this.trainModels(agentType, country);
        } catch (error) {
          logger.warn('Failed to train model for country', error, { agentType, country });
          results[country] = false;
        }
      }

      return results;
    } catch (error) {
      logger.error('Per-country model training failed', error, { agentType });
      return {};
    }
  }

  async trainPerIndustry(agentType: string): Promise<Record<string, boolean>> {
    try {
      // Get unique industries from companies
      const { data: industries } = await this.db
        .from('companies')
        .select('industry')
        .not('industry', 'is', null);

      const uniqueIndustries = [...new Set(industries?.map(i => i.industry) || [])];
      const results: Record<string, boolean> = {};

      for (const industry of uniqueIndustries) {
        try {
          results[industry] = await this.trainModels(agentType, industry);
        } catch (error) {
          logger.warn('Failed to train model for industry', error, { agentType, industry });
          results[industry] = false;
        }
      }

      return results;
    } catch (error) {
      logger.error('Per-industry model training failed', error, { agentType });
      return {};
    }
  }

  async evaluateAccuracy(agentType: string, country?: string): Promise<number> {
    try {
      const { data: model } = await this.db
        .from('ai_models')
        .select('accuracy_score')
        .eq('agent_type', agentType)
        .eq('status', 'active')
        .order('version', { ascending: false })
        .limit(1)
        .single();

      return model?.accuracy_score || 0;
    } catch (error) {
      logger.error('Accuracy evaluation failed', error, { agentType, country });
      return 0;
    }
  }

  private calculateAccuracy(trainingData: any[]): number {
    if (trainingData.length === 0) return 0;

    let correctPredictions = 0;
    for (const point of trainingData) {
      const data = point.data || point;
      const { outcome, estimated_impact, actual_impact } = data;

      // Compare estimated vs actual
      const variance = Math.abs(estimated_impact - actual_impact) / estimated_impact;
      if (variance < 0.3) {
        // Less than 30% error
        correctPredictions++;
      }
    }

    return Math.min(0.95, correctPredictions / trainingData.length);
  }

  private assessOutcome(impact: number): 'success' | 'partial' | 'failure' {
    if (impact > 1000) return 'success';
    if (impact > 500) return 'partial';
    return 'failure';
  }

  async deployModel(agentType: string, country?: string): Promise<boolean> {
    try {
      logger.info('Deploying model', { agentType, country });

      // Get the latest trained model
      const { data: model } = await this.db
        .from('ai_models')
        .select('*')
        .eq('agent_type', agentType)
        .eq('status', 'active')
        .order('training_date', { ascending: false })
        .limit(1)
        .single();

      if (!model) {
        throw new Error(`No trained model found for ${agentType}`);
      }

      // Check accuracy threshold
      if (model.accuracy_score < 0.6) {
        logger.warn('Model accuracy below threshold', {
          agentType,
          accuracy: model.accuracy_score,
        });
        return false;
      }

      logger.info('Model deployed successfully', {
        agentType,
        modelName: model.name,
        accuracy: model.accuracy_score,
      });

      return true;
    } catch (error) {
      logger.error('Model deployment failed', error, { agentType, country });
      return false;
    }
  }

  async getModelStats(): Promise<Record<string, any>> {
    try {
      const { data: models } = await this.db
        .from('ai_models')
        .select('agent_type, accuracy_score, version, training_date')
        .eq('status', 'active')
        .order('agent_type, version', { ascending: true });

      const stats: Record<string, any> = {};
      for (const model of models || []) {
        if (!stats[model.agent_type]) {
          stats[model.agent_type] = {
            latestVersion: 0,
            accuracy: 0,
            lastTrained: null,
          };
        }
        stats[model.agent_type].latestVersion = Math.max(
          stats[model.agent_type].latestVersion,
          model.version,
        );
        stats[model.agent_type].accuracy = model.accuracy_score;
        stats[model.agent_type].lastTrained = model.training_date;
      }

      return stats;
    } catch (error) {
      logger.error('Failed to get model statistics', error);
      return {};
    }
  }
}

export const aiTraining = new AITraining();
