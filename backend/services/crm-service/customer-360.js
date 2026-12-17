// Customer 360: a single read-only rollup for one CRM company, across every module that already
// links to it (CRM deals/quotes, accounting invoices/payments, shop orders, subscriptions, field
// service, projects, support tickets/chats, revenue contracts) plus a merged timeline.
//
// All of the actual cross-module work -- which modules the caller may see, "own records only"
// scoping, matching the company to accounting.customers / crm.contacts by customer_id or by email,
// and building the response -- happens inside the existing crm.customer_360(p_tenant, p_company)
// SECURITY DEFINER function (migration 1635, already live). This route is the only thing that was
// missing: nothing here calls a table directly, and nothing here duplicates the function's access
// checks.
//
// crm.customer_360 raises two kinds of error, both under Postgres code 42501 (insufficient_privilege):
//   - the literal message 'Not found' when the company id does not exist for this tenant, or the
//     caller's "own records only" scope excludes it
//   - a module-specific denial message from access.deny_message() when a feature gate blocks the
//     caller outright (this route only reaches that branch if the caller cannot see CRM at all;
//     per-section gates such as accounting/shop/etc. are reflected in the response's `can` object
//     instead of an error)
// Anything else is an unexpected error and is passed through as-is.
module.exports = function registerCustomer360(app, { sendError, UUID }) {
  const crm = (req) => req.db.schema('crm');

  const fromRpcError = (error) => {
    if (error?.code === '42501') {
      const status = error.message === 'Not found' ? 404 : 403;
      return Object.assign(new Error(error.message), { status });
    }
    return error;
  };

  // GET /crm/companies/:id/360 -> the full cross-module rollup for this company
  app.get('/crm/companies/:id/360', async (req, res) => {
    try {
      if (!UUID.test(req.params.id || '')) throw Object.assign(new Error('Choose a company'), { status: 400 });
      const { data, error } = await crm(req).rpc('customer_360', {
        p_tenant: req.tenantId,
        p_company: req.params.id,
      });
      if (error) throw fromRpcError(error);
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });
};
