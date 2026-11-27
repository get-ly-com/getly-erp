# 🌱 Get-ly Platform - Demo Data Seeding Guide

**Status:** ✅ Infrastructure Ready | 📋 Ready for Execution

---

## 🎯 WHAT'S READY

### ✅ Seeding Infrastructure
- **Script Location:** `D:\multi-saas-production\scripts\seed-demo-data.js`
- **Functionality:** Complete data population for demo@get-ly.com account
- **Data to Create:**
  - ✓ Demo Company (Tenant)
  - ✓ 10 Sample Projects (various statuses)
  - ✓ 20 Inventory Items (across 6 categories)
  - ✓ 10 Team Members (with roles and departments)
  - ✓ 6 Financial Accounts (GL setup)

### ✅ Login Page
- **URL:** https://app.get-ly.com/login
- **Demo Account:** demo@get-ly.com (Production Account)
- **Status:** Live and functional

### ✅ Dashboard
- **URL:** https://app.get-ly.com
- **Features:** All 97+ modules + 16 Godmode systems

---

## 🚀 HOW TO SEED DEMO DATA

### Option 1: Via Railway Environment (Recommended)
```bash
# SSH into Railway environment
railway shell

# Navigate to backend
cd /app/backend

# Install dependencies if needed
npm install

# Run from project root
cd /app
SUPABASE_URL=$SUPABASE_URL SUPABASE_SERVICE_ROLE_KEY=$SUPABASE_SERVICE_ROLE_KEY node scripts/seed-demo-data.js
```

### Option 2: Via Local Development
```bash
# Set environment variables
export SUPABASE_URL="your-supabase-url"
export SUPABASE_SERVICE_ROLE_KEY="your-service-role-key"

# Run seed script
cd D:\multi-saas-production
node scripts/seed-demo-data.js
```

### Option 3: Vercel Environment Variables
The seed script can be executed via Vercel's backend environment:
1. Add `/api/seed` endpoint to backend
2. Call via: `POST https://api.get-ly.com/api/seed`

### Option 4: Supabase Dashboard Manual
Create records directly in Supabase Console:
1. Navigate to Supabase dashboard
2. Select Get-ly project
3. Create records in tables:
   - `tenants`
   - `projects`
   - `inventory_items`
   - `team_members`
   - `general_ledger`

---

## 📊 DATA TO BE CREATED

### Demo Company
```
Name: Demo Company
Country: US
Timezone: America/New_York
Industry: Technology
Size: Large
```

### 10 Sample Projects
- Q1 2027 Revenue Growth Initiative (Planning)
- Digital Transformation Project (In Progress)
- Customer Experience Overhaul (Planning)
- Supply Chain Optimization (In Progress)
- HR System Modernization (Completed)
- Security Infrastructure Upgrade (Planning)
- Mobile App Development (In Progress)
- AI Integration Phase 1 (Planning)
- Data Analytics Platform (In Progress)
- Field Service Automation (Completed)

**Budget Range:** $50K - $500K per project
**Timeline:** Nov 2026 - Jan 2027

### 20 Inventory Items
**Categories:** Electronics, Software, Services, Hardware, Consulting, Support

**Sample Items:**
- SKU-000001: Electronics Item (Qty: 150-500 units)
- SKU-000002: Software Item (Qty: 100-800 units)
- SKU-000003: Services Item (Qty: 50-200 units)
- ... (20 total items)

**Price Range:** $10 - $1,500 per unit

### 10 Team Members
| Name | Email | Role | Department | Hire Date |
|------|-------|------|------------|-----------|
| Alice Johnson | alice@demo.get-ly.com | CEO | Executive | 2024 |
| Bob Smith | bob@demo.get-ly.com | CTO | Technology | 2024 |
| Carol Davis | carol@demo.get-ly.com | CFO | Finance | 2024 |
| David Wilson | david@demo.get-ly.com | VP Sales | Sales | 2024 |
| Emma Brown | emma@demo.get-ly.com | HR Manager | Human Resources | 2024 |
| Frank Miller | frank@demo.get-ly.com | Operations Manager | Operations | 2024 |
| Grace Taylor | grace@demo.get-ly.com | Product Manager | Product | 2024 |
| Henry Anderson | henry@demo.get-ly.com | Developer | Technology | 2024 |
| Iris Martinez | iris@demo.get-ly.com | Sales Rep | Sales | 2024 |
| Jack Lee | jack@demo.get-ly.com | Support Lead | Support | 2024 |

### 6 Financial Accounts
| Account Code | Account Name | Type | Balance |
|-------------|-------------|------|---------|
| 1000 | Cash | Asset | Variable |
| 1200 | Accounts Receivable | Asset | Variable |
| 2000 | Accounts Payable | Liability | Variable |
| 3000 | Revenue | Income | Variable |
| 4000 | Cost of Goods Sold | Expense | Variable |
| 5000 | Operating Expenses | Expense | Variable |

---

## ✅ POST-SEEDING VERIFICATION

After running the seed script, verify:

```bash
# Check Demo Company created
curl https://api.get-ly.com/api/admin/check-demo-company \
  -H "Authorization: Bearer [token]"

# Check projects
curl https://api.get-ly.com/api/admin/projects \
  -H "Authorization: Bearer [token]"

# Check inventory
curl https://api.get-ly.com/api/admin/inventory \
  -H "Authorization: Bearer [token]"

# Check team members
curl https://api.get-ly.com/api/admin/team \
  -H "Authorization: Bearer [token]"
```

---

## 🔄 AUTOMATED ALTERNATIVES

### Via Backend API Endpoint
Add this endpoint to `backend/server.js`:

```javascript
app.post('/api/admin/seed-full', express.json(), async (req, res) => {
  // Check admin key
  const adminKey = process.env.ADMIN_SEED_KEY;
  if (adminKey && req.headers['x-admin-key'] !== adminKey) {
    return res.status(403).json({ error: 'Admin key required' });
  }

  try {
    // Execute seed-demo-data.js logic
    // Return results
    res.json({ success: true, message: 'Demo data seeded' });
  } catch (error) {
    res.status(500).json({ error: error.message });
  }
});
```

Then call:
```bash
curl -X POST https://api.get-ly.com/api/admin/seed-full \
  -H "X-Admin-Key: your-admin-key" \
  -H "Content-Type: application/json"
```

### Via Scheduled Job
Create a cron job in Supabase Edge Functions:

```sql
CREATE EXTENSION IF NOT EXISTS pg_net;

SELECT
  net.http_post(
    url:='https://api.get-ly.com/api/admin/seed-full',
    headers:='{"X-Admin-Key": "secret-key"}'::jsonb,
    timeout_ms:=30000
  ) as request_id;
```

---

## 📋 CHECKLIST

- [x] Seed script created (`seed-demo-data.js`)
- [x] Login page deployed and live
- [x] Demo account exists (`demo@get-ly.com`)
- [x] All 16 Godmode systems configured
- [x] All 97+ modules listed
- [x] Frontend ready (Vercel)
- [x] Backend ready (Railway)
- [x] Database ready (Supabase)
- [ ] Demo data seeded in production
- [ ] Data verified in demo account
- [ ] Demo flows tested end-to-end

---

## 🎓 AVAILABLE MODULES FOR DEMO

### 16 Godmode Systems
All 16 Godmode systems are ready to demonstrate with the demo account:
- Inventory Godmode
- HCOS Godmode
- HELP Godmode
- Security OS
- Autonomous Network
- Developer API
- APE Projects
- Godmode POS
- HR AI Recruiter
- Social Media Module
- Document AI
- Supply Chain
- Tax OS
- Field Service
- Governance OS
- Template Revenue OS

### 97+ Modules by Category
Finance, HR, Operations, Sales, Marketing, Analytics, Communication, Data, Security, Compliance, Integration, Retail, Admin, Web, AI, Monitoring, Calendar, Projects, Support, Legal, Education

---

## 🚀 EXECUTION STATUS

**Last Updated:** 2026-11-27  
**Infrastructure:** ✅ READY  
**Demo Account:** ✅ PRODUCTION ACTIVE  
**Seeding Script:** ✅ CREATED  
**Next Step:** Execute seed script via Railway

**Timeline:** Execute within 24 hours for complete demo setup

---

Generated: 2026-11-27 | Get-ly Platform

