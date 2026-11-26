# Getly Benchmarking Service

Production-grade benchmarking microservice for peer metrics, performance tracking, and playbook generation.

## Features

- **Real-time Metrics Collection** - Collect daily metrics from all SaaS instances (15-min intervals supported)
- **Peer Benchmarking** - Compute aggregated benchmarks across peer groups
- **Performance Tracking** - Compare metrics vs peer averages with percentile ranking
- **Anomaly Detection** - Identify unusual patterns using z-score analysis
- **Playbook Engine** - Generate peer-proven strategies for growth, retention, efficiency
- **Trend Analysis** - 30/60/90-day trend tracking with statistical insights
- **Anonymous Data** - Public benchmarks are anonymized and aggregated
- **Real-time Dashboard** - Live performance snapshots vs peers

## Installation

```bash
npm install
```

## Configuration

1. Copy `.env.example` to `.env`
2. Set `DATABASE_URL` to your Supabase/PostgreSQL connection string
3. Set `PORT` (default: 3003)
4. Set `LOG_LEVEL` (default: info)

## Development

```bash
npm run dev
```

## Production Build

```bash
npm run build
npm start
```

## API Endpoints

### Benchmarks

#### Submit Metrics
```http
POST /api/v1/benchmarks/submit
X-API-Key: {tenantId}:{saasId}:{randomKey}
Content-Type: application/json

{
  "industry_code": "TECH",
  "country_code": "US",
  "metric_date": "2026-11-26",
  "revenue_monthly": 50000,
  "active_users": 1500,
  "churn_rate": 2.5,
  "nps_score": 45,
  "conversion_rate": 3.2,
  "feature_adoption_rate": 65,
  "avg_response_time_ms": 250,
  "error_rate": 0.5,
  "uptime_percent": 99.95,
  "support_ticket_volume": 42,
  "avg_resolution_time_hours": 4
}
```

#### Get Public Benchmarks
```http
GET /api/v1/benchmarks/TECH/US?days=7
X-API-Key: {apiKey}
```

Response:
```json
{
  "industry_code": "TECH",
  "country_code": "US",
  "period_days": 7,
  "data": [
    {
      "date": "2026-11-26",
      "metrics": {
        "revenue_monthly": {
          "p10": 20000,
          "p25": 35000,
          "p50": 50000,
          "p75": 75000,
          "p90": 100000,
          "mean": 55000,
          "std_dev": 25000,
          "sample_count": 42
        }
      }
    }
  ]
}
```

#### Compare to Peers
```http
GET /api/v1/benchmarks/TECH/US/compare
X-API-Key: {tenantId}:{saasId}:{randomKey}
```

Response includes percentile rank and vs average metrics for each key metric.

#### Get Playbooks
```http
GET /api/v1/benchmarks/TECH/US/playbooks?category=growth
X-API-Key: {apiKey}
```

### Playbooks

#### List Playbooks
```http
GET /api/v1/playbooks?industry=TECH&country=US&category=growth&page=1&limit=20
X-API-Key: {apiKey}
```

#### Get Playbook Details
```http
GET /api/v1/playbooks/{playbookId}
X-API-Key: {apiKey}
```

Response includes full playbook with steps, resources needed, success stats.

#### Upvote Playbook
```http
POST /api/v1/playbooks/{playbookId}/upvote
X-API-Key: {apiKey}
```

#### Start Implementation
```http
POST /api/v1/playbooks/{playbookId}/implement
X-API-Key: {tenantId}:{saasId}:{randomKey}
```

Returns `implementation_id` to track progress.

#### Update Implementation
```http
PUT /api/v1/playbooks/{playbookId}/implementations/{implementationId}
X-API-Key: {tenantId}:{saasId}:{randomKey}

{
  "status": "executing",
  "progress_percent": 25,
  "notes": "Completed onboarding optimization"
}
```

### Performance

#### Get Performance Snapshot
```http
GET /api/v1/performance/snapshot/{saasId}
X-API-Key: {tenantId}:{saasId}:{randomKey}
```

Returns current percentile rank and metrics vs peer average.

#### Get Performance Trends
```http
GET /api/v1/performance/trends/{saasId}?days=30
X-API-Key: {tenantId}:{saasId}:{randomKey}
```

Returns trend analysis and time-series data.

#### Get Anomalies
```http
GET /api/v1/performance/anomalies/{saasId}?days=7&unacknowledged=true
X-API-Key: {tenantId}:{saasId}:{randomKey}
```

#### Peer Comparison
```http
GET /api/v1/performance/peer-comparison/{saasId}
X-API-Key: {tenantId}:{saasId}:{randomKey}
```

## Metrics Collected

### Revenue
- `revenue_daily` - Daily recurring revenue
- `revenue_monthly` - Monthly recurring revenue
- `revenue_annual` - Annual recurring revenue

### Customers
- `active_users` - Total active users
- `new_users_daily` - New user signups
- `churn_rate` - Monthly churn rate (%)

### Performance
- `avg_response_time_ms` - Average response time
- `error_rate` - Error rate (%)
- `uptime_percent` - Uptime percentage

### Product
- `feature_adoption_rate` - Feature adoption (%)
- `nps_score` - Net Promoter Score (-100 to 100)
- `conversion_rate` - Conversion rate (%)

### Operations
- `support_ticket_volume` - Daily support tickets
- `avg_resolution_time_hours` - Avg resolution time

## Playbook Categories

- **Growth** - Revenue growth, user acquisition, market expansion
- **Retention** - Churn reduction, engagement, habit formation
- **Efficiency** - Cost reduction, automation, productivity
- **Product** - Feature development, roadmap priorities, innovation

## Database Schema

Tables automatically created on startup:
- `benchmarks_daily` - Daily metrics submissions
- `aggregated_benchmarks` - Aggregated peer statistics
- `playbooks` - Peer-proven playbooks
- `playbook_implementations` - Tracking implementations
- `saas_performance_snapshot` - Real-time performance vs peers
- `anomalies` - Detected unusual patterns

## Background Jobs

The service runs the following asynchronous tasks:

1. **Metric Aggregation** - Daily at 2 AM UTC
   - Calculates percentiles for all metrics
   - Computes mean, std dev, sample count
   - Updates `aggregated_benchmarks` table

2. **Anomaly Detection** - After each metric submission
   - Detects statistical outliers (z-score > 2.5)
   - Classifies as spike/drop/trend reversal
   - Provides recommended actions

3. **Playbook Generation** - Daily
   - Analyzes top performers
   - Extracts success patterns
   - Generates new playbooks

4. **Performance Snapshots** - On metric submission
   - Calculates percentile rank vs peers
   - Stores comparison metrics
   - Enables real-time dashboards

## Authentication

All endpoints require `X-API-Key` header with format: `{tenantId}:{saasId}:{randomKey}`

The key structure allows the service to:
- Associate metrics with specific tenants
- Track which SaaS submitted the data
- Validate key ownership

## Deployment

### Docker

```dockerfile
FROM node:18-alpine
WORKDIR /app
COPY . .
RUN npm ci --only=production && npm run build
CMD ["npm", "start"]
```

### Environment Variables

Required:
- `DATABASE_URL` - PostgreSQL connection string
- `NODE_ENV` - development|staging|production

Optional:
- `PORT` - Server port (default: 3003)
- `LOG_LEVEL` - Logging level (default: info)

### Health Check

```http
GET /health
```

Returns `{ status: 'ok', timestamp: ... }`

## Performance Notes

- Aggregation queries are indexed on `(industry_code, country_code, metric_date)`
- Large datasets (100k+ records) can be queried efficiently
- Percentile calculations use O(n log n) sorting
- Caching via aggregated_benchmarks table reduces compute load
- Real-time queries have sub-100ms latency for most operations

## Example Integration

### Submit Daily Metrics

```typescript
import axios from 'axios';

const client = axios.create({
  baseURL: 'http://localhost:3003/api/v1',
  headers: {
    'X-API-Key': `${TENANT_ID}:${SAAS_ID}:${API_KEY}`
  }
});

// Submit daily metrics
await client.post('/benchmarks/submit', {
  industry_code: 'TECH',
  country_code: 'US',
  revenue_monthly: 50000,
  active_users: 1500,
  churn_rate: 2.5,
  nps_score: 45
});

// Get peer comparison
const comparison = await client.get('/benchmarks/TECH/US/compare');
console.log(comparison.data.comparisons);

// Find playbooks to improve churn
const playbooks = await client.get('/benchmarks/TECH/US/playbooks?category=retention');

// Start implementing top playbook
const impl = await client.post(`/playbooks/${playbooks[0].id}/implement`);

// Track trends
const trends = await client.get(`/performance/trends/${SAAS_ID}`);
```

## Support

For issues or questions, contact the Getly team.
