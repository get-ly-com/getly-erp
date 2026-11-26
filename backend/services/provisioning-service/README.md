# Getly Provisioning Service

Production-ready microservice for provisioning SaaS instances with complete infrastructure automation.

## Overview

The provisioning service orchestrates the creation of multi-tenant SaaS instances including:

- **Tenant Creation** - Database schema and tenant records
- **Vercel Deployment** - Frontend application deployment
- **Railway Deployment** - Backend API deployment
- **Stripe Connect** - Payment processing setup
- **Domain Management** - DNS and SSL configuration

## Architecture

```
Client Request
     ↓
Authentication Middleware
     ↓
Rate Limiting
     ↓
Provisioning Orchestrator
     ├→ Tenant Service (Supabase)
     ├→ Vercel Integration
     ├→ Railway Integration
     ├→ Stripe Integration
     └→ Domain Integration
     ↓
Webhook Handlers
     ├→ Stripe Events
     ├→ Vercel Deployments
     └→ Railway Deployments
```

## Setup

### Prerequisites

- Node.js 18+
- npm or yarn
- API keys for: Supabase, Vercel, Railway, Stripe, Namecheap

### Installation

```bash
npm install
```

### Configuration

1. Copy `.env.example` to `.env`:
```bash
cp .env.example .env
```

2. Update environment variables with your credentials

3. Verify configuration:
```bash
npm run type-check
```

## Usage

### Development

```bash
npm run dev
```

The service will start on `http://localhost:3001`

### Production Build

```bash
npm run build
npm start
```

## API Endpoints

### Health & Status

```bash
# Health check
GET /health

# Readiness check
GET /ready

# API documentation
GET /api
```

### Provisioning

```bash
# Provision new instance
POST /api/provision
Authorization: Bearer <PROVISIONING_API_KEY>
Content-Type: application/json

{
  "companyId": "comp_123",
  "companyName": "Acme Corp",
  "email": "admin@acme.com",
  "subdomain": "acme",
  "customDomain": "acme.com",
  "plan": "professional",
  "country": "US",
  "industry": "Manufacturing",
  "userId": "user_123"
}

# Get provisioning status
GET /api/provision/status/:tenantId
Authorization: Bearer <PROVISIONING_API_KEY>

# List provisioned tenants
GET /api/provision/list?limit=50&offset=0
Authorization: Bearer <PROVISIONING_API_KEY>

# Deprovision tenant
POST /api/provision/deprovision/:tenantId
Authorization: Bearer <PROVISIONING_API_KEY>
```

### Webhooks

```bash
# Stripe webhooks
POST /api/webhooks/stripe/:companyId

# Vercel webhooks
POST /api/webhooks/vercel/:tenantId

# Railway webhooks
POST /api/webhooks/railway/:tenantId
```

## Response Format

### Success

```json
{
  "success": true,
  "data": {
    "tenantId": "tenant_123",
    "companyId": "comp_123",
    "appUrl": "https://acme.app.getly.com",
    "apiUrl": "https://acme-api.railway.app",
    "stripeAccountId": "acct_1234567890",
    "timestamp": "2026-11-26T10:30:00Z"
  },
  "requestId": "req_xyz"
}
```

### Error

```json
{
  "error": "Bad Request",
  "message": "Missing required fields: companyId, subdomain",
  "requestId": "req_xyz"
}
```

## Provisioning Flow

1. **Validation** - Validate input parameters
2. **Tenant Creation** - Create tenant record in Supabase
3. **Vercel Project** - Create and configure Vercel project
4. **Vercel Deployment** - Deploy frontend application
5. **Railway Service** - Create and configure Railway service
6. **Railway Deployment** - Deploy backend API
7. **Stripe Setup** - Create Stripe Connect account
8. **Domain Setup** - Register domain and configure DNS
9. **Completion** - Store deployment info and return URLs

## Error Handling

The service includes comprehensive error handling:

- **Validation Errors** (400) - Invalid input parameters
- **Authentication Errors** (401/403) - Invalid or missing API key
- **Rate Limit Errors** (429) - Too many requests
- **Server Errors** (500) - Internal processing errors

All errors include:
- Error code and message
- Request ID for tracing
- Detailed logging for debugging

## Monitoring & Logging

Structured logging using Pino:

```bash
# View logs
npm run dev  # Pretty printed in development
# JSON logs in production
```

Logs include:
- Request tracking with request IDs
- Operation timing
- Error stack traces
- API call details

## Security

### Authentication

- Bearer token authentication
- API key validation on all protected endpoints
- Request ID tracking for audit trails

### Rate Limiting

- 100 requests per 60 seconds (configurable)
- Per-API-key limiting
- Graceful 429 responses

### Best Practices

- All secrets in environment variables
- No sensitive data in logs
- CORS validation
- Input validation on all endpoints
- Error message sanitization

## Database Schema

### Tenants Table

```sql
CREATE TABLE tenants (
  id UUID PRIMARY KEY,
  company_id VARCHAR(255) NOT NULL,
  company_name VARCHAR(255) NOT NULL,
  subdomain VARCHAR(255) UNIQUE NOT NULL,
  custom_domain VARCHAR(255),
  plan VARCHAR(50),
  country VARCHAR(2),
  industry VARCHAR(255),
  owner_email VARCHAR(255),
  deployment_info JSONB,
  status VARCHAR(50),
  created_at TIMESTAMP,
  updated_at TIMESTAMP
);
```

### Deployments Table

```sql
CREATE TABLE deployments (
  id UUID PRIMARY KEY,
  tenant_id UUID REFERENCES tenants(id),
  platform VARCHAR(50),
  deployment_id VARCHAR(255),
  status VARCHAR(50),
  url VARCHAR(1024),
  error_message TEXT,
  created_at TIMESTAMP,
  updated_at TIMESTAMP
);
```

## Troubleshooting

### Service won't start

1. Check environment variables are set
2. Verify Supabase credentials
3. Check database connection
4. Review logs for specific errors

### Provisioning fails

1. Check all API keys are valid
2. Verify rate limits aren't exceeded
3. Check subdomain availability
4. Review webhook logs

### Deployments not updating

1. Verify webhook URLs are correct
2. Check API tokens are still valid
3. Review deployment logs on respective platforms

## Development

### Project Structure

```
provisioning-service/
├── src/
│   ├── index.ts              # Main server
│   ├── provisioning.ts       # Orchestrator
│   ├── vercel.ts             # Vercel integration
│   ├── railway.ts            # Railway integration
│   ├── stripe.ts             # Stripe integration
│   ├── domain.ts             # Domain management
│   ├── middleware/
│   │   └── auth.ts           # Authentication & rate limiting
│   ├── lib/
│   │   └── logger.ts         # Logging utility
│   └── routes/
│       ├── provision.ts      # Provisioning endpoints
│       └── webhooks.ts       # Webhook handlers
├── package.json
├── tsconfig.json
└── README.md
```

### Code Quality

```bash
# Type checking
npm run type-check

# Build
npm run build

# Start
npm start
```

## Contributing

When adding new integrations:

1. Create new module in `src/`
2. Add error handling and logging
3. Document API contracts
4. Add webhook handlers if needed
5. Update routes

## Deployment

### Local

```bash
npm run build
npm start
```

### Production

Deploy via your platform:
- **Vercel** - `vercel deploy`
- **Railway** - `railway up`
- **Docker** - See platform-specific Dockerfile

Environment variables should be set via:
- Platform environment settings
- `.env.production` (do not commit)
- Secure vault system

## License

Proprietary - Getly 2026
