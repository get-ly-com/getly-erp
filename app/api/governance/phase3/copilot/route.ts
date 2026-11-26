import { NextRequest, NextResponse } from 'next/server';
import { runCopilotForIndustry, getAiAgentInsights, getRegulatoryForecast } from '@/lib/governance/phase3-ai-copilots';
import { supabaseAdminClient } from '@/lib/serverDb';
import { authMiddleware } from '@/lib/auth';

export async function POST(req: NextRequest) {
  try {
    const auth = await authMiddleware(req);
    const body = await req.json();
    const { action, industryId, countryCode } = body;

    if (action === 'run') {
      // Trigger AI copilot for industry/country
      const insight = await runCopilotForIndustry(
        supabaseAdminClient,
        auth.tenantId,
        industryId,
        countryCode
      );

      return NextResponse.json({
        success: true,
        data: insight
      });
    }

    return NextResponse.json({ error: 'Invalid action' }, { status: 400 });
  } catch (error: any) {
    return NextResponse.json(
      { error: error.message || 'Internal server error' },
      { status: 500 }
    );
  }
}

export async function GET(req: NextRequest) {
  try {
    const auth = await authMiddleware(req);
    const url = new URL(req.url);
    const industryId = Number(url.searchParams.get('industryId'));
    const countryCode = url.searchParams.get('countryCode');

    if (!industryId || !countryCode) {
      return NextResponse.json(
        { error: 'industryId and countryCode required' },
        { status: 400 }
      );
    }

    const insights = await getAiAgentInsights(industryId, countryCode);

    return NextResponse.json({
      success: true,
      data: insights
    });
  } catch (error: any) {
    return NextResponse.json(
      { error: error.message || 'Internal server error' },
      { status: 500 }
    );
  }
}
