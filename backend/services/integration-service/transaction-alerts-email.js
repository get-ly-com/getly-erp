/**
 * Transaction Cap Alert Email Service
 * Sends alerts when transaction usage crosses thresholds: 70%, 85%, 95%, 110%
 */

const nodemailer = require('nodemailer');
const { createClient } = require('@supabase/supabase-js');

const supabase = createClient(
  process.env.SUPABASE_URL,
  process.env.SUPABASE_SERVICE_ROLE_KEY
);

// Initialize email transporter
const transporter = nodemailer.createTransport({
  host: process.env.SMTP_HOST,
  port: process.env.SMTP_PORT || 587,
  auth: {
    user: process.env.SMTP_USER,
    pass: process.env.SMTP_PASSWORD,
  },
});

/**
 * Email template for transaction cap alerts
 */
function getEmailTemplate(tenant, usage, alertLevel) {
  const thresholdMessages = {
    70: {
      subject: "Your transaction usage is at 70%",
      title: "You're using 70% of your monthly transactions",
      color: '#3B82F6',
      urgency: 'moderate',
    },
    85: {
      subject: "Warning: Transaction usage at 85%",
      title: "You're at 85% of your monthly transaction limit",
      color: '#FBBF24',
      urgency: 'high',
    },
    95: {
      subject: "URGENT: Only 5% of transactions remaining",
      title: "URGENT: You have only 5% of transactions left",
      color: '#F97316',
      urgency: 'critical',
    },
    110: {
      subject: "Service is now read-only: Transaction limit exceeded",
      title: "Transaction Limit Exceeded - Action Required",
      color: '#DC2626',
      urgency: 'critical',
    },
  };

  const config = thresholdMessages[alertLevel] || thresholdMessages[70];
  const remaining = usage.limit - usage.used;
  const percentLeft = 100 - usage.percent_used;

  return {
    subject: config.subject,
    html: `
<!DOCTYPE html>
<html>
<head>
  <meta charset="UTF-8">
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, 'Helvetica Neue', Arial, sans-serif; color: #1f2937; line-height: 1.6; }
    .container { max-width: 600px; margin: 0 auto; }
    .header { background: ${config.color}; color: white; padding: 24px; text-align: center; border-radius: 8px 8px 0 0; }
    .content { background: #fff; border: 1px solid #e5e7eb; border-radius: 0 0 8px 8px; padding: 24px; }
    .metric { display: inline-block; background: #f3f4f6; padding: 12px 16px; border-radius: 6px; margin: 8px 4px; }
    .metric-label { font-size: 12px; color: #6b7280; display: block; }
    .metric-value { font-size: 24px; font-weight: bold; color: #1f2937; display: block; }
    .cta-button { display: inline-block; background: ${config.color}; color: white; padding: 12px 24px; border-radius: 6px; text-decoration: none; font-weight: 600; margin: 16px 0; }
    .breakdown { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; margin: 16px 0; }
    .breakdown-item { background: #f9fafb; padding: 12px; border-radius: 6px; }
    .breakdown-label { font-size: 12px; color: #6b7280; }
    .breakdown-value { font-size: 18px; font-weight: bold; color: #1f2937; }
    .footer { color: #6b7280; font-size: 12px; padding: 16px; text-align: center; border-top: 1px solid #e5e7eb; margin-top: 24px; }
    .warning { background: #fef3c7; padding: 12px; border-left: 4px solid ${config.color}; border-radius: 4px; margin: 16px 0; }
  </style>
</head>
<body>
  <div class="container">
    <div class="header">
      <h1 style="margin: 0; font-size: 24px;">${config.title}</h1>
      <p style="margin: 8px 0 0 0; font-size: 14px; opacity: 0.9;">Plan: ${tenant.plan || 'Standard'}</p>
    </div>

    <div class="content">
      <p>Hi ${tenant.name || 'there'},</p>

      <p>Your ErpJoy account has reached <strong>${usage.percent_used}%</strong> of your monthly transaction limit.</p>

      <div style="text-align: center; margin: 24px 0;">
        <div class="metric">
          <span class="metric-label">Used</span>
          <span class="metric-value">${usage.used.toLocaleString()}</span>
        </div>
        <div class="metric">
          <span class="metric-label">Limit</span>
          <span class="metric-value">${usage.limit.toLocaleString()}</span>
        </div>
        <div class="metric">
          <span class="metric-label">Remaining</span>
          <span class="metric-value" style="color: ${remaining < 0 ? '#DC2626' : '#059669'};">
            ${remaining > 0 ? remaining.toLocaleString() : 'Over'}
          </span>
        </div>
      </div>

      <div class="breakdown">
        <div class="breakdown-item">
          <span class="breakdown-label">Invoices</span>
          <span class="breakdown-value">${usage.breakdown?.invoices || 0}</span>
        </div>
        <div class="breakdown-item">
          <span class="breakdown-label">POS Transactions</span>
          <span class="breakdown-value">${usage.breakdown?.pos || 0}</span>
        </div>
        <div class="breakdown-item">
          <span class="breakdown-label">Payroll Runs</span>
          <span class="breakdown-value">${usage.breakdown?.payroll || 0}</span>
        </div>
        <div class="breakdown-item">
          <span class="breakdown-label">Inventory Receipts</span>
          <span class="breakdown-value">${usage.breakdown?.receipts || 0}</span>
        </div>
      </div>

      ${config.urgency === 'critical' ? `
        <div class="warning">
          <strong>⚠️ Important:</strong> ${alertLevel === 110
            ? 'Your service is now in read-only mode. You must upgrade to continue using transaction-based features.'
            : 'If you exceed 100% of your limit, your service will become read-only. Upgrade now to avoid disruption.'}
        </div>
      ` : ''}

      <div style="text-align: center;">
        <a href="https://app.erpjoy.com/dashboard/billing/plans?targetPlan=pro" class="cta-button">
          Upgrade to Pro (500,000/month)
        </a>
      </div>

      <p style="color: #6b7280; font-size: 14px; margin-top: 24px;">
        <strong>Your current plan:</strong> ${usage.limit ? usage.limit.toLocaleString() + ' transactions/month' : 'Unlimited'}
      </p>
      <p style="color: #6b7280; font-size: 14px;">
        <strong>Pro plan includes:</strong> 500,000 transactions/month, priority support, advanced analytics
      </p>

      <div class="footer">
        <p>
          <a href="https://app.erpjoy.com/dashboard/analytics/transactions" style="color: #3B82F6;">View detailed transaction analytics</a>
        </p>
        <p>
          Questions? <a href="mailto:support@erpjoy.com" style="color: #3B82F6;">Contact support</a>
        </p>
        <p>&copy; 2024 ErpJoy. All rights reserved.</p>
      </div>
    </div>
  </div>
</body>
</html>
    `,
  };
}

/**
 * Send transaction cap alert email
 */
async function sendTransactionAlert(email, tenant, usage, alertLevel) {
  try {
    const template = getEmailTemplate(tenant, usage, alertLevel);

    await transporter.sendMail({
      from: process.env.SMTP_FROM || 'noreply@erpjoy.com',
      to: email,
      subject: template.subject,
      html: template.html,
    });

    console.log(`Transaction alert sent to ${email} (${alertLevel}%)`);
    return true;
  } catch (error) {
    console.error('Error sending transaction alert:', error);
    return false;
  }
}

/**
 * Batch send alerts to all tenants that need them
 * Run this via scheduler (e.g., once every hour)
 */
async function sendPendingTransactionAlerts() {
  try {
    // Get all tenants that have alerts pending
    const { data: alerts, error } = await supabase.rpc('sysadmin.get_transaction_cap_alerts');

    if (error) throw error;

    if (!alerts || alerts.length === 0) {
      console.log('No pending transaction alerts');
      return;
    }

    console.log(`Processing ${alerts.length} transaction alerts`);

    for (const alert of alerts) {
      // Get user email (admin of the company)
      const { data: members } = await supabase
        .from('public.tenant_members')
        .select('profiles:profile_id(email)')
        .eq('tenant_id', alert.tenant_id)
        .eq('role', 'admin')
        .limit(1);

      if (!members || members.length === 0) {
        console.warn(`No admin found for tenant ${alert.tenant_id}`);
        continue;
      }

      const adminEmail = members[0].profiles?.email;
      if (!adminEmail) continue;

      // Get full usage data
      const { data: usage } = await supabase.rpc('public.get_transaction_status', {
        p_tenant_id: alert.tenant_id,
      });

      if (usage) {
        const thresholdLevel =
          usage.percent_used >= 110 ? 110 :
          usage.percent_used >= 95 ? 95 :
          usage.percent_used >= 85 ? 85 :
          70;

        await sendTransactionAlert(adminEmail, alert, usage, thresholdLevel);
      }
    }
  } catch (error) {
    console.error('Error in sendPendingTransactionAlerts:', error);
  }
}

/**
 * Schedule check (call this from a cron job or scheduler)
 */
async function checkAndAlertTransactionCaps() {
  await sendPendingTransactionAlerts();
}

module.exports = {
  sendTransactionAlert,
  sendPendingTransactionAlerts,
  checkAndAlertTransactionCaps,
  getEmailTemplate,
};
