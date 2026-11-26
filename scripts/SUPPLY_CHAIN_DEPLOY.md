# Supply Chain OS - Phased Deployment Guide

**Timeline:** 9 phases, ~3 weeks to production  
**Team:** 1 DevOps + 1 QA + 1 Founder approval  
**Risk Level:** Medium (network data, 189 countries)

---

## Pre-Flight Checks (Phase 0)

### Database Health

```bash
# Check Supabase connection
curl -H "Authorization: Bearer $SUPABASE_SERVICE_KEY" \
  https://$SUPABASE_URL/rest/v1/healthcheck

# Verify schemas exist
psql $DATABASE_URL -c "SELECT schema_name FROM information_schema.schemata;"

# Backup current state
pg_dump $DATABASE_URL > backup_pre_supply_chain_os.sql
```

### Environment Validation

```bash
# Check required env vars
echo "SUPABASE_URL: $SUPABASE_URL"
echo "SUPABASE_SERVICE_KEY: ${SUPABASE_SERVICE_KEY:0:20}..."
echo "STRIPE_SECRET_KEY: ${STRIPE_SECRET_KEY:0:20}..."
echo "VERCEL_TOKEN: ${VERCEL_TOKEN:0:20}..."

# Verify Railway connection
railway status
```

### Team Readiness

- [ ] DevOps: Access to Supabase, Railway, Vercel confirmed
- [ ] QA: Test environment ready
- [ ] Founder: Review & approval obtained
- [ ] On-call engineer: Available for 48h post-deployment

---

## Phase 1: Deploy Layer 1 Core Schema (Migrations 1610-1615)

**Duration:** 2 hours  
**Risk:** Low (new schema, isolated)

### Step 1.1: Apply Core Migrations

```bash
cd D:\multi-saas-production

# Apply migrations in sequence
npx supabase migration up 1610  # supply_mesh_core.sql
npx supabase migration up 1611  # supply_mesh_tables.sql
npx supabase migration up 1612  # supply_mesh_indexes.sql
npx supabase migration up 1613  # supply_mesh_constraints.sql
npx supabase migration up 1614  # supply_mesh_seed_structure.sql
npx supabase migration up 1615  # supply_mesh_access_control.sql

# Verify migrations
psql $DATABASE_URL -c "SELECT version, name, success FROM schema_migrations WHERE version >= 1610;"
```

### Step 1.2: Validate Schema

```sql
-- From psql
\d supply_mesh.suppliers
\d supply_mesh.auctions
\d supply_mesh.bids
\d supply_mesh.routing

-- Check row counts (should be 0 initially)
SELECT COUNT(*) FROM supply_mesh.suppliers;
SELECT COUNT(*) FROM supply_mesh.auctions;
```

### Step 1.3: Health Check

```bash
# Log check
tail -f /var/log/postgresql/postgresql.log | grep "ERROR\|WARN"

# Performance check (should be <100ms)
psql $DATABASE_URL -c "EXPLAIN ANALYZE SELECT * FROM supply_mesh.suppliers LIMIT 10;"
```

---

## Phase 2: Deploy Layer 1 RPC Functions (Migrations 1616-1620)

**Duration:** 1 hour  
**Risk:** Low (functions isolated, no data changes)

### Step 2.1: Deploy RPC Functions

```bash
npx supabase migration up 1616  # supply_mesh_rpcs.sql
npx supabase migration up 1617  # supply_mesh_auction_logic.sql
npx supabase migration up 1618  # supply_mesh_scoring.sql
npx supabase migration up 1619  # supply_mesh_aggregation.sql
npx supabase migration up 1620  # supply_mesh_views.sql

# Verify RPC functions exist
psql $DATABASE_URL -c "SELECT proname FROM pg_proc WHERE pronamespace = 'supply_mesh'::regnamespace;"
```

### Step 2.2: Test RPC Functions

```sql
-- Test supplier auction creation
SELECT supply_mesh.start_auction('po-001', 'Widget', 1000, 5000, NOW() + INTERVAL '7 days');

-- Test supplier ranking
SELECT * FROM supply_mesh.get_supplier_rank('po-001');

-- Test demand aggregation
SELECT * FROM supply_mesh.demand_aggregation('WIDGET-001');
```

---

## Phase 3: Deploy Layer 2 Disruption Engine (Migrations 1621-1630)

**Duration:** 2 hours  
**Risk:** Low-Medium (new schema, integrated with Layer 1)

### Step 3.1: Deploy Disruption Schema

```bash
npx supabase migration up 1621  # disruption_core.sql
npx supabase migration up 1622  # disruption_geopolitical.sql
npx supabase migration up 1623  # disruption_weather.sql
npx supabase migration up 1624  # disruption_demand_forecast.sql
npx supabase migration up 1625  # disruption_rpcs.sql
npx supabase migration up 1626  # disruption_integration_mesh.sql
```

### Step 3.2: Validate Integration

```sql
-- Check Layer 1 → Layer 2 integration
SELECT COUNT(*) FROM disruption.geopolitical_risk_index;
SELECT COUNT(*) FROM disruption.weather_zones;
SELECT COUNT(*) FROM disruption.demand_forecasts;

-- Test disruption detection
SELECT disruption.predict_supply_break('supplier-001', 60);
SELECT disruption.geopolitical_risk_score('CN');
```

---

## Phase 4: Deploy Layer 3 Capital (Migrations 1631-1640)

**Duration:** 1.5 hours  
**Risk:** Medium (financial data, Stripe integration)

### Step 4.1: Deploy Capital Schema

```bash
npx supabase migration up 1631  # capital_core_tables.sql
npx supabase migration up 1632  # capital_financing_offers.sql
npx supabase migration up 1633  # capital_payment_terms.sql
npx supabase migration up 1634  # capital_risk_model.sql
npx supabase migration up 1635  # capital_rpcs.sql
npx supabase migration up 1636  # capital_webhook_handlers.sql  # Stripe integration
```

### Step 4.2: Test Financing Logic

```sql
-- Test payment term suggestion
SELECT * FROM capital.suggest_payment_terms('company-001', 100000);

-- Test financing offer creation
SELECT * FROM capital.apply_financing('company-001', 'po-123', 50000);

-- Test working capital limits
SELECT * FROM capital.get_working_capital_limit('company-001');
```

### Step 4.3: Verify Stripe Webhook

```bash
# Test webhook delivery
curl -X POST https://api.get-ly.com/api/webhooks/stripe \
  -H "stripe-signature: test_signature" \
  -d '{"type":"charge.succeeded","data":{"object":{"amount":5000}}}'

# Check webhook logs
tail -100 /var/log/webhooks/stripe.log
```

---

## Phase 5: Deploy Layer 4 Industry DNA (Migrations 1641-1650)

**Duration:** 2 hours  
**Risk:** Low-Medium (large data, 189 countries)

### Step 5.1: Deploy Industry Schema

```bash
npx supabase migration up 1641  # industry_templates.sql
npx supabase migration up 1642  # industry_compliance_rules.sql
npx supabase migration up 1643  # industry_supplier_requirements.sql
npx supabase migration up 1644  # industry_traceability.sql
npx supabase migration up 1645  # industry_sustainability.sql
npx supabase migration up 1646  # industry_rpcs.sql
```

### Step 5.2: Verify Industry Data

```sql
-- Check 1,350 trades loaded
SELECT COUNT(*) FROM industry.supply_chain_templates;

-- Check 189 countries
SELECT COUNT(DISTINCT country_code) FROM industry.compliance_rules;

-- Test template retrieval
SELECT * FROM industry.get_supply_chain_template('Pharmaceuticals', 'US');
```

---

## Phase 6: Seed Data Loading (Phase Scripts)

**Duration:** 4 hours  
**Risk:** Medium (data-heavy, can be rolled back)

### Step 6.1: Load Layer 1 Seed

```bash
cd D:\multi-saas-production

export SUPABASE_URL=$SUPABASE_URL
export SUPABASE_SERVICE_KEY=$SUPABASE_SERVICE_KEY

node scripts/seed_supply_chain_phase1.mjs  # 1,000 suppliers + 100 companies + 10K POs
# Monitor: watch for errors, should complete in <10 min
```

### Step 6.2: Load Layer 2 Seed

```bash
node scripts/seed_supply_chain_phase2.mjs  # Geopolitical + Weather + Demand forecasts
# Monitor: should complete in <15 min
```

### Step 6.3: Load Layer 3 Seed

```bash
node scripts/seed_supply_chain_phase3.mjs  # Financing + Payment terms + Capital limits
# Monitor: should complete in <8 min
```

### Step 6.4: Load Layer 4 Seed

```bash
node scripts/seed_supply_chain_phase4.mjs  # Industry templates + Compliance + Supplier reqs
# Monitor: should complete in <20 min (largest dataset)
```

### Step 6.5: Verify All Seed Data

```sql
-- Layer 1
SELECT COUNT(*) as suppliers FROM supply_mesh.suppliers;  -- expect 1,000
SELECT COUNT(*) as pos FROM supply_mesh.po_templates;      -- expect 10,000

-- Layer 2
SELECT COUNT(DISTINCT country_code) as countries FROM disruption.geopolitical_risk_index;  -- expect 189
SELECT COUNT(DISTINCT month) as months FROM disruption.weather_zones;  -- expect 12

-- Layer 3
SELECT COUNT(*) as financing_offers FROM capital.financing_offers;  -- expect 100
SELECT COUNT(*) as payment_terms FROM capital.payment_terms;        -- expect 100

-- Layer 4
SELECT COUNT(*) as trades FROM industry.supply_chain_templates;  -- expect 1,350
SELECT COUNT(*) as rules FROM industry.compliance_rules;         -- expect 50K+
```

---

## Phase 7: Frontend Deployment

**Duration:** 1 hour  
**Risk:** Low (frontend only, canary deploy)

### Step 7.1: Build Frontend

```bash
cd D:\multi-saas-production\frontend

npm run build

# Check build size
ls -lh .next/
```

### Step 7.2: Deploy to Vercel

```bash
vercel deploy --prod

# Wait for deployment to complete
vercel status

# Check preview URL
echo "Frontend deployed to: https://app.get-ly.com"
```

### Step 7.3: Smoke Tests

```bash
# Test supply chain mesh page loads
curl -s https://app.get-ly.com/dashboard/supply-chain/mesh | grep "Supply Mesh" && echo "✓ Mesh page OK"

# Test all 4 layer pages
curl -s https://app.get-ly.com/dashboard/supply-chain/forecast | grep "Forecast" && echo "✓ Forecast OK"
curl -s https://app.get-ly.com/dashboard/supply-chain/financing | grep "Financing" && echo "✓ Financing OK"
curl -s https://app.get-ly.com/dashboard/supply-chain/compliance | grep "Compliance" && echo "✓ Compliance OK"
```

---

## Phase 8: Integration Smoke Tests

**Duration:** 2 hours  
**Risk:** Medium (end-to-end, may expose integration issues)

### Step 8.1: Layer 1→2 Integration

```sql
-- Create test order
INSERT INTO supply_mesh.auctions (po_number, quantity, budget, deadline)
VALUES ('TEST-001', 1000, 10000, NOW() + INTERVAL '7 days');

-- Check disruption automatically applied
SELECT COUNT(*) FROM supply_mesh.routing WHERE po_number = 'TEST-001' AND reroute_reason IS NOT NULL;
```

### Step 8.2: Layer 1→3 Integration

```sql
-- Create test order with financing
CALL capital.apply_financing('test-company', 'TEST-001', 5000);

-- Verify financing offer created
SELECT COUNT(*) FROM capital.financing_offers WHERE order_id = 'TEST-001';
```

### Step 8.3: Full Stack Test

```bash
# From frontend, test end-to-end flow:
# 1. Create PO
# 2. View real-time auctions
# 3. AI recommendation appears
# 4. Override & select supplier
# 5. Financing offer auto-appears
# 6. Industry template loads
# 7. Compliance docs ready
```

---

## Phase 9: Monitoring & Production Handoff (24-48h)

**Duration:** Ongoing  
**Risk:** Low (monitoring only)

### Step 9.1: Enable Monitoring

```bash
# Start Supply Chain OS metrics collection
node scripts/supply-chain-monitoring.ts

# Monitor key metrics:
# - Auctions/day
# - Avg cost savings %
# - Disruptions caught early
# - Financing approval rate
# - Compliance docs generated
```

### Step 9.2: Set Up Alerts

```bash
# Create PagerDuty alerts
# - Supply mesh auction failures
# - Supplier bid timeout
# - Financing webhook failures
# - Compliance rule violations
# - Disruption predictions > 70% confidence
```

### Step 9.3: Post-Deployment Review

- [ ] All 4 layers operational
- [ ] 1,000+ suppliers active
- [ ] 189 countries validated
- [ ] 1,350 trades templates loaded
- [ ] Zero compliance errors in first 100 orders
- [ ] Financing requests flowing
- [ ] Monitoring alerts firing correctly
- [ ] Team trained on god-mode overrides

### Step 9.4: Gradual Rollout to Customers

```
Day 1:  Internal testing (Getly employees)
Day 2:  Alpha customers (10 companies)
Day 3:  Beta customers (100 companies)
Day 7:  General availability (all customers)
```

---

## Rollback Plan

If critical issues arise:

### Immediate Rollback (< 5 min)

```bash
# Frontend: Revert to previous build
vercel rollback prod

# Database: Restore from backup
psql $DATABASE_URL < backup_pre_supply_chain_os.sql

# Verify rollback
psql $DATABASE_URL -c "SELECT version FROM schema_migrations ORDER BY version DESC LIMIT 5;"
```

### Partial Rollback

```bash
# If only Layer 3 (Capital) has issues:
npx supabase migration down 1635  # Removes capital RPCs
npx supabase migration down 1634  # Removes capital tables
# Layers 1,2,4 continue operating
```

---

## Support Contacts

- **On-Call:** Usman (digitalmarketers2004@gmail.com)
- **Slack:** #supply-chain-os-deploy
- **Escalation:** Founder review required for god-mode overrides

---

## Success Metrics (Target)

After 1 week in production:

✓ 50+ orders placed through Supply Mesh  
✓ 1,000+ real-time auctions completed  
✓ 25% avg cost savings realized  
✓ 2-3 disruptions detected & rerouted  
✓ $500K working capital freed via financing  
✓ Zero compliance violations  
✓ 99.9% uptime

---

**Current Status:** Ready for Phase 0 Pre-Flight (awaiting founder approval)
