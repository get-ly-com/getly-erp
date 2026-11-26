# Get-ly launch checklist: test keys to live keys

Do these in order. Nothing here should be done before the founder says "go live".

## 1. Stripe (Get-ly billing its own customers)
- [ ] Activate the Stripe account for live payments (business details, bank account). Founder only.
- [ ] Create a live restricted key with: customers, invoices, invoiceitems, setup_intents, billing portal (write).
- [ ] Railway integration-service: replace STRIPE_SECRET_KEY (rk_test_) with the live key.
- [ ] Create a live webhook to https://api.get-ly.com/api/api-billing/webhook with events
      checkout.session.completed, customer.updated, invoice.paid, invoice.payment_failed.
      Put its signing secret in STRIPE_API_WEBHOOK_SECRET.
- [ ] Redeploy integration-service (`railway up ... --service integration-service`).
- [ ] Billing portal: configure the live portal (payment method update on).
- [ ] Test with a real card on a Get-ly-owned test company, then refund.
- [ ] `integrations.api_billing_config`: billing_live is already true (since 2026-11-20, test mode).
      Decide whether to reset live_since to the live-key date so test-period usage is never billed:
      `UPDATE integrations.api_billing_config SET live_since = current_date;`

## 2. In-app card payments (tenants' customers paying invoices)
- [ ] accounting-service: set STRIPE_SECRET_KEY and STRIPE_WEBHOOK_SECRET (test first, then live).
- [ ] Pay a test invoice through /pay/<token>; confirm accounting.pay_checkout_paid records it.

## 3. Twilio / SMS and other REST providers
- [ ] Swap every sandbox credential for live ones on the service that uses it.
- [ ] Send one real message to a founder number.

## 4. AI (Anthropic)
- [ ] Raise the Anthropic console usage limit (it ran out 2026-11-19; resets 2026-12-01).
- [ ] Set a spend alert in the console.

## 5. Data and safety
- [ ] Confirm daily backups are on in Supabase; do one restore test into a branch.
- [ ] Run Supabase advisors: zero ERROR-level security findings.
- [ ] `npm run role-tests`: all pass.
- [ ] Vercel and Railway runtime errors: none recurring for 48 hours.

## 6. Go
- [ ] Remove "beta" wording where it no longer applies; pricing stays custom-quote.
- [ ] Announce.
