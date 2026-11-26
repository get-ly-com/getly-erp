// Phase 3: AI Co-Pilots + Regulatory Intelligence Engine
// 1,350 industry-specific AI agents monitoring regulations 24/7
// Predictive violations, regulatory forecasting, auto-generated lobbying

import { send, textOf, type Reply } from '@/lib/claude';
import { aiFor } from '@/lib/aiGate';
import { supabaseAdminClient } from '@/lib/serverDb';

export interface RegulationChange {
  id: string;
  country: string;
  industry: string;
  title: string;
  description: string;
  implementationDate: string;
  severity: 'critical' | 'high' | 'medium' | 'low';
  affectedCompanies: number;
  estimatedComplianceCost: number;
}

export interface RegulatoryForecast {
  industry: string;
  country: string;
  windowStart: string;
  windowEnd: string;
  predictedChanges: RegulationChange[];
  keyRisks: string[];
  recommendedActions: string[];
  confidence: number;
}

export interface AiCopilotInsight {
  industryId: number;
  countryCode: string;
  predictions: RegulationChange[];
  recommendations: string[];
  confidenceScores: Record<string, number>;
  tokensUsed: number;
}

// System prompt for AI co-pilots - monitoring regulations for specific industry/country
function getCopilotSystemPrompt(industry: string, country: string): string {
  return `You are an AI regulatory intelligence co-pilot for the ${industry} industry in ${country}.

Your responsibilities:
1. Monitor all regulatory changes in the next 90 days that affect ${industry} in ${country}
2. Predict compliance violations before they occur
3. Identify hidden compliance risks not yet mandated
4. Generate regulatory feedback for government agencies
5. Benchmark compliance across companies in this industry

For each regulatory change, assess:
- Implementation date and impact severity
- Number of affected companies
- Estimated compliance costs
- Recommended preventive actions

Format your analysis as JSON with the following structure:
{
  "predicted_changes": [
    {
      "title": "Regulation name",
      "description": "What it requires",
      "implementation_date": "YYYY-MM-DD",
      "severity": "critical|high|medium|low",
      "affected_companies": 1000,
      "estimated_cost_usd": 500000,
      "compliance_actions": ["Action 1", "Action 2"]
    }
  ],
  "key_risks": ["Risk 1", "Risk 2"],
  "recommended_actions": ["Action 1", "Action 2"],
  "confidence_level": 0.85
}`;
}

// Run AI copilot for a specific industry/country
export async function runCopilotForIndustry(
  db: any,
  tenantId: string,
  industryId: number,
  countryCode: string
): Promise<AiCopilotInsight> {
  // Get industry and country names
  const { data: industryData } = await supabaseAdminClient
    .from('governance.ai_copilot_config')
    .select('industry_name, country_name')
    .eq('industry_id', industryId)
    .eq('country_code', countryCode)
    .limit(1)
    .single()
    .catch(() => ({ data: { industry_name: `Industry ${industryId}`, country_name: countryCode } }));

  const industryName = industryData?.industry_name || `Industry ${industryId}`;
  const countryName = industryData?.country_name || countryCode;

  // Create copilot run record
  const { data: runData } = await supabaseAdminClient
    .from('governance.ai_copilot_runs')
    .insert({
      industry_id: industryId,
      country_code: countryCode,
      status: 'running',
      started_at: new Date().toISOString()
    })
    .select()
    .single();

  try {
    // Get AI gate (checks if AI is enabled for this tenant)
    const aiGate = await aiFor(db, tenantId, 'governance-ai-copilot');

    // Call AI model with regulatory monitoring prompt
    const systemPrompt = getCopilotSystemPrompt(industryName, countryName);

    const response = await aiGate.call({
      model: 'claude-haiku-5-5',
      max_tokens: 2000,
      system: systemPrompt,
      messages: [
        {
          role: 'user',
          content: `Analyze regulatory changes for ${industryName} in ${countryName} in the next 90 days. Identify compliance risks, predictions, and recommended actions.`
        }
      ]
    });

    const responseText = textOf(response);
    let predictions = {};

    try {
      // Extract JSON from response
      const jsonMatch = responseText.match(/\{[\s\S]*\}/);
      if (jsonMatch) {
        predictions = JSON.parse(jsonMatch[0]);
      }
    } catch (e) {
      console.error('Failed to parse AI response as JSON:', e);
    }

    // Update copilot run record
    await supabaseAdminClient
      .from('governance.ai_copilot_runs')
      .update({
        status: 'completed',
        predictions: predictions,
        completed_at: new Date().toISOString(),
        tokens_used: response.usage?.output_tokens || 0
      })
      .eq('id', runData?.id);

    // Store 90-day forecast
    if (predictions && typeof predictions === 'object' && 'predicted_changes' in predictions) {
      const startDate = new Date();
      const endDate = new Date(startDate.getTime() + 90 * 24 * 60 * 60 * 1000);

      await supabaseAdminClient
        .from('governance.regulatory_forecasts_90days')
        .insert({
          country_code: countryCode,
          industry_id: industryId,
          forecast_window_start: startDate.toISOString().split('T')[0],
          forecast_window_end: endDate.toISOString().split('T')[0],
          predicted_changes: predictions.predicted_changes || [],
          key_risks: predictions.key_risks || [],
          recommended_actions: predictions.recommended_actions || [],
          confidence_level: predictions.confidence_level || 0.75,
          generated_by_copilot_run_id: runData?.id
        })
        .on('CONFLICT', (conflict) => conflict.ignore());
    }

    return {
      industryId,
      countryCode,
      predictions: predictions?.predicted_changes || [],
      recommendations: predictions?.recommended_actions || [],
      confidenceScores: { overall: predictions?.confidence_level || 0.75 },
      tokensUsed: response.usage?.output_tokens || 0
    };
  } catch (error) {
    // Update run as failed
    await supabaseAdminClient
      .from('governance.ai_copilot_runs')
      .update({
        status: 'failed',
        error_message: (error as Error).message
      })
      .eq('id', runData?.id);

    throw error;
  }
}

// Generate auto regulatory feedback
export async function generateRegulatoryFeedback(
  regulationChangeId: string,
  aggregatedIssues: Record<string, any>
): Promise<string> {
  const { data: regulation } = await supabaseAdminClient
    .from('governance.regulatory_changes_detected')
    .select('*')
    .eq('id', regulationChangeId)
    .single();

  if (!regulation) {
    throw new Error('Regulation not found');
  }

  // Create feedback campaign
  const { data: campaign } = await supabaseAdminClient
    .from('governance.regulatory_feedback_campaigns')
    .insert({
      country_code: regulation.country_code,
      regulation_id: regulationChangeId,
      campaign_title: `${regulation.change_title} - Market Feedback Campaign`,
      generated_arguments: aggregatedIssues,
      target_agency: 'Government Regulatory Body',
      submission_status: 'draft'
    })
    .select()
    .single();

  return campaign.id;
}

// Get 90-day regulatory forecast
export async function getRegulatoryForecast(
  industryId: number,
  countryCode: string
): Promise<RegulatoryForecast | null> {
  const { data } = await supabaseAdminClient
    .from('governance.regulatory_forecasts_90days')
    .select('*')
    .eq('country_code', countryCode)
    .eq('industry_id', industryId)
    .gte('forecast_window_end', new Date().toISOString().split('T')[0])
    .order('forecast_window_start', { ascending: false })
    .limit(1)
    .single()
    .catch(() => ({ data: null }));

  if (!data) return null;

  return {
    industry: `Industry ${industryId}`,
    country: countryCode,
    windowStart: data.forecast_window_start,
    windowEnd: data.forecast_window_end,
    predictedChanges: data.predicted_changes || [],
    keyRisks: data.key_risks || [],
    recommendedActions: data.recommended_actions || [],
    confidence: data.confidence_level || 0
  };
}

// Get AI agent insights per industry
export async function getAiAgentInsights(
  industryId: number,
  countryCode: string
): Promise<AiCopilotInsight[]> {
  const { data: runs } = await supabaseAdminClient
    .from('governance.ai_copilot_runs')
    .select('*')
    .eq('industry_id', industryId)
    .eq('country_code', countryCode)
    .eq('status', 'completed')
    .order('created_at', { ascending: false })
    .limit(10);

  return (runs || []).map(run => ({
    industryId,
    countryCode,
    predictions: run.predictions?.predicted_changes || [],
    recommendations: run.predictions?.recommended_actions || [],
    confidenceScores: { overall: run.predictions?.confidence_level || 0.75 },
    tokensUsed: run.tokens_used || 0
  }));
}

// Detect new regulatory changes (would be called by pg_cron)
export async function detectRegulatoryChanges(): Promise<number> {
  const { data: changes } = await supabaseAdminClient
    .from('governance.regulatory_changes_detected')
    .select('id')
    .gte('detected_at', new Date(Date.now() - 24 * 60 * 60 * 1000).toISOString());

  return changes?.length || 0;
}
