import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export interface EquityMetrics {
  revenueGrowth: number;
  profitMargin: number;
  riskScore: number;
  marketFit: number;
}

export async function checkSpawnThresholds(companyId: string): Promise<boolean> {
  const { data: company } = await supabase
    .from('autonomous_companies')
    .select('revenue, monthly_growth')
    .eq('id', companyId)
    .single();

  if (!company) return false;

  const growthRate = company.monthly_growth || 0;
  const revenue = company.revenue || 0;

  // Spawn new company if revenue growth > 50% month-over-month
  return growthRate > 0.5 && revenue > 100000;
}

export async function spawnNewCompany(
  parentCompanyId: string,
  newCompanyName: string,
  country: string,
  industry: string
): Promise<string> {
  const { data: parentCompany } = await supabase
    .from('autonomous_companies')
    .select('tenant_id, revenue')
    .eq('id', parentCompanyId)
    .single();

  // Create new spinoff company with 10% of parent revenue
  const { data: newCompany } = await supabase
    .from('autonomous_companies')
    .insert([
      {
        name: newCompanyName,
        country,
        industry,
        tenant_id: parentCompany.tenant_id,
        parent_company_id: parentCompanyId,
        revenue: (parentCompany.revenue || 0) * 0.1,
        status: 'active',
      },
    ])
    .select()
    .single();

  // Record equity relationship
  await supabase.from('equity_relationships').insert([
    {
      parent_id: parentCompanyId,
      child_id: newCompany.id,
      ownership_percentage: 51, // Parent owns 51% of spinoff
      created_at: new Date().toISOString(),
    },
  ]);

  return newCompany.id;
}

export async function calculateDividends(companyId: string, month: string): Promise<void> {
  const { data: company } = await supabase
    .from('autonomous_companies')
    .select('revenue, profit_margin, tenant_id')
    .eq('id', companyId)
    .single();

  if (!company) return;

  const profit = (company.revenue || 0) * (company.profit_margin || 0.1);
  const dividendPerShare = profit / 1000; // Assuming 1000 shares

  // Record dividend payment
  await supabase.from('dividend_payments').insert([
    {
      company_id: companyId,
      amount: dividendPerShare,
      period: month,
      status: 'pending',
    },
  ]);
}

export async function getOwnershipTree(companyId: string): Promise<any> {
  // Recursive function to build ownership tree
  const { data: relationships } = await supabase
    .from('equity_relationships')
    .select('*')
    .eq('parent_id', companyId);

  const { data: company } = await supabase
    .from('autonomous_companies')
    .select('id, name, revenue, status')
    .eq('id', companyId)
    .single();

  const children = relationships
    ? await Promise.all(
        relationships.map((rel) => getOwnershipTree(rel.child_id))
      )
    : [];

  return {
    id: company.id,
    name: company.name,
    revenue: company.revenue,
    status: company.status,
    children,
    ownership: relationships?.map((r) => ({
      childId: r.child_id,
      ownership: r.ownership_percentage,
    })) || [],
  };
}

export async function getNetworkMetrics(tenantId: string): Promise<{
  totalCompanies: number;
  spawnRate: number;
  avgRevenue: number;
  networkSize: number;
}> {
  const { data: companies } = await supabase
    .from('autonomous_companies')
    .select('id, revenue, created_at')
    .eq('tenant_id', tenantId);

  if (!companies || companies.length === 0) {
    return {
      totalCompanies: 0,
      spawnRate: 0,
      avgRevenue: 0,
      networkSize: 0,
    };
  }

  const thirtyDaysAgo = new Date(Date.now() - 30 * 24 * 60 * 60 * 1000);
  const recentCompanies = companies.filter(
    (c) => new Date(c.created_at) > thirtyDaysAgo
  );

  return {
    totalCompanies: companies.length,
    spawnRate: (recentCompanies.length / companies.length) * 100,
    avgRevenue: companies.reduce((sum, c) => sum + (c.revenue || 0), 0) / companies.length,
    networkSize: companies.length,
  };
}

export async function getEquityMetrics(companyId: string): Promise<EquityMetrics> {
  const { data: company } = await supabase
    .from('autonomous_companies')
    .select('revenue, profit_margin, monthly_growth, risk_score, market_fit')
    .eq('id', companyId)
    .single();

  return {
    revenueGrowth: company?.monthly_growth || 0,
    profitMargin: company?.profit_margin || 0.1,
    riskScore: company?.risk_score || 0.3,
    marketFit: company?.market_fit || 0.7,
  };
}
