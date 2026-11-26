# Phase 4: Predictive Supply Chain Intelligence Architecture

## Overview
Phase 4 implements an AI-powered early warning system for supply chain disruption detection. It scans for 8 types of risks across 189 countries and 1,350 industries, generating 30/60/90-day predictive warnings.

## Core Components

### 1. Risk Detection Engine (6 Risk Domains)

#### Domain 1: Supplier Financial Health
- **Table**: `supply_chain_supplier_health_metrics`
- **Metrics Tracked**:
  - Financial: debt_to_equity, current_ratio, revenue_growth, profit_margin
  - Operational: on_time_delivery, defect_rate
  - Regulatory: compliance_score
  - Environmental: environmental_score
  - Risk Scores: bankruptcy_risk, regulatory_risk, environmental_risk
- **RPC**: `scan_supplier_bankruptcy_risk()` - Returns risk_score, signals
- **Algorithm**: Weighted composite (financial 30% + operational 30% + regulatory 20% + environmental 10% + risk 10%)

#### Domain 2: Price Market Volatility
- **Table**: `supply_chain_market_price_forecasts`
- **Data Points**:
  - Current price, 30/60/90-day forecasts
  - Volatility metrics (7d/30d/90d std dev)
  - Demand/supply indicators
  - External factors (tariffs, weather, geopolitical)
- **RPC**: `detect_price_spikes()` - Flags when change > threshold (default 15%)
- **Confidence**: ML-based with historical data points

#### Domain 3: Tariff & Trade Risk
- **Table**: `supply_chain_geopolitical_risk_index`
- **Coverage**: 189 countries, 1,350 industries
- **Data**:
  - Tariff_changes: JSON with rates by origin country
  - Trade_restrictions: Embargoes, sanctions
  - Risk_category: political, security, trade, sanctions, conflict, environmental, regulatory
- **RPC**: `analyze_tariff_changes()` - Cross-references origin nodes with country risks
- **Impact**: Estimated percentage increase in costs

#### Domain 4: Port & Logistics Congestion
- **Table**: `supply_chain_port_congestion_index`
- **Global Ports**: 50+ major ports tracked
- **Metrics**:
  - Congestion_level: low/moderate/high/severe
  - Expected_wait_days: Vessel delay forecast
  - Container_dwell_time: Avg time in port (hours)
  - Trend: improving/stable/worsening
- **RPC**: `monitor_port_congestion()` - Flags delays > 7 days (threshold: 60d lookahead)

#### Domain 5: Currency Volatility
- **Table**: `supply_chain_currency_volatility_index`
- **Pairs Tracked**: 50+ major trading pairs (USD/CNY, USD/EUR, etc.)
- **Metrics**:
  - Volatility 7d/30d/90d: Standard deviation
  - Current_rate, previous_rate
  - Trend: appreciating/stable/depreciating
  - Change_percent: Movement since last measurement
- **RPC**: `assess_currency_volatility()` - Flags when volatility_30d > 0.1 (10%)

#### Domain 6: Geopolitical Risk
- **Table**: `supply_chain_geopolitical_risk_index`
- **Risk Categories**: political, security, trade, sanctions, conflict, environmental, regulatory
- **Scoring**: 0-100 (analyst-assessed)
- **RPC**: `evaluate_geopolitical_risk()` - Checks supplier countries for active risks
- **Confidence**: 0.75 (analyst-sourced, not model-based)

### 2. Supplier Health Scoring

**Function**: `calculate_supplier_health_score(node_id)`

Returns 0-100 health score using:
```
Score = (
  financial_health × 0.30 +
  operational_health × 0.30 +
  regulatory_compliance × 0.20 +
  environmental × 0.10 +
  (100 - bankruptcy_risk) × 0.10
)
```

**Trend Tracking**:
- score_change_7d: Movement in last week
- score_change_30d: Movement in last month
- health_trend: improving/stable/declining (auto-calculated from change)

### 3. Predictive Forecasting

**Function**: `forecast_market_prices(network_id, product_category)`

Returns:
- current_price, forecast_30d_price, forecast_60d_price, forecast_90d_price
- predicted_change_30d, predicted_change_60d, predicted_change_90d (%)
- confidence_score (0-1 scale)
- risk_factors array (tariff impact, demand trend, volatility, etc.)

**Methods**:
- Hybrid (default): ARIMA + regression + ML ensemble
- Confidence based on data_points_used (more points = higher confidence, capped at 0.95)

### 4. Alert Generation & Rules

#### Alert Rules Table
```sql
supply_chain.alert_rules
├── rule_type: bankruptcy_risk, price_spike, tariff_change, port_delay, currency_move, geopolitical, health_decline, capacity_risk
├── time_horizon_days: 30, 60, or 90
├── trigger_condition: JSON {metric, operator, threshold}
├── alert_severity: low/medium/high/critical
├── is_enabled: boolean
└── notify_channels: {email, dashboard, webhook}
```

#### Alert History & Acknowledgement Audit Trail
```sql
supply_chain.alert_history
├── status: new → acknowledged → resolved
├── trigger_metric: What metric crossed threshold
├── trigger_value: Actual value
├── trigger_threshold: What was expected
├── affected_nodes: UUID[] of nodes at risk
├── affected_products: Product categories impacted
└── estimated_impact_value: $ value at risk

supply_chain.alert_acknowledgements
├── alert_id: Which alert
├── acknowledged_by: UUID of user
├── action_taken: Text description of response
└── resolution_plan: Mitigation steps taken
```

### 5. 30/60/90-Day Warning Generation

**RPCs**:
- `generate_30day_warnings(network_id)` - Alerts for impacts in next 30 days
- `generate_60day_warnings(network_id)` - Alerts for impacts in 30-60 days
- `generate_90day_warnings(network_id)` - Alerts for impacts in 60-90 days

**Logic**:
1. Scan supply_chain_risk_signals where status='active'
2. Check if impact_start_date falls within time window
3. Create alert_history entry with time_horizon='30d'/'60d'/'90d'
4. Set severity based on confidence_score and probability_percent
5. Generate recommendation text based on risk_type

**Example Warning**:
```
Type: supplier_bankruptcy
Horizon: 30d
Severity: critical
Message: "Critical bankruptcy risk detected for Supplier XYZ. Recommended actions: 
  1. Identify alternative suppliers
  2. Increase safety stock by 20%
  3. Lock in prices via forward contracts"
Estimated Impact: $500,000
```

## Dashboard: /dashboard/supply-chain/alerts

### Tab 1: Alerts (Primary)
- **Display**: Card-based layout sorted by severity then time horizon
- **Filters**: Severity, Time Horizon, Status
- **KPIs**: Critical count, High count, New count, Total risk signals
- **Actions per Alert**:
  - Acknowledge (new → acknowledged)
  - Resolve (any → resolved)
  - View full context (trigger metric, threshold, affected nodes)

### Tab 2: Risk Signals
- **Display**: All active risk signals with breakdown by type
- **Metrics**: 
  - Bankruptcy signals count
  - Price spike signals count
  - Port congestion signals count
  - Geopolitical risk signals count
- **Details per Signal**: Type, severity, probability, confidence, mitigation plan

### Tab 3: Price Forecasts
- **Display**: Table of all product categories
- **Columns**:
  - Product
  - Current Price
  - 30-day Forecast (with % change)
  - 60-day Forecast (with % change)
  - 90-day Forecast (with % change)
  - Confidence %
- **Coloring**: Red for price increases, green for decreases

## Data Flow

```
Phase 1 Data (Networks, Nodes, Edges)
        ↓
        ├─→ Supplier Health RPC
        │   └─→ Updates supplier_health_metrics
        │       ↓
        │   Risk Signal: bankruptcy_risk_score > 70
        │       ↓
        └─→ scan_supplier_bankruptcy_risk()
        
        ├─→ Market Data Integration
        │   └─→ Updates market_price_forecasts
        │       ↓
        │   Risk Signal: price_change > 15%
        │       ↓
        └─→ detect_price_spikes()
        
        ├─→ Geopolitical Data Feed
        │   └─→ Updates geopolitical_risk_index
        │       ↓
        │   Risk Signals: tariffs, sanctions, conflicts
        │       ↓
        └─→ analyze_tariff_changes() + evaluate_geopolitical_risk()

        ├─→ Port Authority Feed
        │   └─→ Updates port_congestion_index
        │       ↓
        │   Risk Signal: congestion_level='severe' + wait_days > 7
        │       ↓
        └─→ monitor_port_congestion()

        ├─→ FX Market Data
        │   └─→ Updates currency_volatility_index
        │       ↓
        │   Risk Signal: volatility_30d > 0.1
        │       ↓
        └─→ assess_currency_volatility()

All Risk Signals
        ↓
Alert Rules Engine
        ├─→ Check each rule's trigger_condition
        ├─→ Evaluate against latest data
        └─→ Create alert_history entries
        
Alert History
        ↓
Dashboard Display & User Actions
        ├─→ Acknowledge → Update status + create acknowledgement record
        └─→ Resolve → Update status + record resolution_plan
```

## Confidence & Probability

Each signal has two independent measures:

1. **confidence_score** (0-1): How much to trust this prediction
   - Supplier health: 0.75 (based on data quality)
   - Price forecasts: 0.6-0.95 (based on data points used)
   - Geopolitical: 0.75 (analyst-assessed)
   - Port data: 0.80 (port authority source)
   - Currency: 0.70 (market-based)

2. **probability_percent** (0-100): Likelihood of event occurring
   - Default: 50%
   - Can be adjusted by analyst or ML model
   - Used for impact calculation

**Alert Generation Only Triggers If**:
- confidence_score >= min_confidence_percent (default 60% from alert_rule)
- AND at least min_node_count nodes affected

## Severity Mapping

```
confidence × probability → alert_severity

Bankruptcy Risk:
  score >= 80: CRITICAL (bankruptcy imminent)
  score >= 70: HIGH (high risk)
  score >= 60: MEDIUM (monitor closely)
  < 60: LOW

Price Spike:
  change >= 30%: CRITICAL (supply disruption likely)
  change >= 20%: HIGH (significant impact)
  change >= 15%: MEDIUM (threshold trigger)

Port Congestion:
  wait_days > 15: CRITICAL (major delays)
  wait_days > 7: HIGH (moderate delays)
  wait_days > 3: MEDIUM

Currency Volatility:
  volatility > 0.15 (15%): HIGH
  volatility > 0.10 (10%): MEDIUM
  volatility > 0.05 (5%): LOW
```

## Integration Points

### Input Data Sources (Ready/Planned)
- ✅ Supplier health metrics: Manual entry via supply_chain.nodes updates
- 🔄 Market prices: Integration with market data providers (Bloomberg, etc.)
- 🔄 Geopolitical: Integration with risk assessment APIs (Verisk, Refinitiv)
- 🔄 Port congestion: Integration with port authority APIs
- 🔄 Currency: Real-time FX feeds (OANDA, IEX, etc.)

### Output Integrations (Ready/Planned)
- ✅ Dashboard: /dashboard/supply-chain/alerts
- 🔄 Email notifications: Via alert_rules.notify_channels
- 🔄 Webhook: Via alert_rules.webhook_url
- 🔄 Slack/Teams: Future integration via supply_chain.alerts_channel

## Testing Checklist

- [ ] Deploy migrations 1717-1722
- [ ] Run `node scripts/seed_supply_chain_phase4.mjs` for test data
- [ ] Verify all 11 RPCs executable
- [ ] Check alerts dashboard loads and displays
- [ ] Test filtering by severity/horizon/status
- [ ] Test acknowledge/resolve functionality
- [ ] Verify price forecasts display
- [ ] Check risk signal breakdown
- [ ] Validate audit trail in alert_acknowledgements
- [ ] Test with different network IDs

## Future Enhancements

1. **ML Model Integration**: Replace hybrid forecasting with advanced ensemble models
2. **Real-time Data Feeds**: Connect to live market, port, and geopolitical data
3. **Prescriptive Actions**: Recommend specific suppliers to shift volume to
4. **Scenario Planning**: "What-if" analysis for supply chain resilience
5. **Network Simulation**: Model cascading failures through supply chain tiers
6. **Supplier Relationship**: Track negotiation history and pricing power
7. **Compliance Integration**: Align with ESG/regulatory requirements
8. **Custom Risk Models**: Industry-specific risk formulas per 1,350 trades
