import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export interface PayrollSummary {
  companyId: string;
  country: string;
  totalEmployees: number;
  totalPayroll: number;
  taxes: number;
  benefits: number;
  period: string;
}

export interface TaxFilingStatus {
  country: string;
  status: 'filed' | 'pending' | 'failed';
  filingDate: Date;
  dueDate: Date;
}

export async function processPayroll(companyId: string, period: string): Promise<void> {
  // Get company employees by country
  const { data: employees } = await supabase
    .from('employees')
    .select('id, salary, country, tax_bracket')
    .eq('company_id', companyId);

  if (!employees || employees.length === 0) return;

  for (const employee of employees) {
    const taxRate = getTaxRate(employee.country, employee.tax_bracket);
    const grossSalary = employee.salary;
    const taxes = grossSalary * taxRate;
    const netSalary = grossSalary - taxes;

    // Record payroll entry
    await supabase.from('payroll_entries').insert([
      {
        employee_id: employee.id,
        company_id: companyId,
        period,
        gross_salary: grossSalary,
        taxes,
        net_salary: netSalary,
        status: 'processed',
      },
    ]);
  }

  // Auto-file tax returns for all countries
  const countries = [...new Set(employees.map((e) => e.country))];
  for (const country of countries) {
    await autoFileTaxReturn(companyId, country, period);
  }
}

async function autoFileTaxReturn(
  companyId: string,
  country: string,
  period: string
): Promise<void> {
  // Calculate totals for country
  const { data: payrollEntries } = await supabase
    .from('payroll_entries')
    .select('taxes, gross_salary')
    .eq('company_id', companyId)
    .eq('period', period);

  const totalTaxes =
    payrollEntries?.reduce((sum, entry) => sum + (entry.taxes || 0), 0) || 0;
  const totalPayroll =
    payrollEntries?.reduce((sum, entry) => sum + (entry.gross_salary || 0), 0) || 0;

  // Check compliance
  const isCompliant = await checkComplianceViolations(companyId, country);

  // Auto-file tax return
  await supabase.from('tax_filings').insert([
    {
      company_id: companyId,
      country,
      period,
      total_taxes: totalTaxes,
      total_payroll: totalPayroll,
      status: isCompliant ? 'filed' : 'failed',
      filing_date: new Date().toISOString(),
    },
  ]);
}

async function checkComplianceViolations(companyId: string, country: string): Promise<boolean> {
  // Check minimum wage, work hours, benefits compliance
  const { data: violations } = await supabase
    .from('compliance_violations')
    .select('id')
    .eq('company_id', companyId)
    .eq('country', country)
    .eq('resolved', false);

  return !violations || violations.length === 0;
}

function getTaxRate(country: string, taxBracket: string): number {
  const taxRates: { [key: string]: { [key: string]: number } } = {
    US: { low: 0.12, medium: 0.22, high: 0.37 },
    UK: { low: 0.2, medium: 0.4, high: 0.45 },
    EU: { low: 0.19, medium: 0.37, high: 0.55 },
    CA: { low: 0.15, medium: 0.29, high: 0.33 },
  };

  const countryRates = taxRates[country] || { low: 0.1, medium: 0.2, high: 0.3 };
  return countryRates[taxBracket] || 0.15;
}

export async function getPayrollSummary(
  companyId: string,
  period: string
): Promise<PayrollSummary | null> {
  const { data: entries } = await supabase
    .from('payroll_entries')
    .select('taxes, gross_salary, employee_id')
    .eq('company_id', companyId)
    .eq('period', period);

  if (!entries || entries.length === 0) return null;

  const totalPayroll = entries.reduce((sum, e) => sum + (e.gross_salary || 0), 0);
  const totalTaxes = entries.reduce((sum, e) => sum + (e.taxes || 0), 0);

  return {
    companyId,
    country: 'Multi-Country',
    totalEmployees: entries.length,
    totalPayroll,
    taxes: totalTaxes,
    benefits: totalPayroll * 0.1, // Assuming 10% benefits
    period,
  };
}

export async function getTaxFilingStatus(
  companyId: string
): Promise<TaxFilingStatus[]> {
  const { data: filings } = await supabase
    .from('tax_filings')
    .select('*')
    .eq('company_id', companyId)
    .order('filing_date', { ascending: false });

  return filings?.map((f: any) => ({
    country: f.country,
    status: f.status,
    filingDate: new Date(f.filing_date),
    dueDate: new Date(new Date(f.filing_date).getTime() + 90 * 24 * 60 * 60 * 1000),
  })) || [];
}

export async function getComplianceStatus(
  companyId: string
): Promise<{ violations: any[]; correctionsMade: number; complianceRate: number }> {
  const { data: violations } = await supabase
    .from('compliance_violations')
    .select('*')
    .eq('company_id', companyId);

  const resolved = violations?.filter((v) => v.resolved).length || 0;
  const total = violations?.length || 1;

  return {
    violations: violations || [],
    correctionsMade: resolved,
    complianceRate: (resolved / total) * 100,
  };
}
