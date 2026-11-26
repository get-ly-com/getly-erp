# Developer API Service

Production-grade microservice for Getly developer platform. Manages SaaS instance provisioning, API key credentials, revenue sharing, and webhook integrations.

## Overview

The Developer API Service provides:

- **SaaS Generation**: Create, list, and manage SaaS instances
- **Credentials Management**: Generate, rotate, and revoke API keys
- **Revenue Tracking**: Monitor and calculate revenue share payouts
- **Webhook Integration**: Receive and process provisioning & billing webhooks
- **Developer Portal**: Dashboard and account management

## Architecture

```
Developer API Service (3002)
├── Routes
│   ├── /api/v1/saas-generator     - SaaS instance management
│   ├── /api/v1/credentials        - API key management
│   ├── /api/v1/revenue-share      - Revenue tracking & payouts
│   └── /webhooks/*                - Webhook receivers
├── Middleware
│   ├── auth.ts                    - API key validation
│   └── rate limiting              - Request throttling
└── Services
    ├── Supabase integration       - PostgreSQL backend
    ├── Provisioning service       - SaaS setup
    └── Logging & error handling
```

## Installation

```bash
npm install
```

## Configuration

Copy `.env.example` to `.env` and configure:

```bash
PORT=3002
NODE_ENV=development
SUPABASE_URL=...
SUPABASE_SERVICE_KEY=...
WEBHOOK_SECRET=...
```

## Development

```bash
npm run dev        # Start with hot reload
npm run build      # Build TypeScript
npm start          # Run production build
```

## API Endpoints

### Health & Documentation

```
GET  /health                        - Service health check
GET  /docs                          - API documentation
```

### SaaS Generator

```
POST   /api/v1/saas-generator/create              - Create new SaaS
POST   /api/v1/saas-generator/list                - List developer's SaaS
GET    /api/v1/saas-generator/status/:saasId      - Get SaaS status
DELETE /api/v1/saas-generator/:saasId             - Delete SaaS instance
PATCH  /api/v1/saas-generator/:saasId/status      - Update SaaS status (internal)
```

### Credentials Management

```
POST   /api/v1/credentials/api-keys               - Generate API key
GET    /api/v1/credentials/api-keys               - List API keys
DELETE /api/v1/credentials/api-keys/:keyId        - Revoke API key
POST   /api/v1/credentials/api-keys/:keyId/rotate - Rotate API key
```

### Revenue Sharing

```
GET /api/v1/revenue-share/dashboard               - Revenue dashboard
GET /api/v1/revenue-share/monthly/:month          - Monthly revenue (YYYY-MM)
GET /api/v1/revenue-share/payout-history          - Payout history
GET /api/v1/revenue-share/settings                - Share settings
GET /api/v1/revenue-share/saas/:saasId            - Revenue by SaaS
```

### Webhooks

```
POST /webhooks/provisioning        - Provisioning status updates
POST /webhooks/billing             - Revenue & transaction events
GET  /webhooks/health              - Webhook health check
```

## Authentication

All `/api/v1` endpoints require API key authentication via either:

```bash
# Header
curl -H "X-API-Key: dev_your_key_here" https://api.get-ly.com/api/v1/...

# Bearer token
curl -H "Authorization: Bearer dev_your_key_here" https://api.get-ly.com/api/v1/...
```

## Examples

### Create SaaS Instance

```bash
curl -X POST https://api.get-ly.com/api/v1/saas-generator/create \
  -H "X-API-Key: dev_..." \
  -H "Content-Type: application/json" \
  -d '{
    "name": "My Store",
    "plan": "professional",
    "environment": "production",
    "subdomain": "my-store"
  }'
```

Response:
```json
{
  "id": "550e8400-e29b-41d4-a716-446655440000",
  "status": "pending",
  "subdomain": "my-store",
  "name": "My Store",
  "plan": "professional",
  "environment": "production",
  "createdAt": "2024-01-15T10:30:00Z"
}
```

### Generate API Key

```bash
curl -X POST https://api.get-ly.com/api/v1/credentials/api-keys \
  -H "X-API-Key: dev_..." \
  -H "Content-Type: application/json" \
  -d '{
    "name": "Production Key",
    "expiresIn": 365
  }'
```

Response:
```json
{
  "id": "key_123",
  "name": "Production Key",
  "key": "dev_abcdef1234567890",
  "expiresAt": "2025-01-15T10:30:00Z",
  "createdAt": "2024-01-15T10:30:00Z"
}
```

### Get Revenue Dashboard

```bash
curl https://api.get-ly.com/api/v1/revenue-share/dashboard \
  -H "X-API-Key: dev_..."
```

Response:
```json
{
  "totalRevenue": 50000,
  "totalPayout": 15000,
  "pendingRevenue": 2500,
  "paidRevenue": 12500,
  "averageSharePercentage": 30,
  "breakdown": {
    "subscription": 12000,
    "transaction_fee": 2500,
    "api_call": 500
  },
  "monthlyData": { ... },
  "transactionCount": 42
}
```

## Error Handling

API returns standard error format:

```json
{
  "error": "VALIDATION_ERROR",
  "message": "Invalid request parameters",
  "details": { ... },
  "timestamp": "2024-01-15T10:30:00Z",
  "requestId": "req_123"
}
```

Error codes:
- `INVALID_API_KEY` - API key is invalid or missing
- `EXPIRED_API_KEY` - API key has expired
- `VALIDATION_ERROR` - Request validation failed
- `NOT_FOUND` - Resource not found
- `FORBIDDEN` - Permission denied
- `RATE_LIMITED` - Too many requests
- `INTERNAL_ERROR` - Server error

## Webhook Events

Webhooks are sent to developers for:

```
saas.pending              - SaaS creation started
saas.provisioning         - SaaS is provisioning
saas.active               - SaaS is ready
saas.failed               - SaaS provisioning failed
saas.deleted              - SaaS was deleted
revenue.recorded          - Revenue transaction recorded
payout.processed          - Payout was processed
```

## Database Schema

The service requires these Supabase tables:

- `developer_accounts` - Developer profiles
- `api_keys` - API credentials
- `saas_instances` - SaaS applications
- `revenue_entries` - Revenue transactions
- `webhook_events` - Webhook event log
- `payouts` - Payout history

See migrations in the main database setup.

## Deployment

### Docker

```bash
docker build -t developer-api-service .
docker run -p 3002:3002 --env-file .env developer-api-service
```

### Railway

```bash
railway up
```

### Vercel

```bash
vercel deploy
```

## Performance

- Async request handling
- Database connection pooling
- Rate limiting: 100 req/15min per IP
- Request logging and metrics
- Error tracking

## Security

- API key hashing (SHA-256)
- Request signature verification for webhooks
- CORS protection
- Helmet.js security headers
- Input validation (Joi schemas)
- SQL injection prevention (Supabase)

## Monitoring

Logs are sent to stdout with structured JSON format:

```json
{
  "level": "info",
  "timestamp": "2024-01-15T10:30:00.000Z",
  "method": "POST",
  "path": "/api/v1/saas-generator/create",
  "status": 202,
  "duration": "245ms"
}
```

## Contributing

1. Create feature branch
2. Make changes with tests
3. Run `npm run typecheck`
4. Submit PR with documentation

## License

Proprietary - Getly 2026
