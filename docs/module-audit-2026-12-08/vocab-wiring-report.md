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
- **Other modules entirely unwired:** Shop (33 files with Customer/Item/Order literals — many are
  POS-specific, e.g. `register.tsx`, `floor.tsx`, and genuinely retail-flavored so lower priority),
  Field, Scheduler, Subscriptions, Manufacturing, HR, Revenue, Marketing.
- **Accounting beyond `customers.tsx`:** ~40 more files matched (`vendors.tsx` already gets the
  swap for free via `PartyList`'s `noun='vendor'` default, but wasn't given an explicit vendor
  word since "Vendor" isn't part of the vocabulary; everything else — bills, reports, tax pages —
  mostly doesn't use the vocabulary's nouns at all).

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
