# Get-ly 100X ERP: where the time goes and how to remove it

Written 2026-11-11 from a read of commit 8e58c54 and the live database. The click and request counts below were **counted by reading the code**, not timed in a browser. They count the happy path for one document. Where I give a "time" it is a target, not a measurement. See section 3 for what to measure next.

## 1. First principles

An ERP user wants three things: the record exists, it is correct, and the money or goods moved. Every click, field and wait that does not change one of those is waste. Most waste in Get-ly today comes from four patterns that repeat across modules:

1. **One document, many state buttons.** Draft, then Mark sent, then Send, then Record payment, each a separate visit.
2. **One row at a time.** Approvals, reconciliations and close tasks have per-row buttons and no "do all these".
3. **Typing what the system already knows.** Dates, accounts, quantities and owners are asked for even when there is only one sensible answer.
4. **Refetch everything after every action.** No client cache. Every save reloads the whole page's data, and many pages load 5 to 7 lookup lists on open.

Hard rule kept throughout: nothing below removes a human confirmation from a financial, irreversible or permission-sensitive step. We remove the *ceremony around* those confirmations, not the confirmations.

## 2. The 15 biggest sources of waste

Ranked by value divided by effort (V = value 1-5, E = effort 1-5).

| # | Problem | V | E | Rank score |
|---|---|---|---|---|
| 1 | Bills approved one at a time through browser prompts | 5 | 1 | 5.0 |
| 2 | Quote to paid invoice takes 4 separate visits | 5 | 2 | 2.5 |
| 3 | Every action reloads the whole page | 4 | 2 | 2.0 |
| 4 | Lookup lists fetched again on every page | 4 | 2 | 2.0 |
| 5 | Month-end close: one button per task, rec and flux line | 5 | 3 | 1.7 |
| 6 | Payroll: 4 screens and 2 account pickers per month | 5 | 3 | 1.7 |
| 7 | Receiving: typing every quantity and lot by hand | 4 | 2 | 2.0 |
| 8 | Invoice form asks for fields with obvious defaults | 4 | 2 | 2.0 |
| 9 | `window.prompt` / `window.confirm` everywhere | 3 | 2 | 1.5 |
| 10 | Two network hops for older modules | 4 | 4 | 1.0 |
| 11 | Bank reconciliation: 24 calls, line by line | 5 | 4 | 1.25 |
| 12 | PO to bill to payment re-keys the same lines | 4 | 3 | 1.3 |
| 13 | Expenses and leave approved one by one | 3 | 2 | 1.5 |
| 14 | No "what needs me" inbox across modules | 5 | 4 | 1.25 |
| 15 | No CI, no performance budget | 3 | 2 | 1.5 |

### 1. Bills approved one at a time through browser prompts
- **Evidence**: `frontend/pages/saas/accounting/bill-approvals.tsx` lines 66-79. Approve opens `window.prompt` for an optional comment, then calls `ap_decide_bill` for that one bill. There is no selection or bulk approve. 20 bills = 20 clicks + 20 prompts + 20 OK clicks = **60 interactions and 20 round trips**, plus a page reload after each (`act` reloads).
- **Redesign**: checkboxes plus `BulkBar` "Approve selected (n, total X)". One confirmation that shows the count and the total, an optional single comment, and one `ap_decide_bills(p_bills uuid[])` call that runs the same per-bill checks and the 3-way-match block. Rows with match exceptions stay unselectable until overridden. 20 bills: **4 interactions, 1 request**.

### 2. Quote to paid invoice takes 4 separate visits
- **Evidence**: `pages/saas/crm/quote/[id].tsx` line 55: Accept, then `window.confirm`, then `POST /quotes/:id/accept` creates a **draft** invoice. The user then opens Accounting, clicks the invoice, clicks "Mark sent" (`accounting/index.tsx` line 414), emails it separately, and later clicks "Record payment" and fills a form. Loading the quote page alone costs 3 sequential requests (quote and `/api/me` in parallel, then the linked invoice). Total: **about 9 clicks and 4 page loads** from accepted quote to sent invoice.
- **Redesign**: one "Accept and send invoice" button. The confirmation says exactly what will happen ("Deal marked won, invoice INV-0042 for X created and emailed to Y"). The server accepts, creates, issues and emails in one transaction and returns the invoice. Keep "Accept only" as a secondary choice. If the customer pays through the pay link, the payment is recorded automatically (this already exists via the Stripe webhook). Target: **2 clicks, 1 request**.

### 3. Every action reloads the whole page
- **Evidence**: `accounting/close.tsx` lines 70-78: every `act` calls `load()` again. The same pattern is in `bill-approvals.tsx`, `hr/payroll/[id].tsx`, `banking.tsx`. `lib/api.ts` has no cache. Marking 10 close tasks done = 20 requests and 10 full re-renders with a busy state the user waits on.
- **Redesign**: the write function returns the updated row (or the small delta), and the page patches its state. Optimistic update for safe, reversible actions (mark task done, assign owner); never for posting money. Target: **1 request per action**, no visible wait.

### 4. Lookup lists fetched again on every page
- **Evidence**: `accounting/index.tsx` lines 92-98 load 7 lists on open (invoices, expenses, analytics, accounts, customers, tax rates, cost centers). `bills.tsx` (14 calls), `purchase-orders.tsx` (12), `payroll.tsx`, `expenses.tsx` and `invoice/[id].tsx` all load `/api/accounting/accounts` again. `/api/me` is called from `AppShell` and is referenced 19 times across pages.
- **Redesign**: a small shared cache (SWR-style, or a `useLookup('accounts')` hook) keyed by tenant, kept for the session and invalidated when that list changes. Load accounts, tax rates, cost centers, vendors and customers once. Target: opening Accounting goes from **7 to 2 requests**, and every other finance page drops 2 to 4 requests.

### 5. Month-end close: one button per task, reconciliation and flux line
- **Evidence**: `accounting/close.tsx`. Each task has its own "Mark done" and "Review" (lines 166-171). Each reconciliation needs a typed supporting balance, notes, and its own "Prepare" button (line 210), then "Review" (line 213). Each flagged flux line needs a typed explanation and its own "Save" (line 255). With 12 tasks, 8 reconciliations and 6 flagged lines, close is about **68 clicks, 14 typed numbers or notes, and 34 requests plus 34 full reloads**.
- **Redesign**: (a) pre-fill supporting balances from the bank feed, sub-ledgers (AR, AP, inventory, payroll liabilities) so a reconciliation that ties to zero difference is prepared automatically and only needs review; (b) auto-complete tasks whose condition the system can check (bank reconciled, all bills approved, depreciation posted); (c) "Review all prepared" with one confirmation; (d) explain flux lines in the table and save on blur in one batch call; (e) draft flux explanations with the Brain for a human to accept. Target: **under 15 clicks** for a clean month.

### 6. Payroll: 4 screens and 2 account pickers per month
- **Evidence**: `hr/payroll.tsx` "New pay run" modal (month and pay date), then `hr/payroll/[id].tsx`: optional "Recalculate" and "attendance hours", "Approve" (confirm), "Mark as paid" which opens a form with an account select (line 285 loads accounts again), then back on `payroll.tsx` a separate liabilities form: account, date, amount, note, confirm (lines 142-178). About **14 clicks, 7 typed or picked fields and 3 confirmations** for a routine month where nothing changed.
- **Redesign**: "Run payroll for November" on the payroll page creates the run already calculated with attendance hours pulled in, and shows the difference from last month. Approve stays a deliberate confirmation. Mark paid remembers the last pay-from account and today's date. Liabilities offer "Pay what is owed" with the amount pre-filled. Target: **4 clicks, 0 typed fields, 2 confirmations** (approve and pay).

### 7. Receiving: typing every quantity and lot by hand
- **Evidence**: `inventory/receiving.tsx` lines 150-214. Per line: arrived, rejected, reason if rejected, bin, and for lot items a required lot number and optional expiry. There is an "Everything arrived" shortcut (line 171) but no scanner hook here, even though `BarcodeScanner.tsx` exists. A 10-line lot-tracked PO is about **20 to 30 typed fields**.
- **Redesign**: open the receive screen with "everything arrived" as the default, put the scanner on the screen (scan item, scan or type lot), default the bin to the item's usual bin, and only ask about lines that differ. Target: **0 typed fields** for a full delivery of non-lot items, **1 scan per lot** otherwise.

### 8. Invoice form asks for fields with obvious defaults
- **Evidence**: `accounting/index.tsx` lines 592-633: customer, invoice date, due date, then per line description, quantity, price and tax. A 3-line invoice is **about 14 manual fields**. Due date and tax are not derived from the customer.
- **Redesign**: pick a customer and the due date comes from their payment terms, tax from their country/tax profile, currency from the customer, and the last invoiced items are offered as one-click lines. Items picked from the catalogue fill description, price and tax. Target: **4 to 5 manual fields** for a 3-line invoice.

### 9. `window.prompt` and `window.confirm` everywhere
- **Evidence**: `bill-approvals.tsx` (prompt for comment and override reason), `quote/[id].tsx` (2 confirms), `payroll.tsx`, `payroll/[id].tsx`, `bills.tsx` (4), `banking.tsx` (4), `expenses.tsx` (3). Native dialogs block the page, cannot show amounts in a readable layout, cannot be batched, and do not work well on mobile.
- **Redesign**: one shared `Confirm` component that shows what will happen, the amount, and an optional comment, with Enter to confirm. Same safety, fewer steps, and it allows bulk confirmations (#1, #13).

### 10. Two network hops for older modules
- **Evidence**: `api-gateway/server.js` lines 822-866. Browser to gateway (auth and tenant lookup), gateway to service, service to Supabase. Newer modules call Supabase directly with `rpc`. Many pages mix both, so a page waits on the slowest path.
- **Redesign**: move read-heavy endpoints (lists, lookups, dashboards) to `rpc` functions with the same membership and `access.*` checks; keep the services for work that needs the internet (Stripe, e-invoice, OCR, email). Do it module by module, measuring p50/p95 before and after.

### 11. Bank reconciliation: 24 calls, line by line
- **Evidence**: `accounting/banking.tsx`, 834 lines, 24 API calls, 36 click handlers, 4 confirms. Matching is per line. AI matching exists (migration 075) and rules exist, but the user still clears lines one at a time.
- **Redesign**: a "suggested matches" list sorted by confidence with "Accept all high-confidence (n)" behind one confirmation, and "make a rule from this" on any manual match. Target: a 100-line statement in **under 10 clicks** when 90% of lines match.

### 12. PO to bill to payment re-keys the same lines
- **Evidence**: `purchase-orders.tsx` and `bills.tsx` each load vendors, accounts, tax rates, cost centers and items, and the bill form has 16 inputs. Bill capture (OCR) and 3-way matching exist but sit on separate pages (`bill-inbox.tsx`, `bill-approvals.tsx`).
- **Redesign**: "Create bill from this PO" pre-fills every line from the PO and the receipt; an OCR-captured bill is matched to its PO automatically and lands in approvals already matched. Payment runs pick up approved bills by due date. Target: **0 re-keyed lines**.

### 13. Expenses and leave approved one by one
- **Evidence**: `hr/expenses.tsx` (3 confirms, per-row actions), `hr/leave.tsx` (per-request `POST /api/hr/leave/:id/...`). Same pattern as #1.
- **Redesign**: bulk approve with one confirmation; auto-approve under a policy the owner sets (for example, expenses under X with a receipt), always logged and reversible before payout.

### 14. No "what needs me" inbox across modules
- **Evidence**: approvals live on separate pages per module (bill-approvals, expenses, leave, close review, procurement requests, SoD). A manager has to visit each to find out whether anything is waiting. The Today page shows a business pulse but not a unified action queue.
- **Redesign**: one "Needs you" list on Today fed by each module (count, amount, oldest), with inline approve/reject that calls the same module functions. Coordinate with the Brain session, which owns the autonomy ladder.

### 15. No CI and no performance budget
- **Evidence**: no `.github` folder; deploys are `vercel deploy --prod` and `railway up` by hand; migration numbers collide (three 116s). Regressions in speed or types reach production unseen.
- **Redesign**: a pre-deploy script that runs `tsc --noEmit`, `next build`, a bundle-size check per page, and a smoke test of the 5 flows above. Fail on a budget breach.

## 3. Benchmarks to track

Measure each before a change and after it, in the live app with a seeded test company. Today there is no real baseline: pg_stat_statements shows almost no end-user traffic, only test companies.

| Metric | How to measure | Current (counted from code) | Target |
|---|---|---|---|
| Clicks: quote accepted to invoice sent | Count in the browser | about 9 | 2 |
| Clicks: approve 20 bills | Count | about 60 | 4 |
| Clicks: receive a 10-line PO | Count | 2 + up to 30 fields | 3, 0 fields |
| Clicks: monthly payroll, no changes | Count | about 14, 7 fields | 4, 0 fields |
| Clicks: close a clean month | Count | about 68, 14 fields | under 15 |
| Manual fields per 3-line invoice | Count required inputs touched | about 14 | 4 to 5 |
| Requests on opening Accounting | Network tab | 7 + AppShell 1-2 | 2 + 1 |
| Requests per close action | Network tab | 2 (write + full reload) | 1 |
| Time to first meaningful paint (Today, Accounting, CRM) | Lighthouse / Web Vitals LCP on a mid laptop and 4G phone | not measured | under 1.5 s desktop, 2.5 s mobile |
| API latency p50/p95 per endpoint | Gateway request log (add timing) and pg_stat_statements per function | not measured; only cron data exists (`accounting.send_reminders` mean 58 ms, max 2.3 s) | p50 under 150 ms, p95 under 400 ms |
| Approvals waiting older than 2 days | Query across approval tables | not measured | 0 |
| Auto-matched bank lines | matched by rule or AI / total | not measured | 90% |

## 4. Order of work

1. Week 1 (quick wins, low risk): #1 bulk bill approval, #3 return-the-row instead of reload, #4 shared lookup cache, #9 shared Confirm component, #15 pre-deploy checks.
2. Weeks 2-3: #2 accept-and-send, #8 smart invoice defaults, #7 scan-first receiving, #13 bulk HR approvals.
3. Weeks 4-6: #5 auto-prepared close, #6 one-step payroll, #12 PO-to-bill, #11 bulk bank matching.
4. Ongoing: #10 move reads to rpc module by module, #14 unified "Needs you" with the Brain team.
