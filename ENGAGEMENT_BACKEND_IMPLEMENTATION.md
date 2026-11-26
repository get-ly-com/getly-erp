# Engagement Module - Backend API Implementation Plan

## Status
✅ Database schema deployed (Migration 420)
✅ Frontend pages created
✅ Navigation component ready
⏳ Backend API endpoints (IN PROGRESS)

## API Endpoints to Implement

### Campaigns API
```
POST   /api/engagement/campaigns           - Create campaign
GET    /api/engagement/campaigns           - List campaigns
GET    /api/engagement/campaigns/:id       - Get campaign
PUT    /api/engagement/campaigns/:id       - Update campaign
DELETE /api/engagement/campaigns/:id       - Delete campaign
POST   /api/engagement/campaigns/:id/send  - Send campaign
```

### Contacts API
```
POST   /api/engagement/contacts            - Add single contact
GET    /api/engagement/contacts            - List contacts
GET    /api/engagement/contacts/:id        - Get contact
PUT    /api/engagement/contacts/:id        - Update contact
DELETE /api/engagement/contacts/:id        - Delete contact
POST   /api/engagement/contacts/import     - CSV import with validation
```

### Templates API
```
POST   /api/engagement/templates           - Create template
GET    /api/engagement/templates           - List templates
GET    /api/engagement/templates/:id       - Get template
PUT    /api/engagement/templates/:id       - Update template
DELETE /api/engagement/templates/:id       - Delete template
```

### Messages API
```
GET    /api/engagement/messages            - List messages with filters
GET    /api/engagement/messages/:id        - Get message details
```

### Orders/Revenue API
```
POST   /api/v1/orders                      - Record order (external systems)
GET    /api/engagement/orders              - List attributed orders
```

### Settings API
```
GET    /api/engagement/settings            - Get workspace settings
PUT    /api/engagement/settings            - Update settings (WhatsApp config)
POST   /api/engagement/api-keys            - Create API key
DELETE /api/engagement/api-keys/:id        - Revoke API key
```

### WhatsApp Webhook
```
POST   /api/engagement/webhooks/whatsapp   - Receive status updates
```

## Implementation Checklist

### Phase 1: Core CRUD Operations
- [ ] Campaign CRUD endpoints
- [ ] Contact CRUD endpoints
- [ ] Template CRUD endpoints
- [ ] Settings endpoints
- [ ] Workspace isolation via RLS

### Phase 2: Business Logic
- [ ] CSV contact import with phone validation
- [ ] Consent tracking (opt-in/opt-out)
- [ ] Campaign cost estimation
- [ ] Message queuing
- [ ] Revenue attribution logic (last 7 days)

### Phase 3: Integration
- [ ] WhatsApp webhook handler
- [ ] Message delivery tracking
- [ ] Order recording from external APIs
- [ ] API key authentication

### Phase 4: Testing & Deployment
- [ ] Unit tests for each endpoint
- [ ] Integration tests
- [ ] Security testing (RLS verification)
- [ ] Load testing
- [ ] Production deployment

## Database Query Patterns

### Get user's tenant campaigns
```sql
SELECT * FROM engagement.campaigns 
WHERE tenant_id = (SELECT id FROM public.tenants WHERE id = $1)
LIMIT 50;
```

### Get contacts with opt-in status
```sql
SELECT * FROM engagement.contacts 
WHERE tenant_id = $1 AND consent_status = 'opted_in'
ORDER BY created_at DESC;
```

### Attribute order to campaign (last 7 days)
```sql
UPDATE engagement.orders
SET campaign_id = (
  SELECT campaign_id FROM engagement.messages
  WHERE contact_id = (SELECT id FROM engagement.contacts WHERE phone = $1)
  AND status = 'delivered'
  AND created_at > NOW() - INTERVAL '7 days'
  ORDER BY created_at DESC LIMIT 1
)
WHERE external_id = $2 AND tenant_id = $3;
```

## Authentication & Authorization

All endpoints should:
1. Require authentication via existing auth system
2. Verify tenant_id from JWT
3. Enforce RLS policies automatically
4. Use RBAC for admin operations

API key endpoints should support:
1. Token-based auth for external order submissions
2. Rate limiting per API key
3. IP whitelisting (optional)

## File Structure
```
frontend/
├── pages/saas/engagement/
│   ├── index.tsx (dashboard)
│   ├── campaigns.tsx
│   ├── contacts.tsx
│   ├── templates.tsx
│   ├── messages.tsx
│   └── settings.tsx
└── components/
    └── EngagementNav.tsx

backend/
├── lib/
│   └── engagement.ts (shared utilities)
└── pages/api/
    ├── engagement/
    │   ├── campaigns.ts
    │   ├── contacts/
    │   │   └── import.ts
    │   ├── templates.ts
    │   ├── messages.ts
    │   ├── orders.ts
    │   ├── settings.ts
    │   ├── api-keys.ts
    │   └── webhooks/
    │       └── whatsapp.ts
    └── v1/
        └── orders.ts
```

## Next Session
Ready to implement backend API endpoints. Start with:
1. Campaign CRUD endpoints
2. Contact CRUD + import
3. Template management
4. Settings & authentication

All endpoints will use existing multi-saas auth and RLS policies.
