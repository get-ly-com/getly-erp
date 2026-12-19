/**
 * Transaction Cap Alert Analytics
 * Tracks: cap_alert_shown, cap_upgrade_clicked
 * Expected conversion: 8-12% of active free users
 */

const { createClient } = require('@supabase/supabase-js');

/**
 * Track analytics event
 */
async function trackTransactionEvent(supabaseClient, tenantId, eventName, metadata = {}) {
  try {
    const event = {
      tenant_id: tenantId,
      event_name: eventName,
      event_category: 'transaction_metering',
      metadata: JSON.stringify(metadata),
      created_at: new Date().toISOString(),
    };

    // Record to analytics table
    const { error } = await supabaseClient
      .from('analytics.events')
      .insert([event]);

    if (error) {
      console.error('Analytics tracking error:', error);
      return false;
    }

    return true;
  } catch (error) {
    console.error('Error tracking event:', error);
    return false;
  }
}

/**
 * Track: User shown transaction cap alert
 */
async function trackCapAlertShown(supabaseClient, tenantId, percent_used, limit, alert_level) {
  return trackTransactionEvent(supabaseClient, tenantId, 'cap_alert_shown', {
    percent_used,
    limit,
    alert_level, // 'info', 'warning', 'urgent', 'critical'
    timestamp: new Date().toISOString(),
  });
}

/**
 * Track: User clicked upgrade button from alert
 */
async function trackCapUpgradeClicked(supabaseClient, tenantId, source, target_plan = 'pro') {
  return trackTransactionEvent(supabaseClient, tenantId, 'cap_upgrade_clicked', {
    source, // 'transaction_alert', 'dashboard', 'email', etc.
    target_plan,
    timestamp: new Date().toISOString(),
  });
}

/**
 * Track: User completed upgrade from transaction cap
 */
async function trackCapUpgradeCompleted(supabaseClient, tenantId, previous_plan, new_plan) {
  return trackTransactionEvent(supabaseClient, tenantId, 'cap_upgrade_completed', {
    previous_plan,
    new_plan,
    timestamp: new Date().toISOString(),
  });
}

/**
 * Get analytics: Transaction cap alert metrics
 */
async function getCapAlertMetrics(supabaseClient, startDate, endDate) {
  try {
    const { data, error } = await supabaseClient
      .from('analytics.events')
      .select('event_name, tenant_id')
      .eq('event_category', 'transaction_metering')
      .gte('created_at', startDate)
      .lte('created_at', endDate);

    if (error) throw error;

    if (!data || data.length === 0) {
      return {
        cap_alert_shown: 0,
        cap_upgrade_clicked: 0,
        cap_upgrade_completed: 0,
        conversion_rate: 0,
      };
    }

    const alertShown = data.filter((e) => e.event_name === 'cap_alert_shown').length;
    const upgradeClicked = data.filter((e) => e.event_name === 'cap_upgrade_clicked').length;
    const upgradeCompleted = data.filter((e) => e.event_name === 'cap_upgrade_completed').length;

    return {
      cap_alert_shown: alertShown,
      cap_upgrade_clicked: upgradeClicked,
      cap_upgrade_completed: upgradeCompleted,
      conversion_rate: alertShown > 0 ? ((upgradeClicked / alertShown) * 100).toFixed(2) : 0,
    };
  } catch (error) {
    console.error('Error fetching cap alert metrics:', error);
    return null;
  }
}

module.exports = {
  trackTransactionEvent,
  trackCapAlertShown,
  trackCapUpgradeClicked,
  trackCapUpgradeCompleted,
  getCapAlertMetrics,
};
