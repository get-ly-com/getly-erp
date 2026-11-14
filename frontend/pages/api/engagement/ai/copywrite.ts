import { NextRequest, NextResponse } from 'next/server';
import { supabase } from '@/lib/supabase';
import { getCurrentTenant } from '@/lib/auth';
import Anthropic from '@anthropic-ai/sdk';

const client = new Anthropic();

interface CopywriteRequest {
  landing_page_id: string;
  section_id: string;
  variant_type: 'headline' | 'cta' | 'body' | 'subheading';
  current_content: string;
  context?: string;
  tone?: 'professional' | 'casual' | 'urgent' | 'friendly';
  num_variants?: number;
}

export async function POST(req: NextRequest) {
  try {
    const tenant = await getCurrentTenant(req);
    if (!tenant) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

    const body: CopywriteRequest = await req.json();
    const {
      landing_page_id,
      section_id,
      variant_type,
      current_content,
      context = '',
      tone = 'friendly',
      num_variants = 3
    } = body;

    if (!landing_page_id || !section_id || !variant_type || !current_content) {
      return NextResponse.json({ error: 'Missing required fields' }, { status: 400 });
    }

    // Verify landing page ownership
    const { data: landing_page } = await supabase
      .from('landing_pages')
      .select('id')
      .eq('id', landing_page_id)
      .eq('tenant_id', tenant.id)
      .single();

    if (!landing_page) {
      return NextResponse.json({ error: 'Landing page not found' }, { status: 404 });
    }

    // Generate copy variants using Claude
    const prompt = generatePrompt(variant_type, current_content, context, tone, num_variants);

    const message = await client.messages.create({
      model: 'claude-opus-4-1-20250805',
      max_tokens: 1024,
      messages: [
        {
          role: 'user',
          content: prompt,
        },
      ],
    });

    const responseText = message.content[0].type === 'text' ? message.content[0].text : '';
    const variants = parseVariants(responseText, num_variants);

    // Save variants to database
    const variantsData = variants.map((content: string, index: number) => ({
      tenant_id: tenant.id,
      landing_page_id,
      section_id,
      variant_type,
      content,
      generated_by: 'claude',
      variant_index: index + 1,
      is_active: index === 0, // Make first variant active by default
    }));

    const { data: savedVariants, error } = await supabase
      .from('copy_variants')
      .insert(variantsData)
      .select();

    if (error) {
      return NextResponse.json({ error: error.message }, { status: 500 });
    }

    return NextResponse.json({
      variants: savedVariants,
      original: current_content,
      generated_count: savedVariants.length,
    });
  } catch (err: any) {
    console.error('Copywrite error:', err);
    return NextResponse.json({ error: err.message || 'Internal server error' }, { status: 500 });
  }
}

// Get existing variants for a section
export async function GET(req: NextRequest) {
  try {
    const tenant = await getCurrentTenant(req);
    if (!tenant) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

    const { searchParams } = new URL(req.url);
    const landing_page_id = searchParams.get('landing_page_id');
    const section_id = searchParams.get('section_id');
    const variant_type = searchParams.get('variant_type');

    let query = supabase
      .from('copy_variants')
      .select('*')
      .eq('tenant_id', tenant.id);

    if (landing_page_id) query = query.eq('landing_page_id', landing_page_id);
    if (section_id) query = query.eq('section_id', section_id);
    if (variant_type) query = query.eq('variant_type', variant_type);

    const { data, error } = await query.order('variant_index', { ascending: true });

    if (error) return NextResponse.json({ error: error.message }, { status: 500 });
    return NextResponse.json(data);
  } catch (err) {
    return NextResponse.json({ error: 'Internal server error' }, { status: 500 });
  }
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
    // Match lines starting with numbers (1., 2., etc.) or bullets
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
