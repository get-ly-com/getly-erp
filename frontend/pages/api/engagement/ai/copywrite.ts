import { ENGAGEMENT_API_LIVE, engagementNotReady } from '@/lib/engagement';
import type { NextApiRequest, NextApiResponse } from 'next';
import { getSupabase } from '@/lib/supabase';
import { getCurrentTenant } from '@/lib/auth';
// import Anthropic from '@anthropic-ai/sdk';

// TODO: Install @anthropic-ai/sdk via npm before using Claude AI
// const client = new Anthropic();

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (!ENGAGEMENT_API_LIVE) return engagementNotReady(res);
  const tenant = await getCurrentTenant(req);
  if (!tenant) return res.status(401).json({ error: 'Unauthorized' });

  if (req.method === 'POST') {
    return handleGenerate(req, res, tenant);
  }
  if (req.method === 'GET') {
    return handleGet(req, res, tenant);
  }

  return res.status(405).json({ error: 'Method not allowed' });
}

async function handleGenerate(req: NextApiRequest, res: NextApiResponse, tenant: any) {
  const supabase = tenant.client;
  try {
    const {
      landing_page_id,
      section_id,
      variant_type,
      current_content,
      context = '',
      tone = 'friendly',
      num_variants = 3,
    } = req.body;

    if (!landing_page_id || !section_id || !variant_type || !current_content) {
      return res.status(400).json({ error: 'Missing required fields' });
    }

    const { data: landing_page } = await supabase
      .from('landing_pages')
      .select('id')
      .eq('id', landing_page_id)
      .eq('tenant_id', tenant.id)
      .single();

    if (!landing_page) {
      return res.status(404).json({ error: 'Landing page not found' });
    }

    const prompt = generatePrompt(variant_type, current_content, context, tone, num_variants);

    // TODO: Uncomment when @anthropic-ai/sdk is installed
    // const message = await client.messages.create({
    //   model: 'claude-opus-4-1-20250805',
    //   max_tokens: 1024,
    //   messages: [{ role: 'user', content: prompt }],
    // });
    // const responseText = message.content[0].type === 'text' ? message.content[0].text : '';

    const responseText = 'Placeholder variant 1\nPlaceholder variant 2\nPlaceholder variant 3';
    const variants = parseVariants(responseText, num_variants);

    const variantsData = variants.map((content: string, index: number) => ({
      tenant_id: tenant.id,
      landing_page_id,
      section_id,
      variant_type,
      content,
      generated_by: 'claude',
      variant_index: index + 1,
      is_active: index === 0,
    }));

    const { data: savedVariants, error } = await supabase
      .from('copy_variants')
      .insert(variantsData)
      .select();

    if (error) {
      return res.status(500).json({ error: error.message });
    }

    return res.status(200).json({
      variants: savedVariants,
      original: current_content,
      generated_count: savedVariants.length,
    });
  } catch (err: any) {
    console.error('Copywrite error:', err);
    return res.status(500).json({ error: err.message || 'Internal server error' });
  }
}

async function handleGet(req: NextApiRequest, res: NextApiResponse, tenant: any) {
  const supabase = tenant.client;
  const { landing_page_id, section_id, variant_type } = req.query;

  let query = supabase
    .from('copy_variants')
    .select('*')
    .eq('tenant_id', tenant.id);

  if (landing_page_id) query = query.eq('landing_page_id', landing_page_id as string);
  if (section_id) query = query.eq('section_id', section_id as string);
  if (variant_type) query = query.eq('variant_type', variant_type as string);

  const { data, error } = await query.order('variant_index', { ascending: true });

  if (error) return res.status(500).json({ error: error.message });
  return res.status(200).json(data);
}

function generatePrompt(
  variant_type: string,
  current: string,
  context: string,
  tone: string,
  num: number
): string {
  const typeDescriptions: { [key: string]: string } = {
    headline: 'compelling and attention-grabbing headline',
    cta: 'persuasive call-to-action button text',
    body: 'engaging body copy that converts',
    subheading: 'descriptive subheading',
  };

  return `You are an expert copywriter specializing in conversion-focused landing pages.

Generate ${num} alternative versions of the following ${typeDescriptions[variant_type]}:

Current ${variant_type}: "${current}"

${context ? `Context: ${context}` : ''}

Tone: ${tone}

Requirements:
- Each variant should be concise and impactful
- Vary the approach and emotional appeal between variants
- Focus on conversion and user action
- Keep each variant within similar length constraints
- Make them distinctly different from each other

Format your response as a numbered list:
1. First variant
2. Second variant
3. Third variant
etc.

Only provide the variants, no additional explanation.`;
}

function parseVariants(text: string, expected: number): string[] {
  const lines = text.split('\n').filter(line => line.trim());
  const variants: string[] = [];

  for (const line of lines) {
    const match = line.match(/^\d+\.\s+(.+)$|^[-•]\s+(.+)$/);
    if (match) {
      const variant = (match[1] || match[2] || '').trim();
      if (variant && variants.length < expected) {
        variants.push(variant);
      }
    }
  }

  return variants.slice(0, expected);
}
