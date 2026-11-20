# Core ERP module audit: page load pass (2026-11-20)

Scope: every page under `frontend/pages/saas` that has no record ID in its address (431 pages across about 50 modules; 40 record-detail pages such as `[id]` were skipped).
How it was run: on live https://api.get-ly.com, signed in as the owner of Northwind Supplies (Demo). Each page was opened through the app's own navigation and given 5 seconds to load. The check recorded the page's address, its text, any API call that returned 400 or higher, and any JavaScript error.

## Result

- **431 of 431 pages open.** None crashed, showed a blank screen, threw a JavaScript error or redirected away.
- **2 real defects** (below). 25 other flagged pages only contain words like "failed" or "permission" in normal help text or counters, or are short empty-state pages. Those were checked and are fine.

## Defects

1. **Engagement > Landing pages fails to load.** `GET /api/engagement/landing-pages` returns 503, and the page shows "Failed to load" above "No landing pages yet". The whole Engagement section (`/saas/engagement/*`) also uses its own layout with no main sidebar. Earlier this module was set aside as a duplicate of Marketing, with its gate kept off, but it can still be reached by its address. Fix: either hide `/saas/engagement/*` behind the gate, or fix the 503.
2. **Accounting > Intercompany invoices shows an error for a company that isn't in a group.** `rpc/intercompany_invoice_list` and `rpc/intercompany_invoice_options` return 400 "This company is not in a group", and the page shows "Intercompany invoices didn't load / Try again". It should show a normal empty state that explains you need a group, with a link to Accounting > Group.

## Not covered yet

- Filling and saving forms in each module (phase 2).
- Record-detail pages (`[id]` routes).
- Role-based views (accountant, employee).
