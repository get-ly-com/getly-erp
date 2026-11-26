# Provisioning Service - Quick Start Guide

**Get provisioning service running in 5 minutes.**

## Prerequisites

- Node.js 18+
- API keys: Supabase, Vercel, Railway, Stripe, Namecheap

## Setup

### 1. Install Dependencies (1 min)

```bash
cd D:\multi-saas-production\backend\services\provisioning-service
npm install
```

### 2. Configure Environment (2 min)

```bash
cp .env.example .env
```

Edit `.env` and add your API keys:

```env
# REQUIRED
PROVISIONING_API_KEY=dev-api-key-12345
SUPABASE_URL=https://your-project.supabase.co
SUPABASE_SERVICE_KEY=your-service-key
DATABASE_URL=postgresql://user:pass@host:5432/db
VERCEL_API_TOKEN=your-vercel-token
RAILWAY_API_TOKEN=your-railway-token
RAILWAY_PROJECT_ID=your-project-id
STRIPE_SECRET_KEY=sk_test_...
STRIPE_PUBLISHABLE_KEY=pk_test_...

# OPTIONAL
VERCEL_TEAM_ID=your-team-id
NAMECHEAP_API_KEY=your-api-key
NAMECHEAP_API_USER=your-username
```

### 3. Start Development Server (1 min)

```bash
npm run dev
```

Expected output:
```
============================================================
Provisioning Service Running
============================================================
Port: 3001
Environment: development

Endpoints:
  Health: http://localhost:3001/health
  Ready: http://localhost:3001/ready
  API Docs: http://localhost:3001/api

Authentication:
  Header: Authorization: Bearer <PROVISIONING_API_KEY>
============================================================
```

### 4. Test API (1 min)

**Health check:**
```bash
curl http://localhost:3001/health
```

**API documentation:**
```bash
curl http://localhost:3001/api | jq .
```

**Provision new tenant:**
```bash
curl -X POST http://localhost:3001/api/provision \
  -H "Authorization: Bearer dev-api-key-12345" \
  -H "Content-Type: application/json" \
  -d '{
    "companyId": "comp_'$(date +%s)'",
    "companyName": "Test Company",
    "email": "admin@testcompany.com",
    "subdomain": "test-'$(date +%s | tail -c 5)'",
    "plan": "professional",
    "country": "US",
    "industry": "Technology",
    "userId": "user_123"
  }' | jq .
```

---

## Common Commands

```bash
# Development with hot reload
npm run dev

# Type checking
npm run type-check

# Build
npm run build

# Start production
npm start

# Run Docker
docker-compose up -d

# View logs
npm run dev  # Already shown in console

# Clean build artifacts
make clean
```

---

## Full API Examples

### Provision New Instance

```bash
API_KEY="dev-api-key-12345"
BASE_URL="http://localhost:3001"

curl -X POST "$BASE_URL/api/provision" \
  -H "Authorization: Bearer $API_KEY" \
  -H "Content-Type: application/json" \
  -d '{
    "companyId": "comp_acme_001",
    "companyName": "Acme Corporation",
    "email": "admin@acme.com",
    "subdomain": "acme",
    "customDomain": "acme.app.getly.com",
    "plan": "professional",
    "country": "US",
    "industry": "Manufacturing",
    "userId": "user_john_doe"
  }'
```

**Response:**
```json
{
  "success": true,
  "data": {
    "tenantId": "tenant_abc123",
    "companyId": "comp_acme_001",
    "appUrl": "https://acme.app.getly.com",
    "apiUrl": "https://acme-api.railway.app",
    "adminUrl": "https://acme.app.getly.com/admin",
    "stripeAccountId": "acct_1234567890",
    "timestamp": "2026-11-26T10:30:00Z"
  },
  "requestId": "req_xyz"
}
```

### Get Provisioning Status

```bash
TENANT_ID="tenant_abc123"

curl -X GET "$BASE_URL/api/provision/status/$TENANT_ID" \
  -H "Authorization: Bearer $API_KEY"
```

### List Provisioned Tenants

```bash
curl -X GET "$BASE_URL/api/provision/list?limit=10&offset=0" \
  -H "Authorization: Bearer $API_KEY"
```

---

## Troubleshooting

### "Cannot find module" error
```bash
# Clean install
rm -rf node_modules package-lock.json
npm install
```

### Port already in use
```bash
# Use different port
PORT=3002 npm run dev

# Or kill existing process
lsof -ti:3001 | xargs kill -9
```

### Environment variables not loading
```bash
# Verify .env exists
ls -la .env

# Check variables are exported
cat .env | grep PROVISIONING_API_KEY

# Reload shell
source .env
npm run dev
```

### API returning 401 Unauthorized
- Check `.env` has `PROVISIONING_API_KEY`
- Verify Authorization header: `Bearer <KEY>`
- Ensure no leading/trailing spaces in key

### Supabase connection fails
- Verify `SUPABASE_URL` format: `https://your-project.supabase.co`
- Check `SUPABASE_SERVICE_KEY` is valid
- Verify database table exists (see DEPLOYMENT.md)

---

## Next Steps

1. **Review Full Documentation**
   - [README.md](./README.md) - Complete features
   - [DEPLOYMENT.md](./DEPLOYMENT.md) - Production setup

2. **Run Examples**
   ```bash
   bash examples/api-examples.sh
   ```

3. **Integrate with Frontend**
   - Use provisioning client from `examples/provision-example.ts`
   - Call `/api/provision` endpoint from dashboard

4. **Deploy to Production**
   - Follow [DEPLOYMENT.md](./DEPLOYMENT.md)
   - Set up CI/CD pipeline
   - Configure monitoring

---

## Service Ports & URLs

| Service | URL | Port |
|---------|-----|------|
| Provisioning API | http://localhost:3001 | 3001 |
| Health Check | http://localhost:3001/health | 3001 |
| API Docs | http://localhost:3001/api | 3001 |

---

## Support

- **Health:** `GET /health` → Check if service is running
- **Ready:** `GET /ready` → Check if all dependencies configured
- **Docs:** `GET /api` → View all endpoints

For issues:
1. Check logs: `npm run dev`
2. Verify `.env` variables
3. Review [README.md](./README.md)
4. Check [DEPLOYMENT.md](./DEPLOYMENT.md) for setup issues

---

**You're ready to go! Start developing.**
