/**
 * Transaction Metering Middleware
 * Tracks transactions across invoices, POS, payroll, and inventory receipts
 * Auto-blocks at 110% of plan limit; alerts at 70%, 85%, 95%
 */

const TRANSACTION_TYPES = {
  'POST:/api/invoices': 'invoice',
  'POST:/api/pos/checkout': 'pos',
  'POST:/api/payroll/run': 'payroll',
  'POST:/api/inventory/receipt': 'receipt',
};

const ALERT_THRESHOLDS = {
  70: 'You\'re using {used} of {limit} transactions this month. Upgrade to Pro (500k) for unlimited transactions.',
  85: 'You\'re at {used} transactions. Only {remaining} left. Upgrade now to continue.',
  95: 'URGENT: You have {remaining} transactions left. Service will be read-only after cap.',
};

/**
 * Middleware: Track transaction and check limits
 * @param {Object} supabaseClient - Authenticated Supabase client for the tenant
 * @param {string} tenantId - Tenant UUID
 * @returns {Function} Express middleware
 */
function createTransactionMeteringMiddleware(supabaseClient, tenantId) {
  return async (req, res, next) => {
    const key = `${req.method}:${req.path}`;
    const txType = TRANSACTION_TYPES[key];

    if (!txType) {
      return next();
    }

    try {
      // Track transaction and get usage status
      const { data, error } = await supabaseClient.rpc('increment_transaction_count', {
        p_tenant_id: tenantId,
        p_count: 1,
        p_tx_type: txType,
      });

      if (error) {
        console.error('Transaction metering error:', error);
        // Don't block on metering errors - fail open
        return next();
      }

      // Store metering info on request for response headers
      req.transaction_meter = data;

      // Hard block at 110%
      if (data.hard_blocked) {
        return res.status(429).json({
          error: 'transaction_limit_exceeded',
          message: 'Transaction limit exceeded. Upgrade to Pro to continue.',
          usage: {
            used: data.used,
            limit: data.limit,
            percent_used: data.percent_used,
          },
          upgrade_url: '/dashboard/billing/plans?targetPlan=pro',
        });
      }

      // Allow burst up to 110% but flag it
      next();
    } catch (error) {
      console.error('Transaction metering middleware error:', error);
      // Fail open on unexpected errors
      next();
    }
  };
}

/**
 * Middleware: Add transaction usage headers to response
 */
function transactionMeteringHeaders(req, res, next) {
  const originalSend = res.send;

  res.send = function (data) {
    if (req.transaction_meter) {
      res.set('X-Transactions-Used', req.transaction_meter.used.toString());
      res.set('X-Transactions-Limit', req.transaction_meter.limit?.toString() || 'unlimited');
      res.set('X-Transactions-Percent', req.transaction_meter.percent_used.toString());

      // Alert header when threshold crossed
      if (req.transaction_meter.alert_shown) {
        const percent = req.transaction_meter.percent_used;
        let threshold = 70;
        if (percent >= 95) threshold = 95;
        else if (percent >= 85) threshold = 85;

        const alert = ALERT_THRESHOLDS[threshold]
          .replace('{used}', req.transaction_meter.used)
          .replace('{limit}', req.transaction_meter.limit)
          .replace('{remaining}', req.transaction_meter.limit - req.transaction_meter.used);

        res.set('X-Transaction-Alert', alert);
        res.set('X-Transaction-Alert-Level', threshold.toString());
      }
    }

    return originalSend.call(this, data);
  };

  next();
}

/**
 * Quick check: Can this tenant proceed with a transaction?
 * @param {Object} supabaseClient - Authenticated Supabase client
 * @param {string} tenantId - Tenant UUID
 * @returns {Promise<boolean>} true if can proceed
 */
async function canProceedWithTransaction(supabaseClient, tenantId) {
  const { data, error } = await supabaseClient.rpc('get_transaction_status', {
    p_tenant_id: tenantId,
  });

  if (error) {
    console.error('Transaction status check error:', error);
    return true; // Fail open
  }

  return data.can_proceed;
}

/**
 * Get current transaction usage for display
 * @param {Object} supabaseClient - Authenticated Supabase client
 * @param {string} tenantId - Tenant UUID
 * @returns {Promise<Object>} Usage status
 */
async function getTransactionStatus(supabaseClient, tenantId) {
  const { data, error } = await supabaseClient.rpc('get_transaction_status', {
    p_tenant_id: tenantId,
  });

  if (error) {
    console.error('Transaction status error:', error);
    return null;
  }

  return data;
}

/**
 * Get transaction history for analytics
 * @param {Object} supabaseClient - Authenticated Supabase client
 * @param {string} tenantId - Tenant UUID
 * @returns {Promise<Array>} Last 3 months of usage
 */
async function getTransactionHistory(supabaseClient, tenantId) {
  const { data, error } = await supabaseClient.rpc('get_transaction_history', {
    p_tenant_id: tenantId,
  });

  if (error) {
    console.error('Transaction history error:', error);
    return [];
  }

  return data || [];
}

module.exports = {
  createTransactionMeteringMiddleware,
  transactionMeteringHeaders,
  canProceedWithTransaction,
  getTransactionStatus,
  getTransactionHistory,
  TRANSACTION_TYPES,
  ALERT_THRESHOLDS,
};
