import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export interface Patent {
  id: string;
  companyId: string;
  title: string;
  description: string;
  filingStatus: 'filed' | 'approved' | 'pending';
  countries: string[];
  filedDate: Date;
  approvedDate?: Date;
}

export interface LicensingRevenue {
  patentId: string;
  revenue: number;
  activeLicensees: number;
  nextPaymentDate: Date;
}

export async function generateInvention(companyId: string): Promise<Patent> {
  // AI-generated invention based on company's industry
  const { data: company } = await supabase
    .from('autonomous_companies')
    .select('industry, country')
    .eq('id', companyId)
    .single();

  if (!company) throw new Error('Company not found');

  const invention = generateInventionName(company.industry);

  const { data: patent } = await supabase
    .from('patents')
    .insert([
      {
        company_id: companyId,
        title: invention.title,
        description: invention.description,
        industry: company.industry,
        filing_status: 'filed',
        created_at: new Date().toISOString(),
      },
    ])
    .select()
    .single();

  // Auto-file patents in all major countries
  for (const country of ['US', 'EU', 'JP', 'CN', 'IN']) {
    await autoFilePentent(patent.id, company.industry, country);
  }

  return {
    id: patent.id,
    companyId,
    title: invention.title,
    description: invention.description,
    filingStatus: 'filed',
    countries: ['US', 'EU', 'JP', 'CN', 'IN'],
    filedDate: new Date(patent.created_at),
  };
}

function generateInventionName(industry: string): {
  title: string;
  description: string;
} {
  const inventions: { [key: string]: { title: string; description: string }[] } = {
    tech: [
      {
        title: 'AI-Powered Supply Chain Optimizer',
        description: 'Machine learning system for real-time supply chain optimization',
      },
      {
        title: 'Quantum-Resistant Encryption Protocol',
        description: 'Post-quantum cryptography algorithm for secure communications',
      },
    ],
    finance: [
      {
        title: 'Real-Time Currency Arbitrage Engine',
        description: 'Automated cross-border payment optimization system',
      },
    ],
    manufacturing: [
      {
        title: 'IoT-Based Predictive Maintenance System',
        description: 'AI system for predicting equipment failures',
      },
    ],
    healthcare: [
      {
        title: 'Personalized Medicine AI Platform',
        description: 'AI system for personalized treatment recommendations',
      },
    ],
  };

  const industryInventions = inventions[industry] || inventions.tech;
  return industryInventions[Math.floor(Math.random() * industryInventions.length)];
}

async function autoFilePentent(
  patentId: string,
  industry: string,
  country: string
): Promise<void> {
  await supabase.from('patent_filings').insert([
    {
      patent_id: patentId,
      country,
      filing_status: 'filed',
      filed_date: new Date().toISOString(),
      expected_approval_date: new Date(Date.now() + 365 * 24 * 60 * 60 * 1000).toISOString(), // 1 year estimate
    },
  ]);
}

export async function getPatentsByCompany(companyId: string): Promise<Patent[]> {
  const { data: patents } = await supabase
    .from('patents')
    .select('*')
    .eq('company_id', companyId)
    .order('created_at', { ascending: false });

  if (!patents) return [];

  return await Promise.all(
    patents.map(async (p: any) => {
      const { data: filings } = await supabase
        .from('patent_filings')
        .select('country')
        .eq('patent_id', p.id);

      return {
        id: p.id,
        companyId,
        title: p.title,
        description: p.description,
        filingStatus: p.filing_status,
        countries: filings?.map((f) => f.country) || [],
        filedDate: new Date(p.created_at),
      };
    })
  );
}

export async function collectRoyalties(patentId: string): Promise<number> {
  // Calculate royalties from active licenses
  const { data: licenses } = await supabase
    .from('patent_licenses')
    .select('*')
    .eq('patent_id', patentId)
    .eq('status', 'active');

  if (!licenses) return 0;

  let totalRoyalties = 0;

  for (const license of licenses) {
    const monthlyRoyalty = license.licensed_product_sales * 0.05; // 5% royalty rate
    totalRoyalties += monthlyRoyalty;

    // Record royalty payment
    await supabase.from('royalty_payments').insert([
      {
        patent_id: patentId,
        licensee_id: license.licensee_id,
        amount: monthlyRoyalty,
        period: new Date().toISOString().slice(0, 7),
        status: 'pending',
      },
    ]);
  }

  return totalRoyalties;
}

export async function getLicensingRevenue(companyId: string): Promise<LicensingRevenue[]> {
  // Get all patents for company
  const patents = await getPatentsByCompany(companyId);

  const revenues: LicensingRevenue[] = [];

  for (const patent of patents) {
    const { data: licenses } = await supabase
      .from('patent_licenses')
      .select('*')
      .eq('patent_id', patent.id)
      .eq('status', 'active');

    const totalRevenue =
      licenses?.reduce((sum, l) => sum + (l.licensed_product_sales * 0.05 || 0), 0) || 0;

    revenues.push({
      patentId: patent.id,
      revenue: totalRevenue,
      activeLicensees: licenses?.length || 0,
      nextPaymentDate: new Date(Date.now() + 30 * 24 * 60 * 60 * 1000),
    });
  }

  return revenues;
}

export async function getPatentMetrics(companyId: string): Promise<{
  totalPatents: number;
  patentRoi: number;
  licensingRate: number;
  annualRoyaltyIncome: number;
}> {
  const patents = await getPatentsByCompany(companyId);
  const revenues = await getLicensingRevenue(companyId);

  const totalRevenue = revenues.reduce((sum, r) => sum + r.revenue, 0);
  const licensedPatents = revenues.filter((r) => r.activeLicensees > 0).length;

  return {
    totalPatents: patents.length,
    patentRoi: 2.5, // $2.50 ROI per $1 patent cost
    licensingRate: patents.length > 0 ? (licensedPatents / patents.length) * 100 : 0,
    annualRoyaltyIncome: totalRevenue * 12,
  };
}

export async function getMostValuableInventions(
  tenantId: string,
  limit: number = 10
): Promise<
  Array<{
    patentId: string;
    companyId: string;
    title: string;
    royaltyIncome: number;
    licensees: number;
  }>
> {
  const { data: patents } = await supabase
    .from('patents')
    .select('*')
    .eq('tenant_id', tenantId)
    .limit(limit);

  if (!patents) return [];

  const inventions = await Promise.all(
    patents.map(async (p: any) => {
      const { data: licenses } = await supabase
        .from('patent_licenses')
        .select('licensed_product_sales')
        .eq('patent_id', p.id)
        .eq('status', 'active');

      const royaltyIncome =
        licenses?.reduce((sum, l) => sum + (l.licensed_product_sales * 0.05 || 0), 0) || 0;

      return {
        patentId: p.id,
        companyId: p.company_id,
        title: p.title,
        royaltyIncome,
        licensees: licenses?.length || 0,
      };
    })
  );

  return inventions.sort((a, b) => b.royaltyIncome - a.royaltyIncome);
}

export async function getRoyaltyProjections(
  companyId: string
): Promise<{ month: string; projectedRevenue: number }[]> {
  const revenues = await getLicensingRevenue(companyId);
  const monthlyAverage =
    revenues.reduce((sum, r) => sum + r.revenue, 0) / Math.max(revenues.length, 1);

  // Project next 12 months with 2% growth
  return Array.from({ length: 12 }, (_, i) => ({
    month: new Date(Date.now() + i * 30 * 24 * 60 * 60 * 1000)
      .toISOString()
      .slice(0, 7),
    projectedRevenue: monthlyAverage * Math.pow(1.02, i),
  }));
}
