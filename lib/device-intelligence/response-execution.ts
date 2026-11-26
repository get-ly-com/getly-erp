/**
 * GODMODE DEVICE INTELLIGENCE - AUTONOMOUS RESPONSE EXECUTION
 * Zero-touch workflow automation based on device signals
 * Handles 7 revenue streams: shrink, fraud, downtime, compliance, labor, safety, device lifecycle
 */

import { createClient } from '@supabase/supabase-js';
import { Database } from '@/types/database';

const supabase = createClient<Database>(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export interface ResponseAction {
  action: string;
  case_type?: string;
  severity?: string;
  auto_assign?: boolean;
  priority?: string;
  escalate_if_unreviewed_hours?: number;
  [key: string]: any;
}

/**
 * Process pending device events and execute response rules
 * Called continuously or on schedule
 */
export async function processDeviceEventsForResponses(): Promise<{
  events_processed: number;
  responses_executed: number;
  revenue_detected: number;
}> {
  try {
    // Get unprocessed events with high confidence or variance
    const { data: events, error } = await supabase
      .from('device_events')
      .select('*')
      .or(
        `erp_variance.gt.50,shrink_signal.is.not.null,fraud_signal.is.not.null,safety_signal.is.not.null,compliance_signal.is.not.null`
      )
      .is('processed_at', null)
      .limit(1000);

    if (error) throw error;

    let responsesExecuted = 0;
    let revenueDetected = 0;

    for (const event of events || []) {
      try {
        // Find matching response rules
        const { data: rules } = await supabase
          .from('response_rule')
          .select('*')
          .eq('trade_id', event.trade_id)
          .eq('is_enabled', true)
          .or(
            `trigger_event.eq.shrink_detected,trigger_event.eq.fraud_detected,trigger_event.eq.downtime_predicted,trigger_event.eq.compliance_gap_detected,trigger_event.eq.safety_hazard_detected`
          );

        // Execute matching rules
        for (const rule of rules || []) {
          if (shouldExecuteRule(event, rule)) {
            const result = await executeResponseRule(rule.id, event);
            if (result.success) responsesExecuted++;
          }
        }

        // Record revenue signals
        const revenues = await recordRevenueFromEvent(event);
        revenueDetected += revenues;

        // Mark event as processed
        await supabase
          .from('device_events')
          .update({ processed_at: new Date().toISOString() })
          .eq('id', event.id);
      } catch (error) {
        console.error(`Failed to process event ${event.id}:`, error);
      }
    }

    console.log(
      `Processed ${events?.length || 0} events: ${responsesExecuted} responses, ${revenueDetected} revenue signals`
    );

    return {
      events_processed: events?.length || 0,
      responses_executed: responsesExecuted,
      revenue_detected: revenueDetected,
    };
  } catch (error) {
    console.error('Device event response processing failed:', error);
    throw error;
  }
}

/**
 * Check if rule should execute based on event signals
 */
function shouldExecuteRule(event: any, rule: any): boolean {
  // Check trigger conditions
  switch (rule.trigger_event) {
    case 'shrink_detected':
      return (event.shrink_signal || 0) > rule.trigger_threshold;

    case 'fraud_detected':
      return (event.fraud_signal || 0) > rule.trigger_threshold;

    case 'equipment_failure_predicted':
      return event.raw_payload?.equipment_failure_predicted === true;

    case 'compliance_gap_detected':
      return event.compliance_signal !== null;

    case 'safety_hazard_detected':
      return event.safety_signal !== null;

    default:
      return false;
  }
}

/**
 * Execute a response rule (creates workflow, triggers actions)
 */
export async function executeResponseRule(
  ruleId: number,
  event: any
): Promise<{
  success: boolean;
  executed_response_id: number;
  actions_queued: number;
  revenue_potential: number;
}> {
  try {
    // Call RPC to execute rule and queue actions
    const { data, error } = await supabase.rpc('execute_response_rule', {
      p_rule_id: ruleId,
      p_device_event_id: event.id,
    });

    if (error) throw error;

    if (!data || data.length === 0) {
      return {
        success: false,
        executed_response_id: 0,
        actions_queued: 0,
        revenue_potential: 0,
      };
    }

    const result = data[0];

    console.log(
      `Rule ${ruleId} executed: response #${result.executed_response_id}, ${result.actions_queued} actions queued`
    );

    return {
      success: true,
      executed_response_id: result.executed_response_id,
      actions_queued: result.actions_queued,
      revenue_potential: calculateRevenueFromEvent(event),
    };
  } catch (error) {
    console.error(`Failed to execute response rule ${ruleId}:`, error);
    return {
      success: false,
      executed_response_id: 0,
      actions_queued: 0,
      revenue_potential: 0,
    };
  }
}

/**
 * Process action queue (execute async actions)
 */
export async function processActionQueue(): Promise<{
  actions_processed: number;
  actions_succeeded: number;
  actions_failed: number;
}> {
  try {
    // Get pending actions (sorted by priority)
    const { data: actions, error } = await supabase
      .from('response_action_queue')
      .select('*')
      .eq('status', 'pending')
      .lte('scheduled_for', new Date().toISOString())
      .order('created_at', { ascending: true })
      .limit(500);

    if (error) throw error;

    let succeeded = 0;
    let failed = 0;

    for (const action of actions || []) {
      try {
        const result = await executeAction(action);
        if (result.success) {
          succeeded++;
        } else {
          failed++;
        }
      } catch (error) {
        console.error(`Action execution failed:`, error);
        failed++;
      }
    }

    return {
      actions_processed: actions?.length || 0,
      actions_succeeded: succeeded,
      actions_failed: failed,
    };
  } catch (error) {
    console.error('Action queue processing failed:', error);
    throw error;
  }
}

/**
 * Execute a single action (cross-module integration)
 */
async function executeAction(action: any): Promise<{
  success: boolean;
  external_id?: string;
  error?: string;
}> {
  try {
    let externalId: string | undefined;

    // Update status to in_progress
    await supabase
      .from('response_action_queue')
      .update({
        status: 'in_progress',
        attempted_at: new Date().toISOString(),
      })
      .eq('id', action.id);

    // Execute based on action type
    switch (action.action_type) {
      case 'create_investigation_case':
        externalId = await createInvestigationCase(action);
        break;

      case 'file_insurance_claim':
        externalId = await fileInsuranceClaim(action);
        break;

      case 'create_maintenance_order':
        externalId = await createMaintenanceOrder(action);
        break;

      case 'order_spare_part':
        externalId = await orderSparePart(action);
        break;

      case 'notify_field_service':
        externalId = await notifyFieldService(action);
        break;

      case 'notify_manager':
        await notifyManager(action);
        break;

      case 'notify_compliance_officer':
        await notifyComplianceOfficer(action);
        break;

      case 'lock_device':
        await lockDevice(action);
        break;

      case 'update_inventory':
        await updateInventory(action);
        break;

      case 'update_rota':
        externalId = await updateRota(action);
        break;

      default:
        throw new Error(`Unknown action type: ${action.action_type}`);
    }

    // Mark as completed
    await supabase
      .from('response_action_queue')
      .update({
        status: 'completed',
        completed_at: new Date().toISOString(),
        result_external_id: externalId,
      })
      .eq('id', action.id);

    return { success: true, external_id: externalId };
  } catch (error) {
    // Update retry logic
    const nextRetryAt = new Date(Date.now() + 60 * 1000); // Retry in 1 minute

    await supabase
      .from('response_action_queue')
      .update({
        status: action.retry_count + 1 >= action.max_retries ? 'failed_max_retries' : 'pending',
        retry_count: action.retry_count + 1,
        next_retry_at: nextRetryAt.toISOString(),
        error_message: String(error),
      })
      .eq('id', action.id);

    console.error(`Action ${action.id} failed (retry ${action.retry_count + 1}/${action.max_retries}):`, error);

    return { success: false, error: String(error) };
  }
}

/**
 * ACTION IMPLEMENTATIONS
 */

async function createInvestigationCase(action: any): Promise<string> {
  // Create case in investigations module
  const { data, error } = await supabase.rpc('create_investigation_case', {
    p_title: `Device Event Investigation - ${action.action_params?.event_id}`,
    p_description: action.action_params?.description,
    p_severity: action.action_params?.severity || 'high',
    p_case_type: action.action_params?.case_type || 'device_anomaly',
  });

  if (error) throw error;
  return data?.case_id;
}

async function fileInsuranceClaim(action: any): Promise<string> {
  // File insurance claim
  const { data, error } = await supabase.rpc('file_insurance_claim', {
    p_claim_type: action.action_params?.claim_type,
    p_amount: action.action_params?.amount,
    p_incident_id: action.action_params?.incident_id,
  });

  if (error) throw error;
  return data?.claim_id;
}

async function createMaintenanceOrder(action: any): Promise<string> {
  // Create maintenance order in field service
  const { data, error } = await supabase.rpc('create_maintenance_order', {
    p_equipment_id: action.action_params?.equipment_id,
    p_priority: action.action_params?.priority || 'high',
    p_description: 'Predictive maintenance - device detected early',
  });

  if (error) throw error;
  return data?.order_id;
}

async function orderSparePart(action: any): Promise<string> {
  // Auto-order spare part from supply chain
  const { data, error } = await supabase.rpc('order_spare_part', {
    p_part_id: action.action_params?.part_id,
    p_quantity: action.action_params?.quantity || 1,
    p_emergency_shipping: action.action_params?.emergency_shipping || false,
  });

  if (error) throw error;
  return data?.order_id;
}

async function notifyFieldService(action: any): Promise<string> {
  // Request field service visit
  const { data, error } = await supabase.rpc('request_field_service_visit', {
    p_location_id: action.action_params?.location_id,
    p_service_type: action.action_params?.service_type,
    p_requested_time: action.action_params?.requested_time,
  });

  if (error) throw error;
  return data?.visit_id;
}

async function notifyManager(action: any): Promise<void> {
  // Send notification to manager
  const { error } = await supabase.rpc('send_notification', {
    p_user_id: action.action_params?.manager_id,
    p_title: action.action_params?.title || 'Action Required - Device Event',
    p_message: action.action_params?.message,
    p_priority: 'high',
  });

  if (error) throw error;
}

async function notifyComplianceOfficer(action: any): Promise<void> {
  // Notify compliance officer
  const { error } = await supabase.rpc('send_notification', {
    p_role: 'compliance_officer',
    p_title: 'Compliance Alert - Device Event Detected',
    p_message: action.action_params?.message,
    p_priority: 'critical',
  });

  if (error) throw error;
}

async function lockDevice(action: any): Promise<void> {
  // Lock/encrypt device
  const { error } = await supabase
    .from('devices')
    .update({
      is_locked: true,
      encryption_level: 'maximum',
      locked_at: new Date().toISOString(),
      locked_reason: 'Compliance violation detected',
    })
    .eq('id', action.action_params?.device_id);

  if (error) throw error;
}

async function updateInventory(action: any): Promise<void> {
  // Adjust inventory
  const { error } = await supabase.rpc('adjust_inventory', {
    p_item_id: action.action_params?.item_id,
    p_adjustment: action.action_params?.quantity_adjustment,
    p_reason: 'Device-detected shrink adjustment',
  });

  if (error) throw error;
}

async function updateRota(action: any): Promise<string> {
  // Update work rota/schedule
  const { data, error } = await supabase.rpc('update_staff_rota', {
    p_staff_id: action.action_params?.staff_id,
    p_adjustment: action.action_params?.hours_adjustment,
    p_reason: 'Device-detected time optimization',
  });

  if (error) throw error;
  return data?.update_id;
}

/**
 * Calculate revenue potential from device event
 */
function calculateRevenueFromEvent(event: any): number {
  let revenue = 0;

  if (event.shrink_signal) {
    revenue += event.shrink_signal * 0.12; // 12% commission
  }

  if (event.fraud_signal) {
    revenue += event.fraud_signal * 0.15; // 15% commission
  }

  if (event.raw_payload?.equipment_failure_predicted) {
    revenue += (event.raw_payload?.downtime_cost || 0) * 0.08; // 8% commission
  }

  if (event.compliance_signal) {
    revenue += (event.raw_payload?.penalty_amount || 0) * 0.10; // 10% commission
  }

  return revenue;
}

/**
 * Record revenue from processed event
 */
async function recordRevenueFromEvent(event: any): Promise<number> {
  try {
    let revenuesRecorded = 0;

    // Shrink revenue
    if ((event.shrink_signal || 0) > 0) {
      await supabase.rpc('record_revenue_detection', {
        p_device_event_id: event.id,
        p_revenue_stream_id: 1, // shrink_recovery stream ID
        p_value_detected: event.shrink_signal,
        p_confidence_score: event.device_confidence,
      });
      revenuesRecorded++;
    }

    // Fraud revenue
    if ((event.fraud_signal || 0) > 0) {
      await supabase.rpc('record_revenue_detection', {
        p_device_event_id: event.id,
        p_revenue_stream_id: 6, // fraud_detection stream ID
        p_value_detected: event.fraud_signal,
        p_confidence_score: event.device_confidence,
      });
      revenuesRecorded++;
    }

    // Downtime prevention revenue
    if (event.raw_payload?.equipment_failure_predicted) {
      await supabase.rpc('record_revenue_detection', {
        p_device_event_id: event.id,
        p_revenue_stream_id: 2, // downtime_prevention stream ID
        p_value_detected: event.raw_payload?.downtime_cost || 0,
        p_confidence_score: event.device_confidence,
      });
      revenuesRecorded++;
    }

    return revenuesRecorded;
  } catch (error) {
    console.error('Failed to record revenue from event:', error);
    return 0;
  }
}

export default {
  processDeviceEventsForResponses,
  executeResponseRule,
  processActionQueue,
};
