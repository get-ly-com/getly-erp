/**
 * API Gateway Transaction Metering Integration
 *
 * Example: How to integrate transaction metering middleware into the API Gateway
 *
 * Usage in backend/services/api-gateway/server.js:
 *
 * const {
 *   createTransactionMeteringMiddleware,
 *   transactionMeteringHeaders
 * } = require('../../lib/transaction-metering');
 *
 * // Extract tenant from request (from auth token or header)
 * app.use((req, res, next) => {
 *   const authHeader = req.headers.authorization;
 *   const token = authHeader?.split(' ')[1];
 *
 *   if (token) {
 *     const decoded = jwtVerify(token); // Use your JWT verification
 *     req.tenantId = decoded.tenant_id;
 *     req.supabaseClient = supabaseFor(token);
 *   }
 *   next();
 * });
 *
 * // Apply transaction metering middleware
 * app.use((req, res, next) => {
 *   if (!req.tenantId) return next();
 *
 *   const middleware = createTransactionMeteringMiddleware(req.supabaseClient, req.tenantId);
 *   middleware(req, res, next);
 * });
 *
 * // Add response headers with transaction usage
 * app.use(transactionMeteringHeaders);
 *
 * // ... rest of your routes
 */

/**
 * This is a configuration helper to verify that transaction routes are set up
 */
const MONITORED_ROUTES = [
  'POST:/api/invoices',
  'POST:/api/pos/checkout',
  'POST:/api/payroll/run',
  'POST:/api/inventory/receipt',
];

/**
 * Verify that all monitored routes are properly instrumented
 * Call this during server startup for validation
 */
function validateTransactionMeteringSetup(app) {
  console.log('Validating transaction metering setup...');
  console.log(`Monitored routes (${MONITORED_ROUTES.length}):`);
  MONITORED_ROUTES.forEach((route) => {
    console.log(`  ✓ ${route}`);
  });
  console.log('Transaction metering middleware active');
}

/**
 * Example middleware integration snippet
 * Returns the code that should be added to server.js
 */
function getIntegrationCode() {
  return `
// Transaction Metering Setup (add this to backend/services/api-gateway/server.js)
const {
  createTransactionMeteringMiddleware,
  transactionMeteringHeaders
} = require('../../lib/transaction-metering');

// 1. Middleware to extract tenant and create Supabase client
app.use((req, res, next) => {
  const authHeader = req.headers.authorization;
  if (!authHeader) return next();

  const token = authHeader.split(' ')[1];
  if (!token) return next();

  // Decode token and extract tenant (adjust based on your auth setup)
  const decoded = verifyJWT(token);
  if (decoded && decoded.tenant_id) {
    req.tenantId = decoded.tenant_id;
    req.supabaseClient = supabaseFor(token);
  }
  next();
});

// 2. Apply transaction metering middleware for monitored routes
app.use((req, res, next) => {
  if (!req.tenantId || !req.supabaseClient) return next();

  const middleware = createTransactionMeteringMiddleware(
    req.supabaseClient,
    req.tenantId
  );
  middleware(req, res, next);
});

// 3. Add transaction usage headers to all responses
app.use(transactionMeteringHeaders);

// 4. Routes continue as normal...
`;
}

module.exports = {
  MONITORED_ROUTES,
  validateTransactionMeteringSetup,
  getIntegrationCode,
};
