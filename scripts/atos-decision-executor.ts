// ATOS Background Job: Autonomous Decision Executor
// Runs every 5 minutes to execute pending approved decisions
// Deploy as: Railway background job or AWS Lambda / Vercel Cron

import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

interface Decision {
  id: string;
  tenant_id: string;
  decision_type: string;
  decision_category: string;
  decision_json: Record<string, any>;
  confidence_score: number;
  reasoning: string;
}

/**
 * Main Executor: Process all pending approved decisions
 * This runs every 5 minutes in background
 */
async function executeAutonomousDecisions() {
  console.log(`[ATOS] Starting decision executor at ${new Date().toISOString()}`);

  try {
    // Get all tenants (pagination)
    const { data: tenants, error: tenantsError } = await supabase
      .from('companies')
      .select('id')
      .is('deleted_at', null);

    if (tenantsError) throw tenantsError;

    if (!tenants || tenants.length === 0) {
      console.log('[ATOS] No tenants to process');
      return;
    }

    let totalExecuted = 0;
    let totalFailed = 0;

    // Process each tenant
    for (const tenant of tenants) {
      try {
        // Call the execution RPC
        const { data: result, error } = await supabase.rpc(
          'atos_execute_pending_decisions',
          { p_tenant_id: tenant.id }
        );

        if (error) {
          console.error(`[ATOS] Error executing decisions for tenant ${tenant.id}:`, error);
          continue;
        }

        if (result) {
          totalExecuted += result.executed_count || 0;
          totalFailed += result.failed_count || 0;

          if ((result.executed_count || 0) > 0) {
            console.log(
              `[ATOS] Tenant ${tenant.id}: ${result.executed_count} executed, ${result.failed_count} failed, $${result.total_revenue_generated} revenue`
            );
          }
        }
      } catch (error) {
        console.error(`[ATOS] Error processing tenant ${tenant.id}:`, error);
      }
    }

    console.log(
      `[ATOS] Execution complete: ${totalExecuted} executed, ${totalFailed} failed`
    );

    // Log summary
    await logExecutorSummary({
      total_executed: totalExecuted,
      total_failed: totalFailed,
      timestamp: new Date(),
    });
  } catch (error) {
    console.error('[ATOS] Critical error in decision executor:', error);
    throw error;
  }
}

/**
 * Log execution summary to database for monitoring
 */
async function logExecutorSummary(summary: Record<string, any>) {
  try {
    await supabase.from('atos_executor_logs').insert({
      execution_summary: summary,
      executed_at: new Date(),
    });
  } catch (error) {
    console.error('[ATOS] Failed to log executor summary:', error);
  }
}

/**
 * Handle specific decision types
 */
async function executeDecision(decision: Decision): Promise<boolean> {
  console.log(`[ATOS] Executing ${decision.decision_type} for tenant ${decision.tenant_id}`);

  try {
    switch (decision.decision_type) {
      case 'invoice_approval':
        return await executeInvoiceApproval(decision);

      case 'crew_assignment':
        return await executeCrewAssignment(decision);

      case 'email_send':
        return await executeSendEmail(decision);

      case 'pricing_adjustment':
        return await executePricingAdjustment(decision);

      case 'tax_filing':
        return await executeTaxFiling(decision);

      default:
        console.warn(`[ATOS] Unknown decision type: ${decision.decision_type}`);
        return false;
    }
  } catch (error) {
    console.error(`[ATOS] Error executing decision ${decision.id}:`, error);
    return false;
  }
}

/**
 * Execute Invoice Approval
 */
async function executeInvoiceApproval(decision: Decision): Promise<boolean> {
  const { invoice_id, vendor_id, amount } = decision.decision_json;

  console.log(`[ATOS] Approving invoice ${invoice_id} for $${amount}`);

  // Update invoice status to approved
  const { error } = await supabase
    .from('invoices')
    .update({ status: 'approved', approved_by: 'atos_ai', approved_at: new Date() })
    .eq('id', invoice_id);

  if (error) {
    console.error(`[ATOS] Failed to approve invoice ${invoice_id}:`, error);
    return false;
  }

  return true;
}

/**
 * Execute Crew Assignment
 */
async function executeCrewAssignment(decision: Decision): Promise<boolean> {
  const { job_id, crew_id, estimated_duration } = decision.decision_json;

  console.log(`[ATOS] Assigning job ${job_id} to crew ${crew_id}`);

  // Update job with assigned crew
  const { error } = await supabase
    .from('jobs')
    .update({
      assigned_crew_id: crew_id,
      status: 'assigned',
      assigned_at: new Date(),
    })
    .eq('id', job_id);

  if (error) {
    console.error(`[ATOS] Failed to assign job ${job_id}:`, error);
    return false;
  }

  // Send SMS/push notification to crew
  // TODO: Implement notification service

  return true;
}

/**
 * Execute Send Email
 */
async function executeSendEmail(decision: Decision): Promise<boolean> {
  const { recipient, subject, template, variables } = decision.decision_json;

  console.log(`[ATOS] Sending email to ${recipient}`);

  // TODO: Implement email service (Sendgrid, Resend, etc)

  return true;
}

/**
 * Execute Pricing Adjustment
 */
async function executePricingAdjustment(decision: Decision): Promise<boolean> {
  const { service_id, new_price, change_reason } = decision.decision_json;

  console.log(`[ATOS] Updating price for service ${service_id} to $${new_price}`);

  const { error } = await supabase
    .from('services')
    .update({
      price: new_price,
      updated_by: 'atos_ai',
      updated_at: new Date(),
    })
    .eq('id', service_id);

  if (error) {
    console.error(`[ATOS] Failed to update price for service ${service_id}:`, error);
    return false;
  }

  return true;
}

/**
 * Execute Tax Filing
 */
async function executeTaxFiling(decision: Decision): Promise<boolean> {
  const { tenant_id, filing_type, period } = decision.decision_json;

  console.log(
    `[ATOS] Submitting ${filing_type} tax filing for ${period} (tenant: ${tenant_id})`
  );

  // TODO: Integrate with tax authority APIs (varies by country)

  return true;
}

/**
 * Healthcheck endpoint (for Vercel Cron, Railway, etc)
 */
export async function healthcheck() {
  return {
    status: 'healthy',
    timestamp: new Date().toISOString(),
    version: '1.0.0',
  };
}

/**
 * Main handler for Vercel Cron
 */
export async function POST(req: Request) {
  // Verify cron secret
  if (req.headers.get('authorization') !== `Bearer ${process.env.CRON_SECRET}`) {
    return new Response(JSON.stringify({ error: 'Unauthorized' }), { status: 401 });
  }

  try {
    await executeAutonomousDecisions();

    return new Response(
      JSON.stringify({
        success: true,
        message: 'Autonomous decisions executed',
        timestamp: new Date().toISOString(),
      }),
      { status: 200 }
    );
  } catch (error) {
    console.error('[ATOS] Cron handler error:', error);
    return new Response(
      JSON.stringify({
        success: false,
        error: error instanceof Error ? error.message : 'Unknown error',
      }),
      { status: 500 }
    );
  }
}

/**
 * Direct execution (for local testing)
 */
if (require.main === module) {
  executeAutonomousDecisions()
    .then(() => {
      console.log('[ATOS] Executor completed successfully');
      process.exit(0);
    })
    .catch((error) => {
      console.error('[ATOS] Executor failed:', error);
      process.exit(1);
    });
}

export default executeAutonomousDecisions;
