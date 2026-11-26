# Developer API Service - Build Information

## Build Status
**Complete** - 2026-11-26

Production-grade TypeScript microservice with full REST API, authentication, database integration, and webhook support.

## Directory Structure

```
developer-api-service/
├── src/
│   ├── config/
│   │   └── index.ts                 # Environment configuration
│   ├── lib/
│   │   ├── constants.ts             # API constants and configuration values
│   │   ├── errors.ts                # Error handling and codes
│   │   ├── logger.ts                # Pino logging
│   │   ├── supabase.ts              # Supabase client and helpers
│   │   └── utils.ts                 # Utility functions
│   ├── middleware/
│   │   ├── auth.ts                  # API key authentication & email verification
│   │   └── request-id.ts            # Request ID tracking
│   ├── routes/
│   │   ├── credentials.ts           # API key management
│   │   ├── revenue-share.ts         # Revenue tracking & payouts
│   │   ├── saas-generator.ts        # SaaS instance management
│   │   └── webhooks.ts              # Webhook receivers
│   ├── types/
│   │   └── index.ts                 # TypeScript interfaces & types
│   └── server.ts                    # Express server setup
├── .env.example                     # Environment variables template
├── .gitignore                       # Git ignore rules
├── Dockerfile                       # Docker configuration
├── docker-compose.yml               # Local development setup
├── openapi.json                     # OpenAPI/Swagger specification
├── package.json                     # Dependencies and scripts
├── README.md                        # Full documentation
├── tsconfig.json                    # TypeScript configuration
└── BUILD_INFO.md                    # This file

```

## Key Files

### Core Application
- **src/server.ts** - Express application setup with middleware, routes, error handling
- **src/config/index.ts** - Environment configuration with validation
- **src/lib/constants.ts** - Magic numbers, status codes, limits

### Authentication & Security
- **src/middleware/auth.ts** - API key validation, email verification
- **src/middleware/request-id.ts** - Request tracking

### Business Logic Routes
- **src/routes/saas-generator.ts** - Create/list/delete SaaS instances, status updates
- **src/routes/credentials.ts** - Generate/list/revoke/rotate API keys
- **src/routes/revenue-share.ts** - Revenue dashboard, monthly breakdowns, payouts
- **src/routes/webhooks.ts** - Webhook receivers from provisioning & billing services

### Database & Utilities
- **src/lib/supabase.ts** - Supabase PostgreSQL client with CRUD helpers
- **src/lib/logger.ts** - Structured logging with Pino
- **src/lib/errors.ts** - Centralized error handling and response formatting
- **src/lib/utils.ts** - Helper functions (crypto, formatting, pagination, retries)

## Architecture

### Authentication Flow
1. Developer sends request with `X-API-Key` header
2. Auth middleware hashes key and queries database
3. Validates key status (active, not expired, not revoked)
4. Updates `last_used_at` timestamp
5. Attaches `developerId` and `apiKeyId` to request
6. Authorized endpoints process request

### SaaS Provisioning Flow
1. Developer POSTs to `/api/v1/saas-generator/create`
2. Validation: name, plan, environment required
3. Create record in `saas_instances` table with status=pending
4. Response: 202 Accepted (async processing)
5. Background: Trigger provisioning service via HTTP
6. Provisioning service POSTs to `/webhooks/provisioning` with status updates
7. Webhook updates SaaS record and emits developer webhook

### Revenue Tracking Flow
1. Subscription service generates billing event
2. POSTs to `/webhooks/billing` with signature
3. Webhook verifies signature (HMAC-SHA256)
4. Creates `revenue_entries` row with payout calculation
5. Stores webhook event for developer callback
6. Developer queries `/api/v1/revenue-share/dashboard` to see metrics

## Database Integration

### Required Tables
- `developer_accounts` - Developer profiles
- `api_keys` - Hashed API credentials with expiration
- `saas_instances` - SaaS applications with status tracking
- `revenue_entries` - Transaction records with payout amounts
- `webhook_events` - Event log for developer callbacks
- `payouts` - Payout history with status
- `developer_webhook_settings` - Webhook URLs per developer

### Key Fields
- `api_keys.key_hash` - SHA-256 hash of actual key
- `api_keys.last_used_at` - Timestamp for security auditing
- `saas_instances.metadata` - JSONB for custom data
- `revenue_entries.payout_amount` - Pre-calculated share

## API Endpoints Summary

### Status & Docs
```
GET  /health                    - Service health
GET  /docs                      - API documentation
```

### SaaS Management
```
POST   /api/v1/saas-generator/create
POST   /api/v1/saas-generator/list
GET    /api/v1/saas-generator/status/:saasId
DELETE /api/v1/saas-generator/:saasId
PATCH  /api/v1/saas-generator/:saasId/status (internal)
```

### Credentials
```
POST   /api/v1/credentials/api-keys
GET    /api/v1/credentials/api-keys
DELETE /api/v1/credentials/api-keys/:keyId
POST   /api/v1/credentials/api-keys/:keyId/rotate
```

### Revenue
```
GET /api/v1/revenue-share/dashboard
GET /api/v1/revenue-share/monthly/:month
GET /api/v1/revenue-share/payout-history
GET /api/v1/revenue-share/settings
GET /api/v1/revenue-share/saas/:saasId
```

### Webhooks (External)
```
POST /webhooks/provisioning    - From provisioning service
POST /webhooks/billing         - From subscription service
```

## Configuration

### Environment Variables Required
```
SUPABASE_URL=https://...
SUPABASE_SERVICE_KEY=...
WEBHOOK_SECRET=...
CORS_ORIGINS=http://localhost:3000,...
```

### Optional
```
PORT=3002 (default)
NODE_ENV=development
LOG_LEVEL=debug
PROVISIONING_SERVICE_URL=http://...
SUBSCRIPTION_SERVICE_URL=http://...
```

## Deployment

### Development
```bash
npm run dev          # Start with hot reload (ts-node)
```

### Production Build
```bash
npm run build        # Compile TypeScript to dist/
npm start            # Run Node.js from dist/
```

### Docker
```bash
docker build -t developer-api-service .
docker run -p 3002:3002 --env-file .env developer-api-service
```

### Docker Compose (Local)
```bash
docker-compose up     # Starts service + provisioning-service
```

## Security Features

✓ API key hashing (SHA-256)
✓ Request signature verification (HMAC-SHA256)
✓ CORS protection
✓ Rate limiting (100 req/15min per IP)
✓ Helmet.js security headers
✓ Input validation (Joi)
✓ SQL injection prevention (Supabase ORM)
✓ Request ID tracking for audit trails

## Error Handling

All errors return consistent format:
```json
{
  "error": "ERROR_CODE",
  "message": "Human readable message",
  "details": { /* optional */ },
  "timestamp": "ISO-8601",
  "requestId": "uuid"
}
```

Error codes:
- `INVALID_API_KEY` - Auth failure
- `VALIDATION_ERROR` - Bad input
- `NOT_FOUND` - Resource missing
- `FORBIDDEN` - Permission denied
- `CONFLICT` - Already exists
- `RATE_LIMITED` - Too many requests
- `INTERNAL_ERROR` - Server error

## Performance

- Async request handling (no blocking)
- Database connection pooling
- Rate limiting: 100 req/15min per IP
- Request logging: JSON structured logs
- Error tracking with request ID
- Webhook timeouts: 10 seconds

## Testing Ready

Each route:
- ✓ Input validation with Joi schemas
- ✓ Error handling with try/catch
- ✓ Database operation error handling
- ✓ Logging at critical points
- ✓ Async handler wrapper for Promise rejection

Example test pattern:
```typescript
// Create SaaS with invalid plan
POST /api/v1/saas-generator/create
{ "name": "Test", "plan": "invalid" }
// Returns 400 VALIDATION_ERROR
```

## Monitoring & Logs

Structured JSON logs include:
- Timestamp
- Level (debug, info, warn, error)
- HTTP method/path/status/duration
- Developer ID for authenticated requests
- Error stack traces
- Request ID correlation

Example:
```json
{
  "level": "info",
  "timestamp": "2024-01-15T10:30:00.000Z",
  "method": "POST",
  "path": "/api/v1/saas-generator/create",
  "status": 202,
  "duration": "245ms",
  "developerId": "dev_123"
}
```

## Next Steps

1. Configure environment variables
2. Run migrations to create database schema
3. Deploy to staging for QA
4. Configure webhook URLs for provisioning & billing services
5. Set up monitoring/alerting on /health endpoint
6. Enable rate limiting globally
7. Document custom webhook event types

## Support

- API Docs: `GET /docs`
- OpenAPI: `openapi.json`
- README: `README.md`
- Code: Fully commented TypeScript with types

---

Built for Getly 2026 | Production Ready | TypeScript 5.3 | Node.js 18+
