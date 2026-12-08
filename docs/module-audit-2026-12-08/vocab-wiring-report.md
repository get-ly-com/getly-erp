# Vocabulary wiring: what's done, what's left

Follow-up to the module-tailoring audit's headline finding: `frontend/lib/industry.ts` exports
`useIndustry()`/`wordsOf()` (the hook that turns a company's industry pack into words like
"Patient" instead of "Customer") but it was called in only 4 files in the whole frontend, so
~426 dashboard module pages showed generic English regardless of industry.

Branch: `claude/gm5-vocab-wiring-6e9142`. No DB migration applied, nothing deployed.

## What the vocabulary actually covers

`Words` (in `frontend/lib/industry.ts`) has exactly six fields, because that's all the pack data
(`scripts/industry-packs.py`'s `V()` calls, `industry-packs-ind3.json`, `-ind4.json`) defines:
`customer`/`customers`, `item`/`items`, `order`, `project`. Only `customer` and `item` have an
explicit plural; `order` and `project` are singular only, and some packs' values are irregular
(`Property`→`Properties`, `Class`→`Classes`, `Batch`→`Batches`), so a bare `+s` would be wrong
for them. Added `pluralize()` next to `wordsOf()` in `lib/industry.ts` to handle that correctly
(verified against every value in the pack data).

Nouns like "Lead", "Contact", "Company", "Invoice", "Vendor", "Date" are **not** part of the
vocabulary — they're already fine generic across industries and were left alone everywhere.

## What's wired now

1. **`useWords()` added to `AppShell.tsx`** — wraps `useAccount()` + `useIndustry()` + `wordsOf()`
   so any component already inside the shell gets the industry's words in one line, with no
   tenant plumbing. This is the leverage point for all the wiring below and for whoever picks up
   the remaining modules.
2. **Shared nav components (each relabels every page under that module in one edit):**
   - `InventoryNav.tsx` — the "Items" section label.
   - `AccountingNav.tsx` — the "Customers" section label (it already called `useIndustry()` for
     the `only: 'property'|'finance'` filtering, so this only added `wordsOf()`).
   - `CrmNav.tsx` — the "Customer health" section label.
   - `ProjectsNav.tsx` — the "Projects" top-level label (via `pluralize()`).
3. **`PartyList.tsx`** (shared by `accounting/customers.tsx` and `accounting/vendors.tsx`) — added
   `label`/`labelPlural` props that drive every display string (page title, empty state, "New
   {noun}" button, drawer subtitle, modal title). The existing `noun` prop ('customer'/'vendor')
   is untouched, since it drives real behavior (credit limit field, invoices-vs-bills copy) —
   changing its value to the display word would have silently broken that logic for any pack
   whose customer word isn't literally "customer".
4. **Top page per priority module:**
   - `pages/dashboard/inventory/index.tsx` — header count, "New item" button, Stat label, table
     column header, empty state, `BulkBar` nouns, toasts (add/save/delete), search/filter labels.
   - `pages/dashboard/projects/index.tsx` — page title, "New project" button, attention sentence
     (with correct singular/plural agreement), table's Project and Customer columns.
   - `pages/dashboard/crm/health.tsx` — "Customer health" headline, tab label, error/loading text
     (title only — the ~40 internal "customer"/"customers" occurrences used in the scoring logic,
     NPS copy and drawer internals were left alone; see below).
   - `pages/dashboard/accounting/customers.tsx` — now passes `words.customer`/`words.customers`
     into `PartyList`.

### How it was verified

No backend/Supabase credentials exist in this worktree (`frontend/.env.local` isn't present), so
a real sign-in and a live pack switch weren't possible here. Instead: `npx tsc --noEmit` is clean
across the whole frontend, and a temporary, uncommitted page rendered `wordsOf(useIndustry(tenant))`
for three fake tenants seeded directly into `setIndustryCache()` (clinic-like, construction-like,
and the default) — confirming the hook, the merge-over-defaults, and `pluralize()` all produce the
right words per pack:

| | demo-clinic | demo-construction | demo-retail (default) |
|---|---|---|---|
| customer / customers | Patient / Patients | Client / Clients | Customer / Customers |
| item / items | Medicine / Medicines | Material / Materials | Item / Items |
| order | Sale | Job | Order |
| project → pluralize | Treatment plan → Treatment plans | Project → Projects | Project → Projects |

That page was deleted before committing — it isn't in the diff.

## What's still generic (not done)

- **Within CRM/Inventory/Projects:** every page beyond the four above. `crm/health.tsx`'s
  internal "customer" text (scoring explanations, NPS survey copy, the `Customer`/`CustomerDrawer`
  type and its ~40 occurrences) was deliberately left as-is — it's deeply mixed with logic
  (`isCustomer` checks don't exist there, but the word is repeated in long sentences), and a
  partial swap risked inconsistent copy worse than leaving it generic. Same caution applies to
  any CRM/Inventory/Projects page not listed above.
- **Accounting beyond `customers.tsx`:** ~40 more files matched (`vendors.tsx` already gets the
  swap for free via `PartyList`'s `noun='vendor'` default, but wasn't given an explicit vendor
  word since "Vendor" isn't part of the vocabulary; everything else — bills, reports, tax pages —
  mostly doesn't use the vocabulary's nouns at all).
- **Shop:** only its nav and `index.tsx` header/table were wired (see below) — the other ~32 files
  with Customer/Item/Order literals (`register.tsx`, `floor.tsx`, etc.) are POS-specific and
  genuinely retail-flavored, so lower priority, same as noted before.
- **Field/Scheduler beyond their top page**, **Revenue beyond its top page**, **Marketing beyond
  its nav** — every other page in those modules.
- **Manufacturing and HR: nothing wired.** Checked both (nav + top page) and found no safe swap —
  see below, this is a deliberate finding, not a gap left for time reasons.

## Round 2: the 8 remaining modules (Shop, Field, Scheduler, Subscriptions, Manufacturing, HR,
## Revenue, Marketing)

Branch: `claude/gm5-vocab-wiring-2-e1e666` (fast-forwarded onto the commits above, then built on
top). Same rule as round 1: only swap the six vocabulary nouns, nowhere else; no DB migration, no
deploy.

**Full coverage (nav + top page), both wired:**
- **Shop** — `ShopNav.tsx`'s "Orders"/"Customers" section labels; `shop/index.tsx`'s "Orders to
  ship" stat, and the recent-orders table's "Order"/"Customer" column headers.
- **Subscriptions** — nav had no literal vocab nouns ("Rental items" isn't one), so only the top
  page needed it: `subscriptions/index.tsx`'s "paying customer(s)" tile note, "Customer lifetime
  value" tile label and its "per customer" note, the empty-state line, the overdue-invoices table's
  "Customer" column header, and the "Why customers leave" heading.
- **Revenue** — `RevenueNav.tsx`'s "Orders" section label; `revenue/index.tsx`'s search placeholder
  and the contracts table's "Customer" column header. (Revenue's "order"/"customer" genuinely are
  the sales vocabulary here — contracts tie to customer orders — unlike Manufacturing's, below.)
- **Field** — nav had no literal vocab nouns ("Jobs" isn't "Order", even though some packs' order
  word happens to be "Job" — see the caution below); top page's one `<dt>Customer</dt>` label in
  the job preview was wired.
- **Marketing** — top page (`marketing/index.tsx`) had zero vocab-noun occurrences already, so
  nothing to do there; nav's "Customer portal" section label was wired.

**Partial (nav or top page had nothing safe to wire, so only the other half, or neither):**
- **Scheduler** — nav has no literal vocab nouns ("Patients", "Wards" etc. are pack-specific
  labels, not the generic word "Customer", so left alone per the caution below). Top page wired:
  the search box's aria-label and the empty-day line both say "customer(s)".
- **Manufacturing** — reviewed both nav and top page; found nothing to wire. Its "Orders"/"order"
  everywhere are manufacturing/production orders (MRP, work orders — `mfg.orders`, ref prefix
  `MO`), a different business object from the sales-order concept the vocabulary's `order` field
  describes. Swapping them would mislabel a different concept (e.g. a construction pack's
  `order: 'Job'` would turn "Manufacturing Orders" into "Manufacturing Jobs", colliding in meaning
  with Field's own "Jobs"). Its "item"/"items" occurrences are all variable names or BOM/"parts"
  terminology, not a literal "Item" display label. No forced swap.
- **HR** — reviewed both nav and top page; genuinely zero occurrences of any of the six vocabulary
  nouns anywhere. Staff/people domain doesn't overlap with customer/item/order/project at all.

### A caution for whoever continues past this

Some packs' `order` word is itself a module-flavored noun ("Job" for construction, "Sale" for
retail — see the table above). That does **not** mean every "Job" or "Sale" label in the app is
secretly the vocabulary's `order` field: it only is where the underlying business object really is
a customer's sales order (as in Shop, Revenue, CRM). Field's "Jobs" and Manufacturing's "Orders"
are their own, different business objects (a field-service job, a production order) that happen to
share a name with some pack's word for a *different* concept — swapping those would be a
coincidental, wrong match. Check what the object actually is before wiring a label, not just
whether the word matches.

### How round 2 was verified

Same approach as round 1, since this worktree also has no reachable Supabase/dev environment: a
temporary, uncommitted `.ts` script (not a page this time, just plain functions) re-implementing
`wordsOf()`/`pluralize()` and feeding it the same three fake packs (clinic, construction, default)
confirmed `order`/`pluralize(order)` → Sale/Sales, Job/Jobs, Order/Orders, and the irregular
plurals Property/Class/Batch → Properties/Classes/Batches, all correct. Deleted before committing,
not in the diff. `npx tsc --noEmit` is clean across the whole frontend after every module's edits.

## The pattern for whoever continues this

1. Check whether the page is rendered through a shared component first (`PartyList`,
   `<ModuleName>Nav.tsx`, or similar) — wiring there covers every page under it in one edit, same
   as `PartyList`/`InventoryNav` here.
2. `import { useWords } from '@/components/AppShell';` then `const words = useWords();` — works
   anywhere already inside `<AppShell>`.
3. Only swap the six vocabulary nouns (`customer(s)`, `item(s)`, `order`, `project`) — leave
   "Lead", "Invoice", "Vendor", dates, etc. alone.
4. If a prop is also a logic key (like `PartyList`'s `noun`), add a separate display-only prop
   instead of repurposing the logic key — see `PartyList`'s `label`/`labelPlural`.
5. For a plural of `order`/`project`, use the new `pluralize()` from `lib/industry.ts`, not a bare
   `+s`.
