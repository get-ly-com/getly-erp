/**
 * Transaction Cap Alerts - Cron Job
 * Runs hourly to check transaction usage and send alerts
 *
 * To set up:
 * 1. Add this to Railway cron: "0 * * * *" (every hour)
 * 2. Set environment variables from .env
 * 3. Call checkAndAlertTransactionCaps()
 */

const { sendPendingTransactionAlerts } = require('../integration-service/transaction-alerts-email');

/**
 * Cron handler
 */
async function handleTransactionAlertsCron(req, res) {
  try {
    console.log('[CRON] Starting transaction cap alerts check');
    const startTime = Date.now();

    await sendPendingTransactionAlerts();

    const duration = Date.now() - startTime;
    console.log(`[CRON] Transaction alerts completed in ${duration}ms`);

    res.json({
      success: true,
      message: 'Transaction alerts processed',
      duration_ms: duration,
    });
  } catch (error) {
    console.error('[CRON] Error in transaction alerts:', error);
    res.status(500).json({
      success: false,
      error: error.message,
    });
  }
}

module.exports = { handleTransactionAlertsCron };
