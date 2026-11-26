# Deployment Guide - Provisioning Service

## Production Deployment

### Prerequisites

- Node.js 18+ runtime
- Access to: Vercel, Railway, Stripe, Namecheap APIs
- Supabase project configured
- Domain registered or ready for registration

### Environment Setup

1. **Set all required environment variables:**

```bash
# Service Configuration
export NODE_ENV=production
export PORT=3001
export LOG_LEVEL=info
export PROVISIONING_API_KEY=$(openssl rand -hex 32)

# Supabase
export SUPABASE_URL=https://your-project.supabase.co
export SUPABASE_SERVICE_KEY=your-service-key
export DATABASE_URL=postgresql://user:password@host:5432/getly

# Vercel
export VERCEL_API_TOKEN=your-vercel-token
export VERCEL_TEAM_ID=your-team-id

# Railway
export RAILWAY_API_TOKEN=your-railway-token
export RAILWAY_PROJECT_ID=your-project-id

# Stripe
export STRIPE_SECRET_KEY=sk_live_...
export STRIPE_PUBLISHABLE_KEY=pk_live_...
export STRIPE_WEBHOOK_SECRET=whsec_...

# Namecheap
export NAMECHEAP_API_KEY=your-api-key
export NAMECHEAP_API_USER=your-username

# URLs
export CORS_ORIGIN=https://app.getly.com,https://dashboard.getly.com
export DASHBOARD_URL=https://dashboard.getly.com
export PROVISIONING_API_URL=https://provisioning.getly.com
```

2. **Verify configuration:**

```bash
npm run type-check
npm run build
```

### Local Deployment

```bash
# Install dependencies
npm install

# Build
npm run build

# Start
npm start
```

Access at `http://localhost:3001`

### Docker Deployment

**Build:**
```bash
docker build -t getly/provisioning-service:1.0.0 .
docker tag getly/provisioning-service:1.0.0 getly/provisioning-service:latest
```

**Push to registry:**
```bash
docker push getly/provisioning-service:1.0.0
docker push getly/provisioning-service:latest
```

**Run:**
```bash
docker run -d \
  --name provisioning-service \
  -p 3001:3001 \
  -e NODE_ENV=production \
  -e PROVISIONING_API_KEY=$PROVISIONING_API_KEY \
  -e SUPABASE_URL=$SUPABASE_URL \
  -e SUPABASE_SERVICE_KEY=$SUPABASE_SERVICE_KEY \
  -e DATABASE_URL=$DATABASE_URL \
  -e VERCEL_API_TOKEN=$VERCEL_API_TOKEN \
  -e RAILWAY_API_TOKEN=$RAILWAY_API_TOKEN \
  --restart unless-stopped \
  getly/provisioning-service:latest
```

### Vercel Deployment

1. **Connect repository to Vercel**

2. **Set environment variables in Vercel project settings**

3. **Configure build command:**
   - Build Command: `npm run build`
   - Output Directory: `dist`
   - Install Command: `npm install`

4. **Deploy:**
   ```bash
   vercel deploy --prod
   ```

### Railway Deployment

1. **Create service from GitHub**

2. **Set environment variables:**
   - Use Railway dashboard or CLI
   ```bash
   railway variables set PROVISIONING_API_KEY=$PROVISIONING_API_KEY
   railway variables set SUPABASE_URL=$SUPABASE_URL
   # ... set all other variables
   ```

3. **Deploy:**
   ```bash
   railway deploy
   ```

4. **Configure domain:**
   ```bash
   railway domain --add provisioning.getly.com
   ```

### Production Checklist

- [ ] All environment variables set and verified
- [ ] Database migrations applied to production Supabase
- [ ] API keys rotated and secured
- [ ] SSL certificates configured
- [ ] Health check endpoints responding
- [ ] Rate limiting configured appropriately
- [ ] Logging and monitoring set up
- [ ] Backup strategy in place
- [ ] Disaster recovery plan documented
- [ ] Security audit completed

### Database Migrations

Ensure the following tables exist in your Supabase project:

```sql
-- Tenants table
CREATE TABLE IF NOT EXISTS tenants (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id VARCHAR(255) NOT NULL,
  company_name VARCHAR(255) NOT NULL,
  subdomain VARCHAR(255) UNIQUE NOT NULL,
  custom_domain VARCHAR(255),
  plan VARCHAR(50) NOT NULL,
  country VARCHAR(2),
  industry VARCHAR(255),
  owner_email VARCHAR(255) NOT NULL,
  deployment_info JSONB,
  status VARCHAR(50) DEFAULT 'provisioning',
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW(),
  UNIQUE(company_id)
);

-- Deployments table
CREATE TABLE IF NOT EXISTS deployments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID REFERENCES tenants(id) ON DELETE CASCADE,
  platform VARCHAR(50) NOT NULL,
  deployment_id VARCHAR(255) NOT NULL,
  status VARCHAR(50) NOT NULL,
  url VARCHAR(1024),
  error_message TEXT,
  created_at TIMESTAMP DEFAULT NOW(),
  updated_at TIMESTAMP DEFAULT NOW()
);

-- Indexes
CREATE INDEX idx_tenants_company_id ON tenants(company_id);
CREATE INDEX idx_tenants_status ON tenants(status);
CREATE INDEX idx_deployments_tenant_id ON deployments(tenant_id);
CREATE INDEX idx_deployments_platform ON deployments(platform);
```

### Monitoring & Alerts

Set up monitoring for:

- **Health endpoint**: `/health` (should return 200 OK)
- **API response times**: Target < 5s for provisioning
- **Error rates**: Monitor 5xx responses
- **Webhook delivery**: Track Stripe, Vercel, Railway webhooks
- **Database connections**: Monitor pool utilization
- **API rate limits**: Track usage per API key

### Scaling Considerations

1. **Horizontal Scaling**
   - Service is stateless (except for in-memory rate limit store)
   - Run multiple instances behind load balancer
   - Use external rate limiting (Redis) for distributed rate limiting

2. **Database Scaling**
   - Supabase handles scaling automatically
   - Monitor connection pool usage
   - Consider connection pooling middleware

3. **Performance Optimization**
   - Cache frequently accessed data
   - Implement request queuing for provisioning
   - Use async webhooks instead of blocking operations

### Maintenance

**Regular Tasks:**

- Review logs for errors weekly
- Rotate API keys quarterly
- Update dependencies monthly
- Run security audits quarterly
- Test disaster recovery procedures

**Backup Strategy:**

- Database backups: Daily (Supabase handles this)
- Configuration backups: Version control in Git
- Disaster recovery: Document runbook

### Troubleshooting

**Service won't start:**
```bash
# Check environment variables
env | grep -E "SUPABASE|VERCEL|RAILWAY|STRIPE"

# Check logs
npm run dev  # Will show errors immediately
```

**High error rates:**
- Check API key validity
- Verify rate limits haven't been exceeded
- Check external service status (Vercel, Railway, Stripe)
- Review recent deployments

**Slow provisioning:**
- Monitor deployment timing on each platform
- Check network connectivity to external services
- Review database query performance

### Support

For issues or questions:
1. Check logs: `npm run dev` or `docker logs provisioning-service`
2. Review documentation: `README.md`
3. Check API examples: `examples/api-examples.sh`
4. Contact: dev@getly.com

### Version Management

**Current Version:** 1.0.0

**Upgrade Process:**
```bash
# Build new version
npm run build

# Tag release
git tag v1.0.1

# Deploy
docker build -t getly/provisioning-service:1.0.1 .
docker push getly/provisioning-service:1.0.1
```

Maintain backward compatibility with API contracts.
