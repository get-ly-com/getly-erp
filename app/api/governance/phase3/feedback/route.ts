import { NextRequest, NextResponse } from 'next/server';
import { generateRegulatoryFeedback } from '@/lib/governance/phase3-ai-copilots';
import { authMiddleware } from '@/lib/auth';

export async function POST(req: NextRequest) {
  try {
    const auth = await authMiddleware(req);
    const body = await req.json();
    const { regulationChangeId, aggregatedIssues } = body;

    if (!regulationChangeId || !aggregatedIssues) {
      return NextResponse.json(
        { error: 'regulationChangeId and aggregatedIssues required' },
        { status: 400 }
      );
    }

    const campaignId = await generateRegulatoryFeedback(regulationChangeId, aggregatedIssues);

    return NextResponse.json({
      success: true,
      data: { campaignId, status: 'draft' }
    });
  } catch (error: any) {
    return NextResponse.json(
      { error: error.message || 'Internal server error' },
      { status: 500 }
    );
  }
}
