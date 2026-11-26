# Northwind Supplies (Demo): test data from the 2026-11-20 audit

Company: Northwind Supplies (Demo), tenant 57ac5e69-0b2e-45da-98b1-fb99e77f1d74. Nothing below has been posted to the books.

## A. Audit-script records ("QA Audit …", "Northwind QA audit entry …"), about 120 rows in 114 tables, all safe to delete

One row per table unless noted:
- **Accounting:** draft bill BILL-0008 (no journal entries), GL account QA-1005 (no journal lines), customer "QA Audit name 557" (no invoices), vendor "QA Audit name 690" (no bills), tax rate, cost centre, budget, book, fixed asset, recurring invoice, purchase order, fund, grant and grant budget line, donor, disclosure text, FP&A plan, reinsurance treaty, public-sector appropriation, capital project, permit type, tender
- **CRM:** 2 contacts, a company, a deal, a lead, an automation, a sequence with 1 step
- **Inventory:** item "QA Audit name 1000" (QA-1999), location "QA Audit eg 1019", van "QA Audit eg 1029", HS code, letter of credit, quality table
- **HR and learning:** an HR job, a review cycle, a compensation row, a learning path, a school class, an exam and a bus route
- **Projects, field, manufacturing:** a project, a time entry, a change order, an RFI, a BOQ line, crop cycle and activity, a vessel, a media cost; 2 field jobs, an agreement, an aircraft, a job type, an estimate (to "Harbor Freight Partners"); a BOM, an MFG order, a work centre, a QC point, a maintenance request, a job-work order, a configurator product and option, a price formula, a mining stockpile, an oil & gas JV, a resources site
- **Sales and shop:** a sales channel, a car-wash extra, a menu modifier group with 2 options, a billing plan, a coupon (QA-2379), a rental item, a marketplace order, registration and seller, a contract, a contract template, a price book, a revenue contract, a performance obligation, an SSP row
- **Marketing, chat, social:** content item, experience, WhatsApp consent; a canned reply, a ticket; a social inbox item
- **Scheduler, GRC, other:** clinic patient, day off, funeral package, ward, hotel property; audit, board and board member, compliance control, entity, key date, policy document, carbon activity; 2 IoT devices, an analytics dashboard and a report schedule, a signer, a procurement request, a workforce contractor and engagement, an industry record

## B. Hand-test records from the end-to-end tests (realistic names)

- Customer **Brightwater Café Ltd** with draft invoice ($414.40), "Loyalty tier = Gold", and shop order #1013 (pickup, unpaid) from Priya Shah
- Custom field **Loyalty tier** (shown in the customer list)
- Benefits: plan **Aetna Open Access Silver**, window "2027 open enrolment", the approved Family enrolment, dependant Jordan Rivera
- Succession: key role **Head of Warehouse Operations** with successor Amelia Hart
- Email inbox: 2 threads from Dana Ortiz (damaged order, damage list with 2 attachments), inbox settings support@northwind-demo.test
- Vehicles: Ford Transit OR-7KX-412, Honda Accord stock #1, Tesla OR-219-KTM; US Treasury 2030 holding; commission rule 5%; course "Forklift safety refresher"; supplier return RTV-0002; IoT area "Portland main depot"; reading 391 MWh; partner Cascade Office Solutions; trust account "Client trust account – Oregon"; usage 6 bags for Bluebird Cafés; service "Espresso machine service visit"; cancelled stock count 1

## C. Needs a decision

- **Amelia Hart:** an employee the audit script created with a $4.96 salary. It's **linked to the demo@get-ly.com login**, so it's what that login sees as "my" employee record (My benefits, enrolment, succession). Deleting it unlinks the login from HR self-service.
- **"AI-native ERP with 54 modules…"** (item AI-516957): not from this audit, probably an older import. It may be intentional.

## D. Keep

- **accounting.audit_log** (11 rows): the audit trail of what was done. Never delete.

## Done 2026-11-20 (group A only, as approved)

Deleted 117 rows: 116 rows across 113 tables in one transaction with no failures, plus the empty van location
"Van: QA Audit eg 1029". Kept on purpose: accounting.audit_log (now 21 rows, including these deletions),
Amelia Hart's compensation row and job title (group C), and 2 "QA audits" industry records that came from
another session's industry-screen tests. Groups B and C are untouched.

## Amelia Hart fixed 2026-11-20

The audit script had set her start and leaving dates to the same day (2026-11-27), an annual salary of $1,250,
the title "QA Audit job 960", a test email and a test pay note. Now: Operations Coordinator reporting to Alex
Rivera, started 2025-06-02, no leaving date, $58,000 a year, amelia.hart@northwind.example, note cleared.
November pay (checked in a rolled-back draft run): gross $4,833.33, Family benefit $240.00 taken off,
company benefit $690.00, net $4,593.33. Still linked to the demo@get-ly.com login.

## "AI-native ERP" item fixed 2026-11-20

Source: the AI Setup Assistant (accounting.ai_install, migration 189) ran twice for Northwind on 2026-11-12
using Get-ly's own website, so it installed Get-ly's features as Northwind "products" and Get-ly's
competitors as Northwind CRM companies. Removed item AI-516957 through accounting.undo_install_change, after
deleting its only reference: an empty line in the cancelled test stock count. Still installed, waiting on
the owner: 9 items (AI-DEFA77, AI-32E574, AI-B1759F, AI-FA232A, AI-FCA458, AI-CF6660, AI-437602, AI-6B4A88,
AI-E412BE) and 4 competitor companies (ERPClaw, Campfire, Odoo, Zoho One). All 9 items have zero stock.
Owner approved; all 13 undone the same way on 2026-11-20 (9 items, 4 competitor companies). No AI-install records left open in Northwind.
