# Core ERP module audit: page load pass (2026-11-20)

Scope: every page under `frontend/pages/saas` that has no record ID in its address (431 pages across about 50 modules; 40 record-detail pages such as `[id]` were skipped).
How it was run: on live https://api.get-ly.com, signed in as the owner of Northwind Supplies (Demo). Each page was opened through the app's own navigation and given 5 seconds to load. The check recorded the page's address, its text, any API call that returned 400 or higher, and any JavaScript error.

## Result

- **431 of 431 pages open.** None crashed, showed a blank screen, threw a JavaScript error or redirected away.
- **2 real defects** (below). 25 other flagged pages only contain words like "failed" or "permission" in normal help text or counters, or are short empty-state pages. Those were checked and are fine.

## Defects

1. **Engagement > Landing pages fails to load.** `GET /api/engagement/landing-pages` returns 503, and the page shows "Failed to load" above "No landing pages yet". The whole Engagement section (`/saas/engagement/*`) also uses its own layout with no main sidebar. Earlier this module was set aside as a duplicate of Marketing, with its gate kept off, but it can still be reached by its address. Fix: either hide `/saas/engagement/*` behind the gate, or fix the 503.
2. **Accounting > Intercompany invoices shows an error for a company that isn't in a group.** `rpc/intercompany_invoice_list` and `rpc/intercompany_invoice_options` return 400 "This company is not in a group", and the page shows "Intercompany invoices didn't load / Try again". It should show a normal empty state that explains you need a group, with a link to Accounting > Group.

Both are **fixed and live** (commit efe4e6b): `/saas/engagement/*` now redirects to the matching Marketing page, and Intercompany invoices shows "This company isn't in a group yet" with a "Set up a group" button. Both were checked on production.

# Phase 2: form-save pass (2026-11-20, Northwind Supplies (Demo))

On 421 pages, a script clicked the first Add/New/Create button, filled every visible field with test values ("QA Audit …", qa.audit…@northwind-demo.test, amounts of 1250, a date next week) and pressed Save. It skipped admin pages (access, roles, keys, SSO, security, team, platform, kiosk) and never pressed buttons for send, pay, approve, post, delete or import.

- **207 forms saved.**
- **195 pages have no add form** (reports, dashboards, settings shown as read-only).
- **19 did not save:**
  - **Correct validation (not bugs):** dealer VIN decode (fake VIN), report-card marks above 100, timetable period with the same start and end time.
  - **School fees and clinic insurance policy** showed "Not found" with the script's values. Both were re-tested by hand with realistic values (Tuition Grade 5, $1,800; a Bupa Select Silver policy) and **saved fine**. Not bugs.
  - **13 forms stayed open with no message** (all 14 listed below re-tested by hand on 2026-11-20 with realistic values, and **all saved**; the script had broken them, not the app: wrong option picks, latitude 1250, a downtime reason that appears only when downtime is entered, add-ons that load after a subscription is chosen). These are: new invoice, add a car, add a vehicle, workshop vehicle, fixed-income holding, commission rule, new course, supplier return, IoT area, log reading, add partner, trust bank account, record usage and add a service. Most likely a required picker the script can't fill, which the browser blocks before saving. **Still to confirm by hand.**

Test records stay in Northwind with names starting "QA Audit" or "Northwind QA audit entry". Some settings-style pages may also have had empty fields filled in.

## Not covered yet

- Record-detail pages (`[id]` routes).
- Role-based views (accountant, employee).
