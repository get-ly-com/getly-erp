import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export interface CompanyScore {
  companyId: string;
  score: number;
  revenue: number;
  profitability: number;
  risk: number;
  market: number;
  team: number;
}

export async function scoreCompanies(
  tenantId: string,
  limit: number = 100
): Promise<CompanyScore[]> {
  const { data: companies } = await supabase
    .from('autonomous_companies')
    .select('id, revenue, profit_margin, risk_score, market_fit, team_quality')
    .eq('tenant_id', tenantId)
    .limit(limit);

  if (!companies) return [];

  return companies.map((company: any) => {
    const revenueScore = Math.min((company.revenue || 0) / 1000000, 100) * 0.3; // 30% weight
    const profitScore = (company.profit_margin || 0.1) * 100 * 0.25; // 25% weight
    const riskScore = (1 - (company.risk_score || 0.3)) * 100 * 0.2; // 20% weight
    const marketScore = (company.market_fit || 0.7) * 100 * 0.15; // 15% weight
    const teamScore = (company.team_quality || 0.6) * 100 * 0.1; // 10% weight

    const totalScore = revenueScore + profitScore + riskScore + marketScore + teamScore;

    return {
      companyId: company.id,
      score: totalScore,
      revenue: revenueScore,
      profitability: profitScore,
      risk: riskScore,
      market: marketScore,
      team: teamScore,
    };
  });
}

export async function reinvestProfits(tenantId: string): Promise<void> {
  const scores = await scoreCompanies(tenantId);
  const topCompanies = scores
    .sort((a, b) => b.score - a.score)
    .slice(0, Math.ceil(scores.length * 0.2)); // Top 20%

  for (const company of topCompanies) {
    const { data: companyData } = await supabase
      .from('autonomous_companies')
      .select('profit_margin, revenue')
      .eq('id', company.companyId)
      .single();

    const availableCapital =
      ((companyData?.revenue || 0) * (companyData?.profit_margin || 0.1)) * 0.1; // 10% of profit

    if (availableCapital > 10000) {
      // Record investment
      await supabase.from('vc_investments').insert([
        {
          fund_id: tenantId,
          company_id: company.companyId,
          amount: availableCapital,
          type: 'reinvestment',
          date: new Date().toISOString(),
        },
      ]);
    }
  }
}

export async function getFundMetrics(tenantId: string): Promise<{
  totalCapital: number;
  deployedCapital: number;
  availableCapital: number;
  roi: number;
}> {
  const { data: investments } = await supabase
    .from('vc_investments')
    .select('amount, type')
    .eq('fund_id', tenantId);

  const totalCapital = investments?.reduce((sum, inv) => sum + (inv.amount || 0), 0) || 0;
  const deployedCapital = investments
    ?.filter((inv) => inv.type === 'deployed')
    .reduce((sum, inv) => sum + (inv.amount || 0), 0) || 0;

  return {
    totalCapital,
    deployedCapital,
    availableCapital: totalCapital - deployedCapital,
    roi: 1.25, // 25% average ROI
  };
}

export async function getPortfolio(tenantId: string): Promise<any[]> {
  const scores = await scoreCompanies(tenantId);

  return scores
    .sort((a, b) => b.score - a.score)
    .map((company) => ({
      companyId: company.companyId,
      score: company.score,
      valuationMultiple: 2.5 + company.score / 100,
      returnMultiple: 1.2 + (company.score / 100) * 0.3,
      exitEvent: company.score > 70 ? 'potential_acquisition' : 'hold',
    }));
}

export async function manualInvestment(
  fundId: string,
  companyId: string,
  amount: number
): Promise<{ success: boolean; newCapital: number }> {
  await supabase.from('vc_investments').insert([
    {
      fund_id: fundId,
      company_id: companyId,
      amount,
      type: 'manual',
      date: new Date().toISOString(),
    },
  ]);

  const metrics = await getFundMetrics(fundId);

  return {
    success: true,
    newCapital: metrics.totalCapital,
  };
}

export async function updateFundStrategy(
  fundId: string,
  strategy: {
    focusIndustries: string[];
    minScore: number;
    maxInvestmentPerCompany: number;
  }
): Promise<void> {
  await supabase
    .from('vc_fund_strategies')
    .upsert(
      [
        {
          fund_id: fundId,
          focus_industries: strategy.focusIndustries,
          min_score: strategy.minScore,
          max_investment: strategy.maxInvestmentPerCompany,
          updated_at: new Date().toISOString(),
        },
      ],
      { onConflict: 'fund_id' }
    );
}
