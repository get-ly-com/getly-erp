// Live bank feeds (supabase-migration-106). Provider keys come only from this service's environment:
//   PLAID_CLIENT_ID, PLAID_SECRET, PLAID_ENV (sandbox | development | production, default sandbox)
//   GOCARDLESS_SECRET_ID / GOCARDLESS_SECRET_KEY and SALTEDGE_APP_ID / SALTEDGE_SECRET are only reported
//   as configured or not; their connect flows are not built yet.
// Access tokens are stored encrypted in Supabase Vault through accounting.store_feed_token and read back
// only by accounting.feed_sync_context (owners and admins). Every database call runs as the signed-in user.

const PLAID_HOSTS = {
  sandbox: 'https://sandbox.plaid.com',
  development: 'https://development.plaid.com',
  production: 'https://production.plaid.com'
};
const MAX_SYNC_PAGES = 20;

class FeedError extends Error {
  constructor(message, status = 400, code) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

const plaidConfigured = () => Boolean(process.env.PLAID_CLIENT_ID && process.env.PLAID_SECRET);
const plaidHost = () => PLAID_HOSTS[process.env.PLAID_ENV] || PLAID_HOSTS.sandbox;

async function plaid(path, body) {
  if (!plaidConfigured()) throw new FeedError('Plaid is not configured. Ask your admin to add Plaid keys.', 503, 'NOT_CONFIGURED');
  let response;
  try {
    response = await fetch(`${plaidHost()}${path}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ client_id: process.env.PLAID_CLIENT_ID, secret: process.env.PLAID_SECRET, ...body }),
      signal: AbortSignal.timeout(20000)
    });
  } catch (err) {
    throw new FeedError(err?.name === 'TimeoutError' ? 'Plaid took too long to answer' : 'Plaid could not be reached', 502);
  }
  const json = await response.json().catch(() => null);
  if (!response.ok) {
    throw new FeedError(json?.display_message || json?.error_message || 'Plaid refused the request', 502, json?.error_code);
  }
  return json;
}

module.exports = function bankFeeds(app, { ledger, sendError, UUID }) {
  const rpc = async (req, fn, params) => {
    const { data, error } = await ledger(req).rpc(fn, { p_tenant: req.tenantId, ...params });
    if (error) throw error;
    return data;
  };
  const id = (value, label) => {
    if (!UUID.test(value || '')) throw new FeedError(`Choose ${label}`);
    return value;
  };

  app.get('/bank-feeds/providers', (req, res) => {
    res.json({
      plaid: plaidConfigured(),
      plaid_env: process.env.PLAID_ENV || 'sandbox',
      gocardless_bank_data: Boolean(process.env.GOCARDLESS_SECRET_ID && process.env.GOCARDLESS_SECRET_KEY),
      saltedge: Boolean(process.env.SALTEDGE_APP_ID && process.env.SALTEDGE_SECRET),
      file: true
    });
  });

  // Step 1: a Link token for the Plaid Link screen
  app.post('/bank-feeds/plaid/link-token', async (req, res) => {
    try {
      const data = await plaid('/link/token/create', {
        user: { client_user_id: `${req.tenantId}` },
        client_name: 'Get-ly',
        products: ['transactions'],
        country_codes: String(process.env.PLAID_COUNTRY_CODES || 'US,GB,CA').split(',').map((c) => c.trim()).filter(Boolean),
        language: 'en'
      });
      res.json({ link_token: data.link_token, expiration: data.expiration });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Step 2: swap the public token for an access token, keep it in Vault
  app.post('/bank-feeds/plaid/exchange', async (req, res) => {
    try {
      const account = id(req.body?.account_id, 'the bank account in your books');
      const publicToken = String(req.body?.public_token || '');
      if (!publicToken) throw new FeedError('The bank connection did not finish');
      const exchange = await plaid('/item/public_token/exchange', { public_token: publicToken });
      const accounts = await plaid('/accounts/get', { access_token: exchange.access_token });
      const chosen = (accounts.accounts || []).find((a) => a.account_id === req.body?.external_account_id) || (accounts.accounts || [])[0];
      const connection = await rpc(req, 'save_feed_connection', {
        p_account: account, p_provider: 'plaid',
        p_institution: String(req.body?.institution_name || '').slice(0, 120) || null,
        p_item: exchange.item_id || null, p_external_account: chosen?.account_id || null, p_mask: chosen?.mask || null
      });
      await rpc(req, 'store_feed_token', { p_connection: connection, p_token: exchange.access_token });
      res.status(201).json({ connection_id: connection, account_name: chosen?.name || null });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Step 3: /transactions/sync from the stored cursor
  app.post('/bank-feeds/:id/sync', async (req, res) => {
    const connection = req.params.id;
    try {
      const ctx = await rpc(req, 'feed_sync_context', { p_connection: connection });
      if (ctx.provider !== 'plaid') throw new FeedError('Only Plaid feeds sync here. Import a file for this account.');
      let cursor = ctx.cursor || undefined;
      const lines = [];
      let removed = 0;
      for (let page = 0, more = true; more && page < MAX_SYNC_PAGES; page++) {
        const data = await plaid('/transactions/sync', { access_token: ctx.access_token, cursor, count: 500 });
        for (const t of [...(data.added || []), ...(data.modified || [])]) {
          if (t.pending) continue;
          if (ctx.external_account_id && t.account_id !== ctx.external_account_id) continue;
          // Plaid: positive is money out
          const amount = -Number(t.amount);
          if (!t.transaction_id || !Number.isFinite(amount) || amount === 0) continue;
          lines.push({
            provider_txn_id: t.transaction_id,
            date: String(t.date || t.authorized_date || '').slice(0, 10),
            amount: Math.round(amount * 100) / 100,
            description: String(t.name || t.merchant_name || 'Bank transaction').slice(0, 500),
            counterparty: t.merchant_name || t.counterparties?.[0]?.name || null,
            reference: t.payment_meta?.reference_number || null,
            currency: t.iso_currency_code || null
          });
        }
        removed += (data.removed || []).length;
        cursor = data.next_cursor;
        more = Boolean(data.has_more);
      }
      const result = lines.length
        ? await rpc(req, 'ingest_feed_transactions', { p_account: ctx.account_id, p_connection: connection, p_source: 'plaid', p_lines: lines })
        : { added: 0, skipped: 0, auto_posted: 0 };
      await rpc(req, 'finish_feed_sync', {
        p_connection: connection, p_cursor: cursor || null,
        p_result: { received: lines.length, removed, ...result }, p_error: null, p_reconnect: false
      });
      res.json({ received: lines.length, removed, ...result });
    } catch (error) {
      if (error instanceof FeedError && error.code !== 'NOT_CONFIGURED') {
        const reconnect = error.code === 'ITEM_LOGIN_REQUIRED';
        await rpc(req, 'finish_feed_sync', {
          p_connection: connection, p_cursor: null, p_result: null, p_error: error.message, p_reconnect: reconnect
        }).catch(() => null);
      }
      sendError(res, error);
    }
  });
};
