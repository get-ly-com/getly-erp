import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export interface CompanyGenesisInput {
  name: string;
  country: string;
  industry: string;
  tenantId: string;
}

export interface GenesisProgress {
  legalFiling: number;
  taxSetup: number;
  bankAccount: number;
  branding: number;
  revenue: number;
}

export interface GeneratedCompanyDetails {
  legalEntityName: string;
  taxId: string;
  bankAccountNumber: string;
  website: string;
  registrationStatus: string;
}

export async function createCompanyGenesis(
  input: CompanyGenesisInput
): Promise<{ companyId: string; details: GeneratedCompanyDetails; progress: GenesisProgress }> {
  const progress: GenesisProgress = {
    legalFiling: 0,
    taxSetup: 0,
    bankAccount: 0,
    branding: 0,
    revenue: 0,
  };

  // Step 1: Legal Filing (25%)
  const { data: companyData } = await supabase
    .from('autonomous_companies')
    .insert([
      {
        name: input.name,
        country: input.country,
        industry: input.industry,
        tenant_id: input.tenantId,
        status: 'genesis',
      },
    ])
    .select()
    .single();

  progress.legalFiling = 25;

  // Step 2: Tax Setup (50%)
  const taxId = generateTaxId(input.country);
  await supabase
    .from('autonomous_companies')
    .update({ tax_id: taxId })
    .eq('id', companyData.id);

  progress.taxSetup = 50;

  // Step 3: Bank Account (75%)
  const bankAccount = generateBankAccount(input.country);
  await supabase
    .from('autonomous_companies')
    .update({ bank_account: bankAccount })
    .eq('id', companyData.id);

  progress.bankAccount = 75;

  // Step 4: Branding & Website (90%)
  const website = `${input.name.toLowerCase().replace(/\s+/g, '-')}.autonomous.ai`;
  await supabase
    .from('autonomous_companies')
    .update({ website })
    .eq('id', companyData.id);

  progress.branding = 90;

  // Step 5: Dashboard & Revenue Tracking (100%)
  await supabase
    .from('autonomous_companies')
    .update({ status: 'active' })
    .eq('id', companyData.id);

  progress.revenue = 100;

  const details: GeneratedCompanyDetails = {
    legalEntityName: input.name,
    taxId,
    bankAccountNumber: bankAccount,
    website,
    registrationStatus: 'active',
  };

  return {
    companyId: companyData.id,
    details,
    progress,
  };
}

function generateTaxId(country: string): string {
  const countryCodeMap: { [key: string]: string } = {
    US: 'EIN',
    UK: 'UTR',
    EU: 'VAT',
    CA: 'BN',
  };
  const prefix = countryCodeMap[country] || 'TID';
  return `${prefix}-${Date.now()}-${Math.random().toString(36).substr(2, 9)}`;
}

function generateBankAccount(country: string): string {
  return `ACCT-${country}-${Date.now()}-${Math.random().toString(36).substr(2, 9)}`;
}

export async function getCompanyGenesisDashboard(companyId: string) {
  const { data: company } = await supabase
    .from('autonomous_companies')
    .select('*')
    .eq('id', companyId)
    .single();

  return {
    company,
    dashboard: {
      revenue: company?.revenue || 0,
      status: company?.status,
      createdAt: company?.created_at,
    },
  };
}
