# Five company-wide registers (2026-11-20)

Build inside the one ERP (multi-saas-production, Next.js pages router + Supabase project tgnlwebvbuppafytztym).
Never a separate app. Copy the patterns of the closest existing page exactly:

- Governance pages: frontend/pages/saas/governance/policies.tsx and privacy.tsx (GovKit: GovPage, Stat, Pill,
  ListFilter, useRpc -> rpc('grc', name, params), Drawer, Modal, EmptyState, toast, useSubmit, governance.module.css).
  DB side: grc schema, see supabase-migration-068-grc.sql (grc.policies, grc.save_policy, grc.delete_record, the tenant
  and member/manager gates used there). Follow the same SECURITY DEFINER + SET search_path = '' + gate style.
- HR pages: frontend/pages/saas/hr/attendance.tsx, leave.tsx, components/HrNav.tsx and the hr schema migrations.
- Permissions (Access Brain): write gates call access.check/access.gate via the module gate functions. After adding
  tables run `SELECT access.apply_view_policies(); SELECT access.apply_own_policies();`. Keep RLS on every new table.
- Plain sentence-case copy, no em dashes, the same tone as policies.tsx. Mobile friendly like other pages.

Each builder:
1. Writes ONE migration file supabase-migration-<its number>-<slug>.sql at the repo root (tables, RLS, RPCs, a
   delete path, and for the list RPC a people list like grc.policies returns).
2. Applies it to production with the Supabase apply_migration tool (project tgnlwebvbuppafytztym), then runs the
   access policy refresh above.
3. Tests every RPC as the QA tenant admin inside a DO block that ends with RAISE EXCEPTION 'RESULT ...' so it rolls back:
   tenant 36690c5e-9297-452e-af53-3d8031901a92, user c2d785cc-b4aa-4804-ad75-ee14432bd73b (set request.jwt.claims and
   request.jwt.claim.sub with set_config(..., true)). Never touch demo@get-ly.com or real tenants. Leave no rows behind.
4. Writes its page(s) under frontend/pages/saas/... Do NOT edit any *Nav.tsx file, lib/nav.ts or other builders' files;
   report the nav entry (group, name, path) to add instead.
5. Type-checks only its own files: `cd frontend && npx tsc --noEmit -p . 2>&1 | grep -E "<your file names>"` and fixes
   every error in them. Do not run next build, do not commit, do not deploy.
Report: migration file, tables, RPCs, test results, page paths, nav entries.

## Round 2 (2026-11-20): four more screens
Migration numbers: other sessions also use the 80x range, so use ONLY your assigned number (811-814). Before writing,
run `ls supabase-migration-<n>-*` to make sure it is still free; if it is taken, use the next free number above 814 and say so.
- 811 risk register: grc.risks, grc.risk_controls and grc.risk_actions ALREADY EXIST (no RPCs, no page). Inspect them
  (columns, constraints, existing rows) and extend them with ALTER TABLE only; keep every existing column, because
  migration 203 (agents) reads grc.risks (status, owner_id, next_review_on). Page: /saas/governance/risks.
- 812 incident log: grc.incidents and grc.incident_events ALREADY EXIST (incidents.risk_id links to grc.risks). Same rule.
  Page: /saas/governance/incidents. Do not touch hr.sg_incidents (guarding).
- 813 grievance and disciplinary cases: new hr tables. Private: only HR managers/admins and the case's investigator see a
  case; the employee sees only their own grievances. Page: /saas/hr/cases.
- 814 room and desk booking: new tables (rooms/desks, bookings with no double booking via an exclusion constraint or a
  check in the save RPC). Every member can book; managers set up spaces. Page: /saas/hr/spaces (HR nav, "Rooms and desks").

## Round 3 (2026-11-20): five workplace screens
Same rules as above. Assigned numbers 815-819; check `ls supabase-migration-<n>-*` first; if taken use the next free number
above 829 and say so. Each builder creates only its own files (its own CSS module if it needs one). Clean up every test row.
- 815 visitor sign-in: /saas/hr/visitors (HR nav "Visitors").
- 816 equipment issued to staff: /saas/hr/equipment (HR nav "Equipment").
- 817 internal IT and facilities requests: /saas/hr/requests (HR nav "Staff requests").
- 818 training matrix: /saas/hr/learning/matrix (HR nav "Training matrix"); reuse the existing learning tables.
- 819 records retention schedule: /saas/governance/retention (Governance nav, group with Privacy requests).

## Round 4 (2026-11-20): five more
Same rules. Assigned numbers 820-824 (check free first; else use the next free number above 834 and say so).
- 820 processing register + DPIAs: /saas/governance/processing (Governance nav, next to Privacy requests).
- 821 staff documents + right to work: /saas/hr/documents (HR nav "Staff documents").
- 822 staff surveys: /saas/hr/surveys (HR nav "Staff surveys"); look at marketing.surveys first and reuse if it fits.
- 823 overtime requests: /saas/hr/overtime (HR nav "Overtime"); do NOT edit attendance.tsx or payroll pages, report how
  approved hours should reach payroll and expose an RPC payroll can call.
- 824 safety risk assessments: /saas/governance/safety (Governance nav, group Risk and ethics).

## Round 5 (2026-11-20): ten more (queued after round 4)
Same rules. Assigned numbers 840-849 in the order below (check free first; else the next free above 860 and say so). Before building,
confirm the feature is not already partly built somewhere (search pages, components and DB); if it is, extend that
instead and report it.
- 825 proforma invoices (convert to invoice): accounting, page /saas/accounting/proforma.
- 826 customer invoice disputes (pause reminders, reason, resolution): /saas/accounting/disputes.
- 827 team calendar (leave, public holidays, birthdays, company events): /saas/hr/calendar.
- 828 staff loans register (instalments via payroll, balance): /saas/hr/loans; expose an RPC payroll can call, do not
  edit payroll pages.
- 829 job descriptions and role profiles: /saas/hr/roles.
- 830 1:1 check-ins: /saas/hr/one-to-ones.
- 831 exit interviews: /saas/hr/exit-interviews.
- 832 blanket purchase orders and call-offs: /saas/inventory/blanket-orders.
- 833 drop shipping (sale order -> supplier PO, ship direct, no stock movement): /saas/inventory/drop-ship.
- 834 zakat calculation (Saudi ZATCA / Pakistan): /saas/accounting/zakat; conservative, "check with your adviser" note.

## Round 6 (2026-11-20): ten more (queued after round 5)
Same rules. Assigned numbers 850-859 in the order below (check free first; else the next free above 870 and say so).
Before building, confirm the feature is not already partly built (search pages, components and DB); extend instead.
- 850 customer health score + NPS (usage, tickets, late payments, NPS survey): /saas/crm/health.
- 851 events and webinars (pages, registrations, tickets, reminders, check-in, follow-up): /saas/marketing/events.
- 852 route planning for field jobs and deliveries (order by area and time window per driver/tech): /saas/field/routes.
- 853 customer onboarding plans (post-sale handover checklist, owners, go-live, customer-visible progress): /saas/crm/onboarding.
- 854 rebates (supplier volume rebates + customer rebate deals, tiers, monthly accrual, claims): /saas/accounting/rebates.
- 855 click and collect (order online, pick up in store, ready message, pickup code, uncollected alerts): /saas/shop/click-collect.
- 856 sales territories (areas/account lists per rep, lead routing, targets by territory): /saas/crm/territories.
- 857 key account plans (goals, decision makers, opportunities, quarterly review): /saas/crm/account-plans.
- 858 warehouse put-away suggestions (bin by product, size, velocity): /saas/inventory/putaway.
- 859 ABC stock classification (by value/velocity, drives count frequency and reorder): /saas/inventory/abc.

## Gotcha (2026-11-20)
The live API runs with pg_safeupdate: any DELETE (even on a temp table) or UPDATE without a WHERE clause fails with
"DELETE requires a WHERE clause" when called from the app, but passes in execute_sql tests. Always write WHERE (use
WHERE true for temp tables). Zakat hit this (fixed in 849d).

## Round 7 (2026-11-20): connections, not new screens
Same rules (WHERE on every DELETE/UPDATE; migration numbers 860-869, check free first).
- 860 payroll hand-off: wire hr.overtime_for_payroll / overtime_mark_paid / overtime_release_run (migration 823) and
  hr.loans_for_payroll / loans_mark_deducted / loans_release_run (migration 843) into create_pay_run,
  recalculate_pay_run, void_pay_run and remove_pay_line, following the wiring plans written in those migrations' headers
  or reports. Payslip shows "Overtime" and "Staff loan repayment" lines. Watch the guarding double-pay risk.
- 861 small links and fixes: blanket order suggestion on frontend/pages/saas/inventory/requests.tsx (procure.blanket_for_items);
  accounting.followup_list excludes invoices on hold (accounting.invoice_on_hold); proforma Delete button on
  /saas/accounting/proforma/[id] (check confirm flow works); drop-ship cancel after PO approval (give POs a cancelled
  status or close them safely).

## Rounds 8-9 (2026-11-20): from the gap audits, built in parallel
Same rules (WHERE on every DELETE/UPDATE; check your migration number is free; never rebuild shared check constraints
from a fixed list, append only). Each builder owns ONLY the files named in its task; if it needs to change a file
another builder owns, report the change as a follow-up instead. Shared hot files: accounting/invoice/[id].tsx belongs
to builder 870 only; shop checkout/storefront belong to 873 only (click-and-collect 855 also changed checkout: read
its migration first and keep its behaviour); CommandPalette belongs to 889 only; AppShell belongs to 892 only.
- 870 branded document templates + real PDFs (invoice, quote, PO, receipt, payslip): logo, seller address, tax number,
  bank details, terms. Owns accounting/invoice/[id].tsx.
- 871 AR: one payment across many invoices, overpayments, credit on account, applying credit; late fees/interest on
  overdue invoices (874 merged here). Page /saas/accounting/receive-payment.
- 872 CRM email open/click/reply tracking, sequences stop on reply, inbox sync if the connectors allow.
- 873 storefront categories, search, product pages, customer order status + product bundles/kits (875 merged).
- 876 refer-a-friend for customers + affiliate links/clicks/conversions/payouts for partners.
- 877 store credit as a refund method; 878 retention offer in subscription cancel; 879 spend requests with approval.
- 880 blog/content publishing for SEO; 881 social listening (keyword/brand monitor).
- 882 HR personal profile (emergency contacts, DOB, address, nationality, gender optional) + self-service change
  requests; 886 people reports (headcount, joiners/leavers, turnover, absence, Bradford, tenure, pay gap with k>=5);
  891 kudos/recognition.
- 883 file attachments on core records (customers, suppliers, deals, quotes, POs, items, bills) via one shared component
  and a private bucket; NOT the invoice page (report as follow-up for 870).
- 885 company-wide audit trail (hr, crm, inventory, procure) + a viewer page /saas/setup/audit.
- 887 notification preferences (per type, channel, digest); 888 approvals inbox adds overtime, staff loans, quote
  approvals, contract approvals, access requests, rota claims; 889 global search covers employees, suppliers, bills,
  POs, projects, documents (owns CommandPalette).
- 890 supplier security reviews (questionnaires, SOC2/ISO reports, expiry, risk rating) in governance.
- 892 in-app product help for Get-ly users + public status page (owns AppShell help menu).
Migration numbers: each builder uses its own number above (870..892). Multi-language (Arabic/Urdu) is held for a final
round on its own because it touches every page.

## Round 10 (2026-11-20): operations audit gaps
Same rules. Numbers 893-900 (check free first; else the next free above 905 and say so).
- 893 inventory units of measure (buy by case, stock/sell by unit, conversions on PO/receipt/sale) + committed vs
  available stock (reserve on sales orders). Read migrations 855 (click and collect reservations) and 873 (bundles)
  and keep their behaviour; coordinate through the live function definitions.
- 894 project templates (start/copy a project) + recurring tasks.
- 895 field price book (flat-rate services and materials picked into estimates/jobs) + customer equipment at site with
  service history.
- 896 school: messages to parents (announcements, same-day absence alerts via existing SMS/email), end-of-year
  promotion/rollover, behaviour log, student health record (allergies, medication, nurse visits; private).
- 897 courier connection framework (rates, labels, tracking) with one provider in TEST mode only; manual fallback.
- 898 signed waivers/intake forms for studio and service bookings (reuse e-sign and clinic consent patterns).
- 899 construction submittals and drawings register (projects).
- 900 analytics threshold alerts ("tell me when margin < 30%") via bell/email.
Multi-language UI (Arabic/Urdu) is DROPPED by the founder (2026-11-21): English only for now.

## Round 11 (2026-11-21): follow-ups reported by earlier builders
Same rules. Numbers 901-909 (check free first).
- 901 (accounting/portal): invoice page (accounting/invoice/[id].tsx, 870 is done so it is free) gets a "Receive payment"
  link and the customer's credit on account (accounting.ar_customer, migration 871), and the Attachments component
  (add 'invoice' to core.attachments type check, core.attachment_record_tenant, core.attachment_module, see 883);
  branded customer-portal invoice via a portal-token branding function (870); proforma "Cancel" uses window.prompt,
  replace with an in-page dialog like Delete (861).
- 902 (platform/crm/hr): today.tsx labels and icons for approval kinds overtime, staff_loan, quote_discount, contract,
  access_request, rota_claim, spend_request (888); "Notification settings" link in the bell menu (887); lead and
  company forms send country, region, postcode, employees (856) incl. crm-service leadFields/companyFields
  whitelist (report that crm-service needs a Railway deploy); pay run page shows held overtime/loan items from
  hr.pay_runs.handoff (860); fix QA tenant 36690c5e PO lines stored as an object instead of an array (QA test data
  only, never touch Northwind or real tenants).

## Round 12 (2026-11-21): fresh audit gaps, built in parallel
Same rules (Gotcha: WHERE on every DELETE/UPDATE; append-only to shared check constraints; read live definitions with
pg_get_functiondef before replacing; check your migration number is free; English only). Numbers 910-922 in order.
Ownership (re-read a shared file right before editing it, keep edits minimal, small unique anchors):
- accounting/invoice/[id].tsx: 910 adds the email button; 917 adds the comments panel. Both minimal.
- accounting/index.tsx and bills.tsx list pages belong to 914 (bulk actions). 916 (recycle bin) must not edit them.
- Storefront.tsx / shop checkout belong to 913. 912 hooks shop emails with triggers on commerce.orders/shipments,
  never by editing shop_checkout.
- Email sending: 911 owns per-company sender identity. It must make the existing send paths (marketing.sends queue,
  reminders, receipts) use the company's verified domain automatically, so 910 and 912 just use the existing queues.
- 910 email invoices, quotes, statements, credit notes to customers; recurring auto-send really emails; remittance
  advice after payment runs.
- 911 per-company sending domain (verification, DKIM/SPF via the existing email provider, test mode only, no new
  paid accounts) + email preference centre with topics.
- 912 shop order confirmation + shipped emails; subscription emails (trial ending, renewal, payment failed, plan change).
- 913 shipping zones and rates; was/now sale prices with dates; pre-orders and back-in-stock alerts; wishlist.
- 914 recurring bills and journals; bulk actions on invoice and bill lists; SavedViews/BulkBar on HR people,
  inventory items, accounting bills lists.
- 915 leave policies: accrual, service-based entitlement, custom leave year, manual adjustments and time in lieu.
- 916 recycle bin: soft delete + restore for invoices, bills, customers, suppliers, items, deals (new page
  /saas/setup/recycle-bin; change the delete RPCs, not the list pages).
- 917 comments and @mentions on invoices, bills, POs, items (one shared component + bell notifications).
- 918 inventory: transfers with in-transit stage; stock aging / slow-moving report; barcode label printing.
- 919 field: estimate follow-up reminders; technician commission; customer online booking of service visits.
- 920 projects: client share view; task automation rules; site inspections with checklists; meetings and minutes.
- 921 school: lesson plans; multi-year transcript; library (catalogue, issue/return, overdue).
- 922 hr/governance: job requisition approval; 360 feedback; people compliance tracker; vulnerability register with
  SLA; trust centre + questionnaire answer bank; SCIM provisioning endpoint (Google Workspace / Entra) without
  creating any external accounts.
