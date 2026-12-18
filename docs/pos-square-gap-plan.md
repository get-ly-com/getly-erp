# POS vs Square: build plan for the top 4 gaps

Date: 2026-12-17. Status: plan only, nothing built. Target: preview branch `build/pos-square-gaps`, not production.

## What we already have (checked in code, so we don't rebuild it)

| Area | Where | What it does today |
|---|---|---|
| Tables and tabs | `pages/dashboard/shop/floor.tsx`, migration 171 (`dining_areas`, `dining_tables`, `table_tabs`, `tab_items`) | Floor plan by area, open/bill/closed tabs, guests, one open tab per table |
| Split the bill | `floor.tsx` lines 284-343 | Split by item or evenly (2-10 people), cents add up exactly |
| Tips | `commerce.tips` (171), `floor.tsx` 363 | Typed tip on a table bill, cash or card, kept apart from sales |
| Kitchen screen | `pages/dashboard/shop/kitchen.tsx` (121 lines) | Station filter, bump new→cooking→ready→served, ticket timers, refresh every 5s |
| Counter till | `pages/dashboard/shop/register.tsx` | Cash/card, gift cards, loyalty, discounts, scan, hold, void, offline |

So the earlier "we don't have tables/kitchen/tips" was wrong. The real gaps are smaller and listed below.

## The real gaps, from the user's point of view

### 1. Tip prompt the customer taps (counter and tables)
**Today:** staff type a tip number on table bills only. The quick counter till has no tips at all.
**User wants:** the customer sees 10% / 15% / 20% / custom / no tip and taps one.
- Add tip presets to `commerce.pos_profile`: `tip_enabled bool`, `tip_presets numeric[]` (default `{10,15,20}`), `tip_on_pre_tax bool`.
- `register.tsx`: tip step before payment when enabled; write to `commerce.tips` with `order_id` and `shift_id`.
- `floor.tsx`: swap the typed tip for the same preset buttons (keep custom).
- Shift close and Z report: show tips by method; tips stay out of sales (same rule as today).
- Settings: Shop > Till settings > Tips (on/off, three presets, before/after tax).

### 2. Screen facing the customer
**Today:** nothing.
**User wants:** a second screen or tablet that shows the cart while staff ring it up, then the tip choice, then "receipt by email/SMS/none" and loyalty sign-up.
- New page `pages/shop/display/[code].tsx` (no dashboard chrome, full screen, big text).
- Pairing: the till shows a 6-digit code; the tablet types it in. Table `commerce.pos_display_pairs (tenant_id, register_id, code, paired_at, expires_at)`. Code valid 10 minutes, single use.
- Live link: Supabase Realtime channel `pos-display:{pair_id}`. Till sends `cart`, `tip_request`, `receipt_request`, `done`. Display sends back `tip_chosen`, `receipt_choice`, `loyalty_join`.
- Same-device fallback: `BroadcastChannel` when both are in one browser (second monitor).
- Idle screen: shop logo plus "Welcome".
- Security: the display only gets the paired register's cart; no tenant data beyond the logo and name. Pair rows expire; RLS limits to the tenant.

### 3. Kitchen screen upgrades
**Today:** works, but it polls, makes no sound, has no courses and can't recall.
- **Instant updates:** replace the 5s poll with Realtime on `tab_items` (keep polling as a fallback when offline).
- **Sound + flash** on a new ticket (on/off per screen, remembered in local storage).
- **Courses:** add `tab_items.course smallint default 1` and `fired_at`. On the floor screen, "Send" sends course 1; "Fire course 2" sends the rest. The kitchen only sees fired items.
- **Recall:** "Recall last bumped" button (undo within 10 minutes).
- **Ready alert to front of house:** when a ticket is all ready, the floor screen shows a badge on that table.
- **Average ticket time** per station for today at the top.

### 4. Tables: move, merge, seats
**Today:** no move, merge, seats per item or check transfer.
- **Move a tab** to another table (respects the one-open-tab-per-table index).
- **Merge two tabs** into one (items move, guests add up, the old tab closes as `void` with a note).
- **Seat number** on each item (`tab_items.seat smallint`), so "split by seat" joins split by item and even split.
- **Transfer tab to another server** (`table_tabs.server_id`), with a reason, plus a change log entry.

## Database (one migration, block 7100)
`supabase-migration-7100-pos-square-gaps.sql`:
- `pos_profile`: `tip_enabled`, `tip_presets`, `tip_on_pre_tax`.
- `tab_items`: `course`, `fired_at`, `seat`.
- `table_tabs`: `server_id`.
- New `pos_display_pairs` with RLS.
- RPCs: `pos_pair_display`, `tab_move`, `tab_merge`, `tab_fire_course`, `kitchen_recall`, `tab_transfer_server`; update `kitchen_data` to filter `fired_at is not null`; update the till sale RPC to take `tip`.
- Enable Realtime publication on `commerce.tab_items`.
- All additive; old rows default to course 1 and fired (backfill `fired_at = sent_at`).

## Build order (each step shippable alone)
1. Migration 7100 on the **local DB** first; run the flow runner on a restaurant trade.
2. Tip presets (counter + table). Smallest step and touches the most trades.
3. Table move/merge/seat/transfer.
4. Kitchen: Realtime, sound, courses, recall, ready badge.
5. Customer display plus pairing.

## Tests
- Unit: tip maths (percent on pre/post tax, rounding to cents), split by seat adds up exactly.
- RPC tests on local DB: move to an occupied table fails cleanly; merge keeps every item; recall only within 10 min; a display pair can't read another tenant's cart.
- E2E (browser): ring up at the counter → customer picks 15% on the display → receipt by email → Z report shows the tip apart from sales.
- Kitchen: course 2 is not visible until fired; sound plays once per new ticket.
- Open every changed screen and fill every field (house rule).

## Out of scope here (later, separate work)
- Tap to pay on the owner's phone (needs a provider SDK + certification: Stripe Terminal or Adyen).
- Kiosk, QR order-at-table, delivery-partner orders into the kitchen.
- Instant payouts and dispute screens.

## Release
Preview only on `build/pos-square-gaps`. DB migration applied live only after a yes. Before promoting, check the live commit is in the branch.
