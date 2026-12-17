// Usage charges per period and mid-cycle proration previews. Pure calculations: nothing is written here.
// The caller saves results to billing.usage_period_charges and billing.plan_change_prorations (migration 6140).
const calc = require('./billing-usage-calc');

module.exports = function billingUsage(app, { sendError, UUID }) {
  const optionalSubscription = (value) => {
    if (value === undefined || value === null || value === '') return null;
    if (!UUID.test(value)) throw new calc.CalcError('Choose a valid subscription');
    return value;
  };

  // Charge for metered units: either raw records for a period, or a quantity already summed
  app.post('/billing-usage/charge', (req, res) => {
    try {
      const { subscription_id, records, period_start, period_end, quantity, flat_price, tiers, mode } = req.body || {};
      const subscription = optionalSubscription(subscription_id);
      const result = Array.isArray(records)
        ? calc.periodUsageCharge({ records, periodStart: period_start, periodEnd: period_end, flatPrice: flat_price, tiers, mode })
        : calc.usageCharge({ quantity, flatPrice: flat_price, tiers, mode });
      res.json({ subscription_id: subscription, ...result });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/billing-usage/validate-tiers', (req, res) => {
    try {
      const { tiers } = req.body || {};
      calc.validateTiers(tiers);
      res.json({ valid: true });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Credit for unused days on the old plan and charge for the same days on the new plan
  app.post('/billing-usage/prorate', (req, res) => {
    try {
      const { subscription_id, period_start, period_end, change_date, old_amount, new_amount } = req.body || {};
      const subscription = optionalSubscription(subscription_id);
      const result = calc.prorate({
        periodStart: period_start, periodEnd: period_end, changeDate: change_date, oldAmount: old_amount, newAmount: new_amount
      });
      res.json({ subscription_id: subscription, ...result });
    } catch (error) {
      sendError(res, error);
    }
  });
};
