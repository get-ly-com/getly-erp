# Custom Fields, Reports & Company Branding System

## 🎯 Overview

**Hyper-flexible custom fields + personalized reporting** for all 97 ERP modules with industry-specific defaults and complete company branding.

---

## 📋 CUSTOM FIELDS SYSTEM

### Scope: ALL 97 Modules
- Extend **ANY** entity with custom fields
- **10 field types**: Text, Number, Date, Currency, Percent, Select, Multi-select, Checkbox, Email, URL, Phone
- **10+ configuration options** per field:
  - Required/Optional
  - Searchable & Sortable
  - Show in List/Detail/Form
  - Conditional Visibility (by role, department, etc.)
  - Default Values
  - Validation Rules
  - Help Text

### Field Customization Per Module
```
Accounting:
  - Invoices, Bills, Journals, Customers, Vendors, GL Accounts

HR & Payroll:
  - Employees, Payroll, Attendance, Appraisals, Leave

Inventory:
  - Items, Locations, Stock, Purchase Orders, Stock Counts

CRM:
  - Contacts, Leads, Companies, Deals, Activities

Shop & Orders:
  - Orders, Customers, Products, Promotions, Reviews

Manufacturing:
  - BOMs, Production Orders, Work Centers, Quality

Projects:
  - Projects, Tasks, Resources, Milestones, Budgets

Field Service:
  - Jobs, Technicians, Vehicles, Schedules, Invoices

Revenue:
  - Subscriptions, Contracts, Invoices, Recognition

Learning:
  - Courses, Students, Lessons, Quizzes, Certifications

... and 87 more modules
```

---

## 📊 CUSTOM REPORT BUILDER

### Flexible Report Creation
1. **Choose Data Source** (any of 97 modules)
2. **Select Columns** (auto-populated from module + custom fields)
3. **Apply Filters** (equals, contains, greater than, in range, etc.)
4. **Group & Aggregate**:
   - Group by any field
   - Calculate subtotals
   - SUM, COUNT, AVG, MIN, MAX
5. **Configure Presentation**:
   - Column widths & formatting
   - Conditional formatting (color by value range)
   - Totals & subtotals
   - Charts (pie, bar, line, scatter)
6. **Save & Schedule**:
   - Save for reuse
   - Share with roles/users
   - Email on schedule (daily, weekly, monthly)
   - Export as PDF or Excel

### Advanced Report Features
- **Multi-level grouping** (group by customer, then by region)
- **Custom calculations** (formulas like `(amount - cost) / amount * 100`)
- **Conditional formatting** (red for negative, green for positive)
- **Charts within reports** (pie charts, bar graphs, trend lines)
- **Report distribution** (email, print, web, export)
- **Scheduled reports** (auto-generate and email)
- **Report history** (save previous runs for comparison)

---

## 🏆 TOP 10 INDUSTRY-SPECIFIC REPORTS

**Pre-configured for all 1,350 industries. Auto-apply on company creation.**

### RETAIL (Top 10)
1. Daily Sales Summary
2. Sales by Product Category
3. Customer Lifetime Value
4. Inventory Stock Report
5. Supplier Performance
6. Monthly Profit & Loss
7. Cash Flow Analysis
8. Sales by Location
9. Staff Productivity
10. Return & Refund Analysis

### MANUFACTURING (Top 10)
1. Production Schedule Tracker
2. Bill of Materials Variance
3. Work Center Efficiency
4. Quality Control Summary
5. Cost of Production
6. Inventory Movement
7. Equipment Maintenance Log
8. Sales Order Fulfillment
9. Supplier Reliability
10. Production Forecasting

### SAAS (Top 10)
1. Monthly Recurring Revenue
2. Customer Acquisition Cost
3. Churn Analysis
4. Feature Usage Analytics
5. Trial to Paid Conversion
6. Pricing & Plan Analysis
7. Support Ticket Volume
8. Runway & Burn Rate
9. Team Capacity & Hiring
10. Net Dollar Retention

### HEALTHCARE (Top 10)
1. Patient Census Report
2. Revenue by Department
3. Insurance Claims Status
4. Appointment Scheduling
5. Medication Inventory
6. Staff Utilization
7. Patient Outcomes
8. Lab & Imaging Orders
9. Patient Satisfaction
10. Operating Cost Analysis

### FINANCE, HOSPITALITY, EDUCATION, LEGAL, REAL ESTATE, INSURANCE
**Each with 10 pre-configured reports tailored to their specific needs**

---

## 🎨 COMPANY BRANDING & PERSONALIZATION

### Brand Settings
- **Company Logo** - Upload and display on all reports
- **Primary Color** - Main brand color (default: #3B82F6)
- **Secondary Color** - Supporting brand color (default: #1F2937)
- **Accent Color** - Highlight color (default: #10B981)
- **Font Family** - Custom font (default: Inter, sans-serif)
- **Report Footer** - Custom footer text on every page
- **Header/Footer Layout** - Left/center/right positioning

### Report Personalization
✓ Brand colors on report headers
✓ Company logo on every page
✓ Custom footer with company details
✓ Watermarks (Draft, Confidential, etc.)
✓ Custom fonts & styling
✓ Page headers/footers with page numbers
✓ Custom report titles & descriptions
✓ Date formatting per region
✓ Currency formatting per region

### Export Formats
- PDF with branding
- Excel with company colors
- HTML with responsive design
- Print-optimized layouts

---

## 🗄️ DATABASE SCHEMA

### Tables
```sql
accounting.company_branding
  - logo_url, primary_color, secondary_color, accent_color
  - font_family, report_footer_text
  - created_at, updated_at

core.module_custom_fields
  - tenant_id, module_name, entity_type
  - field_name, field_type, field_label
  - is_required, is_searchable, is_sortable
  - show_in_list, show_in_detail, show_in_form
  - default_value, field_options (JSON)
  - visibility_rule (JSON for conditional display)

reports.custom_reports
  - tenant_id, report_name, report_type
  - source_module, source_table
  - columns[], filters[], group_by[], sort_by[]
  - totals[], subtotals[], custom_calculations[]
  - format_settings, conditional_formatting, chart_config
  - is_public, shared_with[], schedule
  - email_recipients[], created_by

reports.report_templates
  - industry_id, industry_name
  - report_name, report_type
  - template_config (complete report definition)
  - is_default, sort_order

reports.report_runs
  - tenant_id, report_id, generated_by
  - report_data (cached JSON), row_count, total_pages
  - generated_at, expires_at

reports.report_distributions
  - tenant_id, report_id
  - distribution_method (email, print, export, web)
  - recipient, sent_at, status
```

---

## 🔐 Security & Access Control

### Row Level Security (RLS)
- All tables have tenant isolation via RLS policies
- Users can only see/edit their company's data
- Role-based visibility rules on custom fields
- Shared report access per role/user/department

### Permissions
- Create custom reports: authenticated users
- Edit custom fields: admin/manager role
- View reports: member of company
- Schedule distribution: admin only

---

## 🚀 API FUNCTIONS

```sql
-- Get company branding (cached)
accounting.get_company_branding(p_tenant uuid)

-- Save/update branding
accounting.save_company_branding(p_tenant uuid, p_branding jsonb)

-- Add custom field to any module
core.add_custom_field(p_tenant uuid, p_module text, p_entity text, p_config jsonb)

-- Create custom report
reports.create_custom_report(p_tenant uuid, p_config jsonb)

-- Get industry template reports
reports.get_industry_templates(p_industry text)

-- Apply industry templates to company
reports.apply_industry_templates(p_tenant uuid, p_industry text)
```

---

## 📱 Frontend Pages

### `/saas/setup/custom-fields-all`
- Manage custom fields for all 97 modules
- Select module → select entity → add fields
- Configure field type, validation, visibility

### `/saas/setup/company-branding`
- Upload logo, choose colors
- Preview reports with branding
- Configure fonts, footer text
- Save branding template

### `/saas/reports/builder`
- Drag-and-drop report builder
- Choose data source (97 modules)
- Select columns, apply filters
- Configure grouping, calculations
- Preview and save

### `/saas/reports`
- List of custom reports
- Pre-loaded industry templates
- Run/view/export reports
- Schedule distribution

---

## ✨ Capabilities Summary

### For All Users
- ✓ View pre-configured industry reports
- ✓ Run & export reports
- ✓ See company branding on reports

### For Managers
- ✓ Create custom reports
- ✓ Add custom fields to modules
- ✓ Share reports with team

### For Admins
- ✓ Full customization of fields & reports
- ✓ Set company branding
- ✓ Configure report scheduling
- ✓ Set up industry templates
- ✓ Control field visibility by role

---

## 🎯 Real-World Examples

### Example 1: Retail Manager Creating Custom Report
1. Create report: "Top 10 Products by Region"
2. Source: Shop > Orders module
3. Columns: Product name, Region, Total Sales, Units, Profit Margin
4. Group by: Region → Product
5. Add custom calculation: Profit Margin % = (Revenue - Cost) / Revenue * 100
6. Conditional formatting: Red if margin < 10%
7. Add chart: Pie chart of products by sales
8. Schedule: Weekly email to store managers

### Example 2: Custom Field for Retail
1. Module: Shop > Customer
2. Add field: "Loyalty Tier" (Type: Select)
3. Choices: Bronze, Silver, Gold, Platinum
4. Show in: List, Form, Detail
5. Visibility: Only for sales staff
6. Default: Bronze
7. Use in reports: Filter by tier, segment analysis

### Example 3: Manufacturing Cost Analysis
1. Apply industry template: "Cost of Production"
2. Auto-loads: Material cost, Labor cost, Overhead, Unit cost
3. Add custom field: "Quality Grade" (A, B, C)
4. Create report: Cost by quality grade
5. Add calculation: Cost variance % vs standard
6. Conditional formatting: Highlight variances > 5%

---

## 📈 Expected Impact

- **Report Creation Time**: From hours to minutes
- **Custom Insights**: Any question answerable without code
- **Personalization**: 100% branded reports per company
- **Industry-Specific**: Day-1 value with pre-configured templates
- **Data-Driven Decisions**: Custom KPIs and metrics
- **Scalability**: Works across all 97 modules and 1,350 industries

---

## 🔄 Migration & Deployment

**Migrations**:
- `836-custom-reports-branding.sql` - Core schema & functions
- `837-industry-report-templates.sql` - Industry defaults

**Frontend Components**:
- `/saas/setup/custom-fields-all.tsx` - All 97 modules
- `/saas/setup/company-branding.tsx` - Branding settings
- `/saas/reports/builder.tsx` - Report builder

**Status**: ✅ Ready for deployment
