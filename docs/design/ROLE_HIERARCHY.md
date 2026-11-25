# Get-ly ERP: 11-Role Hierarchy & Permission Matrix

## Role Hierarchy (Inheritance Tree)

```
Super Admin (root, no inheritance)
├── Company Owner
│   ├── Manager/Approver
│   │   ├── Employee
│   │   ├── Compliance Officer
│   │   └── Field Supervisor
│   ├── Quality Inspector
│   └── Contractor/Temp
├── Vendor Portal (external, no inheritance)
├── Customer Portal (external, no inheritance)
└── External API (service, no inheritance)
```

## Role Definitions

| Role | Type | Purpose | Scope | Key Feature |
|------|------|---------|-------|-------------|
| **Super Admin** | System | Full platform control, billing, tenant mgmt | All companies | God-mode access |
| **Company Owner** | Internal | P&L owner, budget authority, user mgmt | 1 company | Can create/invite users |
| **Manager/Approver** | Internal | Operational lead, approval gates ($10k+) | Department | Financial authority |
| **Employee** | Internal | Day-to-day work, record creation | Assigned | Standard CRUD |
| **Compliance Officer** | Internal | Audit, signed records, photo evidence | Company-wide | View-only + sign-off |
| **Field Supervisor** | Internal | Remote teams, geolocation, timesheets | Field region | Location-based access |
| **Quality Inspector** | Internal | Specs, photos, batch approval, sign-off | QA department | Inspection authority |
| **Contractor/Temp** | Internal | Limited time, specific tasks, no approval | Project/task | Time-expiring access |
| **Vendor Portal** | External | View orders, shipments, invoices | Vendor company | B2B read-only |
| **Customer Portal** | External | Track orders, pay invoices, download docs | Customer company | B2B self-service |
| **External API** | Service | Integrations, webhooks, headless access | Configured scope | Token-based |

## Permission Matrix (Core Modules)

### Accounting Module

| Resource | Super Admin | Owner | Manager | Employee | Compliance | Field Sup | Inspector | Contractor | Vendor | Customer | API |
|----------|:-----------:|:-----:|:-------:|:--------:|:----------:|:---------:|:---------:|:----------:|:------:|:--------:|:---:|
| GL Chart | R/W | R | R | — | R | — | — | — | — | — | — |
| GL Entries | R/W | R/W* | R/W* | R/W | R | — | — | — | — | — | R |
| AR Invoices | R/W | R/W* | R/W* | R/W | R | — | — | — | R | R | R |
| AR Payments | R/W | R/W* | R/W* | R/W | R | — | — | — | — | R | R |
| AP Invoices | R/W | R/W* | R/W* | R/W | R | — | — | — | R | — | R |
| AP Payments | R/W | R/W* | R/W* | R/W | R | — | — | — | — | — | R |
| Reconciliation | R/W | R/W | R/W | — | R/W | — | — | — | — | — | — |
| Reports | R/W | R/W | R | R | R/W | — | — | — | — | — | R |

### Sales Module

| Resource | Super Admin | Owner | Manager | Employee | Compliance | Field Sup | Inspector | Contractor | Vendor | Customer | API |
|----------|:-----------:|:-----:|:-------:|:--------:|:----------:|:---------:|:---------:|:----------:|:------:|:--------:|:---:|
| Quotes | R/W | R/W* | R/W* | R/W | R | R | — | R | — | R | R |
| Orders | R/W | R/W* | R/W* | R/W | R | R | — | — | R | R | R |
| Invoices | R/W | R/W* | R/W* | R/W | R | — | — | — | R | R | R |
| Shipments | R/W | R/W* | R/W* | R/W | R | R | — | — | R | R | R |
| Returns | R/W | R/W* | R/W* | R/W | R | — | — | — | — | R | R |
| Approval Gate ($10k) | R/W | R/W | ✓ | — | — | — | — | — | — | — | — |
| Approval Gate ($100k) | R/W | ✓ | — | — | — | — | — | — | — | — | — |

### Inventory Module

| Resource | Super Admin | Owner | Manager | Employee | Compliance | Field Sup | Inspector | Contractor | Vendor | Customer | API |
|----------|:-----------:|:-----:|:-------:|:--------:|:----------:|:---------:|:---------:|:----------:|:------:|:--------:|:---:|
| Stock Levels | R/W | R | R | R | R | — | — | — | R | — | R |
| Stock Moves | R/W | R/W* | R/W* | R/W | R | R | — | R | — | — | R |
| Batch Records | R/W | R/W | R/W | R/W | R/✓ | — | ✓ | — | — | — | — |
| Quality Hold | R/W | R/W | R/W | — | R/✓ | — | ✓ | — | — | — | — |
| Photos/Evidence | R/W | R | R | R/W | R | R | R/W | R/W | — | — | R |
| Counts | R/W | R/W* | R/W* | R/W | R | — | — | — | — | — | R |

### HR Module

| Resource | Super Admin | Owner | Manager | Employee | Compliance | Field Sup | Inspector | Contractor | Vendor | Customer | API |
|----------|:-----------:|:-----:|:-------:|:--------:|:----------:|:---------:|:---------:|:----------:|:------:|:--------:|:---:|
| Employee Records | R/W | R/W | R/W | R (self) | R | R (team) | — | — | — | — | — |
| Payroll | R/W | R/W* | R/W* | — | R | — | — | — | — | — | R |
| Leave Requests | R/W | R/W* | R/W* | R/W | R | R/W (self) | R/W (self) | R/W (self) | — | — | R |
| Timesheets | R/W | R | R* (approve) | R/W (self) | R | R (geo-verify) | — | R/W (self) | — | — | R |
| Attendance | R/W | R | R (team) | R (self) | R | R (geo-verify) | — | R (self) | — | — | R |
| Compensation | R/W | R/W | — | R (self) | R | — | — | — | — | — | — |

### Manufacturing Module

| Resource | Super Admin | Owner | Manager | Employee | Compliance | Field Sup | Inspector | Contractor | Vendor | Customer | API |
|----------|:-----------:|:-----:|:-------:|:--------:|:----------:|:---------:|:---------:|:----------:|:------:|:--------:|:---:|
| BOM | R/W | R/W | R | R | R | — | R | — | R | — | R |
| Work Orders | R/W | R/W | R/W | R/W | R | — | — | R | — | — | R |
| Quality Specs | R/W | R/W | R | R | R | — | R | — | R | — | R |
| Batch Records | R/W | R/W | R/W | R/W | R | — | ✓ | — | — | — | — |
| Inspection Forms | R/W | R/W | R | R/W | R | — | R/W | — | — | — | R |
| Photos/Defects | R/W | R | R | R/W | R | — | R/W | R/W | — | — | R |
| Signed Records | R/W | R/W | R/W | R/W | R/✓ | — | ✓ | — | — | — | — |

### Field Service Module

| Resource | Super Admin | Owner | Manager | Employee | Compliance | Field Sup | Inspector | Contractor | Vendor | Customer | API |
|----------|:-----------:|:-----:|:-------:|:--------:|:----------:|:---------:|:---------:|:----------:|:------:|:--------:|:---:|
| Service Orders | R/W | R/W | R/W | R | R | R (team) | — | R | — | R | R |
| Technician Route | R/W | R | R | R | — | R (geo-track) | — | R (geo-track) | — | — | R |
| Photos/Site | R/W | R | R | R/W | R | R | — | R/W | — | R | R |
| Time Tracking | R/W | R | R (verify) | R/W | R | R (verify) | — | R/W | — | — | R |
| Signed Delivery | R/W | R/W | R/W | R/W | R | — | — | — | — | R | R |
| GPS Location | R/W | R | R (team) | — | — | R (verify) | — | — | — | — | R |
| Expense Claims | R/W | R/W | R/W* (approve) | R/W | R | R/W | — | R/W | — | — | R |

## Permission Symbols

- **R** = Read
- **W** = Write
- **R/W** = Read and Write
- **✓** = Sign-off authority (creates audit trail)
- **R/W\*** = Can only approve own entries (need Manager signature for >$10k)
- **—** = No access
- **R (self)** = Can only view/edit own records
- **R (team)** = Can view team records; R/W (team) = manage team
- **R (geo-verify)** = Read with geolocation verification
- **R/W (geo-track)** = Full access with geolocation tracking

## Special Rules by Role

### Manager/Approver
- Approval gates: $1–$10k autonomous, $10k–$100k needs Owner signature
- Can see team's work, cannot edit without audit trail
- Can create/delete Contractors (temporary team members)
- Can approve Leave, Timesheets, Expense Claims
- Cannot delete historical records (Compliance Officer audits only)

### Compliance Officer
- **View-only** to all financial and operational records
- **Can** sign/certify batches, records, compliance documents
- **Can** export audit logs, create compliance reports
- **Cannot** create or delete transactions
- **Can** flag records for investigation (creates task for Owner/Manager)

### Quality Inspector
- **Full R/W** on inspection forms, batch records, quality specs
- **Can** sign-off on batches (creates audit trail with timestamp/location)
- **Can** place quality hold on inventory
- **Cannot** bypass holds or override specs
- **Can** attach photos/evidence with metadata (GPS, time, photo hash)

### Field Supervisor
- **Geolocation required** for all timesheets, work orders, signatures
- **Can** see team's real-time location (map view)
- **Can** approve team's time, routes, expenses up to $5k
- **Cannot** pay employees (Manager/Owner only)
- **Can** create work orders and assign to field teams

### Contractor/Temp
- **Time-bound access** (auto-revokes on end date)
- **Task-scoped** (can only see assigned project/tasks)
- **Cannot** view financials, payroll, company data
- **Cannot** invite other users
- **Can** submit timesheets, expense claims, photos
- **Can** view own records only

### Vendor Portal
- **View-only**: their quotes, POs, shipments, invoices
- **Cannot** modify orders (Company/Manager can)
- **Can** upload delivery photos, sign receipts
- **Can** view their AR balance, payment terms
- **Cannot** see pricing of other products/vendors

### Customer Portal
- **View-only**: their quotes, orders, shipments, invoices
- **Can** submit payments via portal
- **Can** download invoices, packing slips, tracking
- **Can** view return/refund status
- **Cannot** see pricing of other items/customers

### External API
- **Token-based** authentication (Bearer token)
- **Scope-limited** (configured per integration)
- **Webhook-only** (listening to events, not writing)
- **Rate-limited** (100 req/min per integration)
- **Cannot** access sensitive fields (SSN, passwords, auth tokens)

## Data Isolation Rules

| Role | Can see data from | Isolation level |
|------|-------------------|-----------------|
| Super Admin | All companies, all users | None (god-mode) |
| Company Owner | 1 company, all users in company | Company-level |
| Manager | 1 company, assigned teams | Company + Team |
| Employee | 1 company, own + team records | Company + Team |
| Compliance Officer | 1 company, audit-trail only | Company-level (read-only) |
| Field Supervisor | 1 company, assigned field team | Company + Team + Geo-region |
| Quality Inspector | 1 company, production/QA areas | Company + Department |
| Contractor | 1 company, assigned project | Company + Project + Time-limited |
| Vendor Portal | 1 company, their orders only | Vendor-only records |
| Customer Portal | 1 company, their orders only | Customer-only records |
| External API | Configured scope | Token-limited scope |

## Implementation Checklist

- [ ] Database schema: roles, permissions, role_permissions junction table
- [ ] Row-level security (RLS) policies in Supabase per role
- [ ] Role assignment UI in Company Owner dashboard
- [ ] Audit logging: who-did-what-when for sensitive operations
- [ ] Geolocation verification for Field Supervisor & field teams
- [ ] Time-expiry automation for Contractors
- [ ] Signed record certification (timestamp, location, photo hash)
- [ ] API token scope configuration
- [ ] Portal user invitation flow
- [ ] Approval gate enforcement at transaction level
- [ ] Compliance report generator
