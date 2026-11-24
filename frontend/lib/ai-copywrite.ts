// AI Copywriting Prompts and Templates

export type VariantType = 'headline' | 'cta' | 'body' | 'subheading';
export type Tone = 'professional' | 'casual' | 'urgent' | 'friendly';

export interface CopywriteRequest {
  landing_page_id: string;
  section_id: string;
  variant_type: VariantType;
  current_content: string;
  context?: string;
  tone?: Tone;
  num_variants?: number;
}

export interface CopyVariant {
  id: string;
  content: string;
  variant_index: number;
  is_active: boolean;
  performance_score?: number;
}

// Prompt templates for each variant type
const PROMPT_TEMPLATES = {
  headline: {
    professional: 'Create professional headlines that convey expertise and trustworthiness.',
    casual: 'Create casual, conversational headlines that feel approachable.',
    urgent: 'Create urgent headlines that create FOMO or emphasize time-sensitivity.',
    friendly: 'Create friendly headlines that make users feel welcome and valued.',
  },
  cta: {
    professional: 'Create professional CTAs that sound official and authoritative.',
    casual: 'Create casual CTAs that sound like a friend giving advice.',
    urgent: 'Create urgent CTAs that push immediate action.',
    friendly: 'Create friendly CTAs that feel like a helpful recommendation.',
  },
  body: {
    professional: 'Create professional copy that builds confidence in your offering.',
    casual: 'Create casual copy that feels like a peer-to-peer conversation.',
    urgent: 'Create urgent copy that emphasizes time-limited opportunity.',
    friendly: 'Create friendly copy that emphasizes benefits and comfort.',
  },
  subheading: {
    professional: 'Create professional subheadings that add credibility.',
    casual: 'Create casual subheadings that provide additional context.',
    urgent: 'Create urgent subheadings that emphasize now or never.',
    friendly: 'Create friendly subheadings that build connection.',
  },
};

// Generate context-aware prompts
export function generateCopywritePrompt(
  variant_type: VariantType,
  current_content: string,
  context: string = '',
  tone: Tone = 'friendly',
  num_variants: number = 3
): string {
  const toneGuide = PROMPT_TEMPLATES[variant_type][tone];
  const typeInstructions = {
    headline: 'Should be concise (under 10 words), attention-grabbing, and benefit-focused.',
    cta: 'Should be action-oriented (verb-first), compelling, and specific.',
    body: 'Should be persuasive, benefit-focused, and overcome objections.',
    subheading: 'Should expand on the headline and add credibility or urgency.',
  };

  return `You are an expert copywriter specializing in high-conversion landing pages.

${toneGuide}

Current ${variant_type}: "${current_content}"

${context ? `Context/Product Info: ${context}` : 'Tone: ' + tone}

Requirements:
- ${typeInstructions[variant_type]}
- Vary the approach and emotional appeal between variants
- Focus on conversion and user action
- Make them distinctly different from each other
- Test different angles: benefit, curiosity, urgency, social proof

Generate ${num_variants} alternatives. Output ONLY the variants, numbered 1-${num_variants}, one per line.`;
}

// Available copy variations strategies
export const COPY_STRATEGIES = {
  benefit: 'Lead with primary benefit or outcome',
  curiosity: 'Use curiosity gap to drive clicks',
  urgency: 'Emphasize time-limited opportunity',
  social_proof: 'Reference trust, reviews, or usage',
  fear_avoidance: 'Prevent negative outcome (loss aversion)',
  personal: 'Use "you" and personalization',
  number: 'Include specific numbers/data',
  question: 'Use question format to engage',
};

// Common landing page sections with suggested copy angles
export const SECTION_TEMPLATES = {
  hero: {
    headline_strategies: ['benefit', 'curiosity', 'urgency'],
    cta_strategies: ['urgency', 'personal'],
    context: 'This is the first thing visitors see. It sets expectations and determines bounce rate.',
  },
  features: {
    headline_strategies: ['benefit', 'social_proof', 'number'],
    cta_strategies: ['personal', 'benefit'],
    context: 'This section explains what makes you different. Focus on user benefits, not features.',
  },
  testimonials: {
    headline_strategies: ['social_proof', 'number'],
    cta_strategies: ['social_proof'],
    context: 'This section builds credibility through customer stories.',
  },
  cta: {
    headline_strategies: ['urgency', 'benefit'],
    cta_strategies: ['urgency', 'personal'],
    context: 'This final section closes the sale. Use clear benefits and remove friction.',
  },
};

// Submit copywriting request to API
export async function generateCopyVariants(
  req: CopywriteRequest
): Promise<CopyVariant[]> {
  try {
    const response = await fetch('/api/engagement/ai/copywrite', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(req),
    });

    if (!response.ok) {
      throw new Error(`API error: ${response.statusText}`);
    }

    const data = await response.json();
    return data.variants || [];
  } catch (err) {
    console.error('Copy generation error:', err);
    throw err;
  }
}

// Get existing copy variants
export async function getCopyVariants(
  landing_page_id: string,
  section_id?: string,
  variant_type?: VariantType
): Promise<CopyVariant[]> {
  try {
    const params = new URLSearchParams({
      landing_page_id,
    });

    if (section_id) params.append('section_id', section_id);
    if (variant_type) params.append('variant_type', variant_type);

    const response = await fetch(`/api/engagement/ai/copywrite?${params}`);

    if (!response.ok) {
      throw new Error(`API error: ${response.statusText}`);
    }

    return await response.json();
  } catch (err) {
    console.error('Error fetching variants:', err);
    throw err;
  }
}

// Activate a copy variant
export async function activateCopyVariant(variant_id: string): Promise<void> {
  try {
    const response = await fetch(`/api/engagement/ai/copywrite/${variant_id}`, {
      method: 'PATCH',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ is_active: true }),
    });

    if (!response.ok) {
      throw new Error(`API error: ${response.statusText}`);
    }
  } catch (err) {
    console.error('Error activating variant:', err);
    throw err;
  }
}

// Get performance metrics for variants
export async function getVariantMetrics(landing_page_id: string) {
  try {
    const response = await fetch(
      `/api/engagement/ai/copywrite/metrics?landing_page_id=${landing_page_id}`
    );

    if (!response.ok) {
      throw new Error(`API error: ${response.statusText}`);
    }

    return await response.json();
  } catch (err) {
    console.error('Error fetching metrics:', err);
    throw err;
  }
}
