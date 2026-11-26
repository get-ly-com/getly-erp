import { getDatabase } from '../lib/database';
import { logger } from '../lib/logger';
import { approvalWorkflow } from '../lib/approval-workflow';
import { v4 as uuidv4 } from 'uuid';

// Compliance requirements by country
const COMPLIANCE_REQUIREMENTS: Record<string, any> = {
  SA: {
    payroll: { saudization_ratio: 0.5, labor_law_compliance: true, kafala_system: true },
    tax: { vat_rate: 0.15, corporate_tax: 0.2, withholding_tax: true },
    eInvoicing: { required: true, format: 'ZATCA' },
    deadlines: [
      { type: 'payroll_reporting', month: 'monthly', days_before: 15 },
      { type: 'tax_filing', month: 'quarterly', days_before: 30 },
      { type: 'audit', month: 'annual', days_before: 60 },
    ],
  },
  AE: {
    payroll: { uae_nationals_ratio: 0.5, labor_law_compliance: true },
    tax: { corporate_tax: 0.0, vat_rate: 0.05, withholding_tax: true },
    eInvoicing: { required: true, format: 'FTA' },
    deadlines: [
      { type: 'payroll_reporting', month: 'monthly', days_before: 10 },
      { type: 'vat_filing', month: 'monthly', days_before: 28 },
    ],
  },
  GB: {
    payroll: { paye_compliance: true, ni_contributions: true },
    tax: { vat_rate: 0.2, corporate_tax: 0.19, payroll_tax: true },
    eInvoicing: { required: false, format: 'optional' },
    deadlines: [
      { type: 'payroll_reporting', month: 'monthly', days_before: 20 },
      { type: 'tax_return', month: 'annual', days_before: 90 },
      { type: 'vat_filing', month: 'quarterly', days_before: 30 },
    ],
  },
  US: {
    payroll: { federal_tax_compliance: true, state_tax_compliance: true },
    tax: { federal_income_tax: 0.21, state_varies: true, payroll_tax: true },
    eInvoicing: { required: false, format: 'optional' },
    deadlines: [
      { type: 'payroll_reporting', month: 'quarterly', days_before: 15 },
      { type: 'tax_return', month: 'annual', days_before: 60 },
      { type: 'form_941', month: 'quarterly', days_before: 10 },
    ],
  },
  DE: {
    payroll: { social_contributions: true, tax_withholding: true },
    tax: { vat_rate: 0.19, corporate_tax: 0.3, solidarity_surcharge: 0.055 },
    eInvoicing: { required: true, format: 'XRechnung' },
    deadlines: [
      { type: 'payroll_reporting', month: 'monthly', days_before: 20 },
      { type: 'vat_filing', month: 'monthly', days_before: 20 },
    ],
  },
  FR: {
    payroll: { social_contributions: true, tax_withholding: true },
    tax: { vat_rate: 0.2, corporate_tax: 0.25, payroll_tax: true },
    eInvoicing: { required: true, format: 'Factur-X' },
    deadlines: [
      { type: 'payroll_reporting', month: 'monthly', days_before: 15 },
      { type: 'tax_filing', month: 'annual', days_before: 90 },
    ],
  },
  JP: {
    payroll: { social_insurance: true, tax_withholding: true },
    tax: { consumption_tax: 0.1, corporate_tax: 0.231, payroll_tax: true },
    eInvoicing: { required: false, format: 'optional' },
    deadlines: [
      { type: 'payroll_reporting', month: 'monthly', days_before: 20 },
      { type: 'tax_return', month: 'annual', days_before: 60 },
    ],
  },
  CN: {
    payroll: { social_insurance: true, housing_fund: true, tax_withholding: true },
    tax: { vat_rate: 0.13, corporate_tax: 0.25, payroll_tax: true },
    eInvoicing: { required: true, format: 'FAPIAO' },
    deadlines: [
      { type: 'payroll_reporting', month: 'monthly', days_before: 15 },
      { type: 'tax_filing', month: 'quarterly', days_before: 30 },
    ],
  },
  IN: {
    payroll: { pf_contribution: true, esi_contribution: true, tds: true },
    tax: { gst_rate_varies: true, corporate_tax: 0.25, payroll_tax: true },
    eInvoicing: { required: true, format: 'GST-INV' },
    deadlines: [
      { type: 'payroll_reporting', month: 'monthly', days_before: 20 },
      { type: 'gst_filing', month: 'monthly', days_before: 20 },
    ],
  },
  BR: {
    payroll: { inss_contribution: true, fgts: true, tax_withholding: true },
    tax: { icms_rate_varies: true, ipi_varies: true, pis_cofins: 0.0765 },
    eInvoicing: { required: true, format: 'NFe' },
    deadlines: [
      { type: 'payroll_reporting', month: 'monthly', days_before: 20 },
      { type: 'tax_filing', month: 'monthly', days_before: 20 },
    ],
  },
};

export class ComplianceAgent {
  private db = getDatabase();

  async analyzeCompliance(tenantId: string): Promise<void> {
    try {
      // Get company info
      const { data: company } = await this.db
        .from('companies')
        .select('*, user_id')
        .eq('id', tenantId)
        .single();

      if (!company) {
        logger.warn('Company not found', { tenantId });
        return;
      }

      const country = company.country || 'US';
      const requirements = COMPLIANCE_REQUIREMENTS[country] || COMPLIANCE_REQUIREMENTS.US;

      // Check each compliance area
      await this.checkPayrollCompliance(tenantId, country, requirements);
      await this.checkTaxCompliance(tenantId, country, requirements);
      await this.checkEInvoicing(tenantId, country, requirements);
      await this.checkUpcomingDeadlines(tenantId, country, requirements);
      await this.generateComplianceReport(tenantId, country);
    } catch (error) {
      logger.error('Compliance analysis failed', error, { tenantId });
    }
  }

  private async checkPayrollCompliance(
    tenantId: string,
    country: string,
    requirements: any,
  ): Promise<void> {
    try {
      const { data: employees } = await this.db
        .from('employees')
        .select('*')
        .eq('tenant_id', tenantId);

      if (!employees || employees.length === 0) {
        return;
      }

      const issues: string[] = [];

      // Check payroll requirements
      if (requirements.payroll.saudization_ratio && country === 'SA') {
        const localEmployees = employees.filter(e => e.nationality === 'SA').length;
        const ratio = localEmployees / employees.length;
        if (ratio < requirements.payroll.saudization_ratio) {
          issues.push(
            `Saudization ratio ${(ratio * 100).toFixed(1)}% below requirement of ${(requirements.payroll.saudization_ratio * 100).toFixed(0)}%`,
          );
        }
      }

      // Check tax withholding
      if (requirements.payroll.tax_withholding) {
        const { data: payroll } = await this.db
          .from('payroll_records')
          .select('*')
          .eq('tenant_id', tenantId)
          .gte('created_at', new Date(Date.now() - 30 * 24 * 60 * 60 * 1000).toISOString());

        const noWithholding = payroll?.filter(p => !p.tax_withheld).length || 0;
        if (noWithholding > 0) {
          issues.push(`${noWithholding} payroll records missing tax withholding`);
        }
      }

      // Queue recommendations if issues found
      for (const issue of issues) {
        await approvalWorkflow.queueRecommendation(tenantId, 'compliance', {
          title: `Payroll Compliance Issue - ${country}`,
          description: issue,
          country,
          data: { issue_type: 'payroll', requirement: requirements.payroll },
        });
      }
    } catch (error) {
      logger.error('Payroll compliance check failed', error, { tenantId, country });
    }
  }

  private async checkTaxCompliance(
    tenantId: string,
    country: string,
    requirements: any,
  ): Promise<void> {
    try {
      const issues: string[] = [];

      // Check VAT compliance
      if (requirements.tax.vat_rate) {
        const { data: invoices } = await this.db
          .from('invoices')
          .select('*')
          .eq('tenant_id', tenantId)
          .gte('created_at', new Date(Date.now() - 30 * 24 * 60 * 60 * 1000).toISOString());

        const missingVAT = invoices?.filter(inv => !inv.vat_amount).length || 0;
        if (missingVAT > 0) {
          issues.push(`${missingVAT} invoices missing VAT calculation`);
        }
      }

      // Check tax filing deadlines
      const { data: filings } = await this.db
        .from('tax_filings')
        .select('*')
        .eq('tenant_id', tenantId)
        .eq('country', country)
        .gte('due_date', new Date().toISOString());

      if (!filings || filings.length === 0) {
        const nextDeadline = this.getNextTaxDeadline(country);
        if (nextDeadline) {
          issues.push(`No tax filing scheduled for ${country} - next deadline: ${nextDeadline}`);
        }
      }

      // Queue recommendations
      for (const issue of issues) {
        await approvalWorkflow.queueRecommendation(tenantId, 'tax', {
          title: `Tax Compliance Issue - ${country}`,
          description: issue,
          country,
          data: { issue_type: 'tax', requirement: requirements.tax },
        });
      }
    } catch (error) {
      logger.error('Tax compliance check failed', error, { tenantId, country });
    }
  }

  private async checkEInvoicing(
    tenantId: string,
    country: string,
    requirements: any,
  ): Promise<void> {
    try {
      if (!requirements.eInvoicing?.required) {
        return;
      }

      const { data: invoices } = await this.db
        .from('invoices')
        .select('*')
        .eq('tenant_id', tenantId)
        .eq('eInvoicing_status', null)
        .limit(10);

      if (invoices && invoices.length > 0) {
        await approvalWorkflow.queueRecommendation(tenantId, 'compliance', {
          title: `eInvoicing Required - ${country}`,
          description: `${invoices.length} invoices need eInvoicing conversion (format: ${requirements.eInvoicing.format})`,
          country,
          data: {
            issue_type: 'einvoicing',
            format: requirements.eInvoicing.format,
          },
        });
      }
    } catch (error) {
      logger.error('eInvoicing check failed', error, { tenantId, country });
    }
  }

  private async checkUpcomingDeadlines(
    tenantId: string,
    country: string,
    requirements: any,
  ): Promise<void> {
    try {
      const now = new Date();
      const nextMonth = new Date(now.getTime() + 30 * 24 * 60 * 60 * 1000);

      for (const deadline of requirements.deadlines || []) {
        // Check if deadline already tracked
        const { data: existing } = await this.db
          .from('compliance_deadlines')
          .select('*')
          .eq('tenant_id', tenantId)
          .eq('country', country)
          .eq('regulation', deadline.type)
          .eq('status', 'pending');

        if (existing && existing.length > 0) {
          continue;
        }

        // Create compliance deadline record
        const dueDate = this.calculateDeadlineDate(deadline);
        if (dueDate <= nextMonth) {
          await this.db.from('compliance_deadlines').insert([
            {
              id: uuidv4(),
              tenant_id: tenantId,
              country,
              regulation: deadline.type,
              deadline_date: dueDate.toISOString(),
              status: 'pending',
              priority: this.getPriority(dueDate),
              created_at: new Date().toISOString(),
            },
          ]);

          // Queue recommendation
          await approvalWorkflow.queueRecommendation(tenantId, 'compliance', {
            title: `${deadline.type} Deadline - ${country}`,
            description: `Upcoming deadline: ${deadline.type} due on ${dueDate.toDateString()}`,
            country,
            data: { deadline_type: deadline.type },
          });
        }
      }
    } catch (error) {
      logger.error('Deadline check failed', error, { tenantId, country });
    }
  }

  private async generateComplianceReport(tenantId: string, country: string): Promise<void> {
    try {
      const { data: deadlines } = await this.db
        .from('compliance_deadlines')
        .select('*')
        .eq('tenant_id', tenantId)
        .eq('country', country);

      const { data: filings } = await this.db
        .from('tax_filings')
        .select('*')
        .eq('tenant_id', tenantId)
        .eq('country', country);

      const report = {
        country,
        total_deadlines: deadlines?.length || 0,
        pending_deadlines: deadlines?.filter(d => d.status === 'pending').length || 0,
        completed_deadlines: deadlines?.filter(d => d.status === 'completed').length || 0,
        missed_deadlines: deadlines?.filter(d => d.status === 'missed').length || 0,
        tax_filings: filings?.length || 0,
        generated_at: new Date().toISOString(),
      };

      logger.info('Compliance report', { tenantId, country, report });

      // Store report
      await this.db.from('compliance_reports').insert([
        {
          id: uuidv4(),
          tenant_id: tenantId,
          country,
          report,
          created_at: new Date().toISOString(),
        },
      ]);
    } catch (error) {
      logger.error('Report generation failed', error, { tenantId, country });
    }
  }

  private getNextTaxDeadline(country: string): string | null {
    const requirements = COMPLIANCE_REQUIREMENTS[country];
    if (!requirements || !requirements.deadlines) {
      return null;
    }
    const taxDeadline = requirements.deadlines.find(d => d.type.includes('tax'));
    return taxDeadline ? taxDeadline.type : null;
  }

  private calculateDeadlineDate(deadline: any): Date {
    const now = new Date();
    const daysInMonth = 30;
    return new Date(now.getTime() + (daysInMonth - deadline.days_before) * 24 * 60 * 60 * 1000);
  }

  private getPriority(dueDate: Date): 'low' | 'medium' | 'high' | 'critical' {
    const daysUntilDue = Math.floor(
      (dueDate.getTime() - new Date().getTime()) / (24 * 60 * 60 * 1000),
    );
    if (daysUntilDue <= 0) return 'critical';
    if (daysUntilDue <= 7) return 'high';
    if (daysUntilDue <= 14) return 'medium';
    return 'low';
  }
}

export const complianceAgent = new ComplianceAgent();
