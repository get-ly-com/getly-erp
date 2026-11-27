import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export interface BoardMember {
  id: string;
  role: string;
  expertise: string;
  decisionAccuracy: number;
}

export interface Decision {
  id: string;
  timestamp: Date;
  type: 'pricing' | 'hiring' | 'inventory' | 'upsell' | 'expense_cut';
  reasoning: string;
  impact: number;
  status: 'pending' | 'executed' | 'overridden';
  boardMemberId: string;
}

const AI_BOARD_MEMBERS: BoardMember[] = Array.from({ length: 35 }, (_, i) => ({
  id: `board-${i + 1}`,
  role: ['CEO', 'CFO', 'CTO', 'CMO', 'COO', 'General Counsel'][i % 6],
  expertise: [
    'strategy',
    'finance',
    'technology',
    'marketing',
    'operations',
    'legal',
  ][i % 6],
  decisionAccuracy: 0.75 + Math.random() * 0.2,
}));

export async function executeAIBoardDecision(companyId: string): Promise<Decision> {
  const marketData = await getMarketData(companyId);
  const competitorMoves = await getCompetitorMoves(companyId);
  const regulations = await getRegulations(companyId);

  const boardMember = AI_BOARD_MEMBERS[Math.floor(Math.random() * AI_BOARD_MEMBERS.length)];
  const decisionType = (['pricing', 'hiring', 'inventory', 'upsell', 'expense_cut'] as const)[
    Math.floor(Math.random() * 5)
  ];

  const { reasoning, impact } = generateDecision(
    decisionType,
    boardMember,
    marketData,
    competitorMoves,
    regulations
  );

  const { data: decision } = await supabase
    .from('board_decisions')
    .insert([
      {
        company_id: companyId,
        decision_type: decisionType,
        reasoning,
        impact,
        status: 'executed',
        board_member_id: boardMember.id,
      },
    ])
    .select()
    .single();

  return {
    id: decision.id,
    timestamp: new Date(decision.created_at),
    type: decisionType,
    reasoning,
    impact,
    status: 'executed',
    boardMemberId: boardMember.id,
  };
}

function generateDecision(
  type: string,
  boardMember: BoardMember,
  marketData: any,
  competitorMoves: any,
  regulations: any
): { reasoning: string; impact: number } {
  const decisionMap: { [key: string]: { reasoning: string; impact: number } } = {
    pricing: {
      reasoning: `Increased pricing by 5% based on market demand ${marketData.demand > 0.7 ? 'surge' : 'stability'}`,
      impact: marketData.demand > 0.7 ? 0.15 : 0.08,
    },
    hiring: {
      reasoning: `Hiring 3 new engineers due to revenue growth of ${marketData.revenueGrowth}%`,
      impact: 0.12,
    },
    inventory: {
      reasoning: `Increased inventory by 20% to meet ${marketData.seasonalFactor > 1 ? 'peak' : 'normal'} demand`,
      impact: 0.1,
    },
    upsell: {
      reasoning: `Launched upsell campaign targeting high-value customers`,
      impact: 0.2,
    },
    expense_cut: {
      reasoning: `Cut operational expenses by 10% due to regulations: ${regulations.restrictionLevel}`,
      impact: -0.05,
    },
  };

  return decisionMap[type] || { reasoning: 'Standard decision', impact: 0.1 };
}

async function getMarketData(companyId: string) {
  return {
    demand: Math.random(),
    revenueGrowth: Math.random() * 100,
    seasonalFactor: 0.8 + Math.random() * 0.4,
  };
}

async function getCompetitorMoves(companyId: string) {
  return {
    priceChanges: Math.random() > 0.5,
    newProducts: Math.random() > 0.7,
  };
}

async function getRegulations(companyId: string) {
  return {
    restrictionLevel: 'medium',
    requiredCompliance: Math.random() > 0.5,
  };
}

export async function overrideDecision(
  decisionId: string,
  companyId: string
): Promise<{ success: boolean; equityImpact: number }> {
  const equityImpact = 0.01; // 1% equity cost per override

  await supabase
    .from('board_decisions')
    .update({ status: 'overridden' })
    .eq('id', decisionId);

  return { success: true, equityImpact };
}

export async function getBoardDecisions(
  companyId: string,
  limit: number = 50
): Promise<Decision[]> {
  const { data: decisions } = await supabase
    .from('board_decisions')
    .select('*')
    .eq('company_id', companyId)
    .order('created_at', { ascending: false })
    .limit(limit);

  return decisions?.map((d: any) => ({
    id: d.id,
    timestamp: new Date(d.created_at),
    type: d.decision_type,
    reasoning: d.reasoning,
    impact: d.impact,
    status: d.status,
    boardMemberId: d.board_member_id,
  })) || [];
}

export function getAIBoardMembers(): BoardMember[] {
  return AI_BOARD_MEMBERS;
}
