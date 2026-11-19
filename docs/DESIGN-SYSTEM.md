# GET-LY design system

The rules every screen in the ERP follows. Calm, precise and fast, in the spirit of Apple, Linear and Stripe:
few colours, quiet lines, numbers that line up, and nothing that moves without a reason.

- Tokens and shared classes live in `frontend/styles/globals.css` (section 1 is the tokens).
- Shared components live in `frontend/components/` and the newer primitives in `frontend/components/ui/`.
- See everything live at **`/saas/design`** (no nav link; type the address). Switch it to "Light and dark" to see both themes side by side.
- `frontend/DESIGN.md` has extra notes on the app shell and page patterns; this file is the full reference.

## 1. Principles

1. **Calm by default.** Warm paper surfaces, quiet borders, one accent (ink in light, signal yellow in dark). Most of the screen is neutral so the few coloured things mean something.
2. **Colour is meaning.** Green is good, amber needs attention, red is wrong. Never use them for decoration.
3. **Numbers line up.** Tabular figures everywhere (`td`, `.num`, `.stat-value`, `.badge` already do it). Money right-aligned.
4. **Fast feels instant.** Skeletons shaped like the real content, never a spinner for under a second. Show the last known answer, refresh in the background.
5. **One obvious next step.** Each page has at most one primary button. Everything else is secondary.
6. **Keyboard first, mouse friendly.** Every action reachable by keyboard; frequent ones have shortcuts.
7. **Honest.** No fake urgency, nagging pop-ups, guilt copy or hidden costs. Sensitive, financial or irreversible actions always ask for clear confirmation.
8. **Plain words.** "Send invoice", not "Submit". No "Error:" prefixes. Empty lists say what to do next.

## 2. Tokens

Always reference a token. Dark mode, print and the future brand themes all come free when you do.

### Colour

| Group | Tokens | Use |
| --- | --- | --- |
| Surfaces | `--bg`, `--surface`, `--surface-2`, `--sunken`, `--sidebar`, `--hover` | page, cards, raised/hover rows, wells and tracks, sidebar, hover fill |
| Lines | `--border`, `--border-strong` | dividers and card edges; control borders |
| Text | `--text`, `--text-2`, `--muted`, `--faint` | body, secondary, captions, placeholders and group labels |
| Brand | `--accent`, `--accent-hover`, `--accent-press`, `--accent-text`, `--accent-soft`, `--accent-soft-strong`, `--link`, `--link-hover`, `--signal` | primary fills; text on a primary fill is always `--accent-text` |
| Meaning | `--good` / `--good-soft`, `--warn` / `--warn-soft`, `--danger` / `--danger-soft` | status text and its soft background |
| Charts | `--series-1`, `--series-2`, `--stage-1` to `--stage-5` | chart lines; the lead to cash workflow stages |
| On colour | `--on-solid` | text or ticks on a solid `--good` / `--danger` fill (white in both themes) |

**Important:** in dark mode `--accent` is yellow. Text on an accent fill must be `var(--accent-text)`, never `#fff`.

**Aliases.** Some pages use names from other systems (`--success`, `--warning`, `--warning-bg`, `--bad`, `--primary`, `--card`, `--line`, `--radius`, `--text-base`). These now map to the real tokens so those pages follow dark mode. Do not use them in new code.

### Spacing (4px grid)

`--s-1` 4 · `--s-2` 8 · `--s-3` 12 · `--s-4` 16 · `--s-5` 20 · `--s-6` 24 · `--s-7` 32 · `--s-8` 40 · `--s-9` 48 · `--s-10` 64

Gaps inside a control group: `--s-2`. Between cards: `--s-3` to `--s-4`. Between page sections (`.stack`): `--s-5`. Card padding: `--s-5`.

### Radius

`--r-xs` 4 (key chips) · `--r-sm` 6 (small buttons, inner segments) · `--r-md` 8 (controls) · `--r-lg` 12 (cards, tiles) · `--r-xl` 16 (dialogs) · `--r-full` (pills, avatars)

### Elevation

`--shadow-xs` (cards, buttons) · `--shadow-sm` (selected segment, raised chip) · `--shadow-md` (hover) · `--shadow-lg` (menus, toasts) · `--shadow-xl` (modals) · `--shadow-primary` (primary button) · `--scrim` behind overlays. Focus: `--ring`, `--ring-danger`.

### Type scale

Body is 14px Instrument Sans (`--font-ui`), `--font-mono` for code and IDs.

| Token | Size | Use |
| --- | --- | --- |
| `--text-4xl` | 36 | marketing-style hero only |
| `--text-3xl` | 28 | rare page hero numbers |
| `--text-2xl` | 22 | page titles, stat values |
| `--text-xl` | 18 | dialog titles |
| `--text-lg` | 16 | card titles, empty state titles |
| `--text-md` | 14 | body, controls, table cells |
| `--text-sm` | 13 | labels, notes, secondary text |
| `--text-xs` | 12 | captions, uppercase tile labels, chips |

Weights: 450 body, 550 controls, 600 to 650 headings and numbers. Large numbers get `letter-spacing: -0.02em`. Line height `--leading` 1.5, `--leading-tight` 1.2 for headings.

### Motion

| Token | Time | Use |
| --- | --- | --- |
| `--dur-1` | 90ms | hover, press, colour changes |
| `--dur-2` | 160ms | menus, fades, tile lift |
| `--dur-3` | 240ms | drawers, modals |
| `--dur-4` | 380ms | celebrations only |

Easing: `--ease-out` for nearly everything, `--ease-in-out` for things that move and come back, `--ease-spring` for a single playful moment. Every animation must stop under `prefers-reduced-motion: reduce`.

### Layout

`--sidebar-w` 248, `--sidebar-rail` 60, `--topbar-h` 52, `--content-w` 1160. Sidebar becomes a drawer under 900px. Stat grids go 4 to 2 to 1 columns at 1100px and 520px.

### Themes

Light, dark or system from the top bar. `:root[data-theme="dark"]` holds the dark values; with no choice made the `prefers-color-scheme` block mirrors them (it now includes stages, rings and shadows too). `.theme-light` and `.theme-dark` pin any region to one theme, which the reference page uses.

## 3. Page layout

```tsx
export default function Invoices() { return <AppShell><InvoicesApp /></AppShell>; }

<div className="stack">
  <div className="page-head">
    <div><h1>Invoices</h1><p className="muted">What customers owe you.</p></div>
    <button className="primary">New invoice</button>
  </div>
  <div className="stats">…</div>
  <div className="card table-wrap">…</div>
</div>
```

- Title and one muted line left, the single primary action right.
- `.stack` for vertical rhythm, `.card` for every surface, `.stats` for a row of numbers.
- Open a record in a `Drawer` when the person will come back to the list; navigate when it is a place of its own.

## 4. Components

| Component | File | Use it when | Not for |
| --- | --- | --- | --- |
| **Modal** | `components/Modal.tsx` | a short form or a confirmation that must be answered (`title`, `onClose`) | long reading or anything that needs the list behind it |
| **Drawer** | `components/Drawer.tsx` | viewing or editing one record over a list (`open`, `title`, `subtitle`, `footer`, `width`) | blocking confirmations |
| **EmptyState** | `components/EmptyState.tsx` | a list or panel with nothing in it; always give the next step (`action`). `tone="done"` for a cleared list, `compact` in cards | errors |
| **Skeleton** | `components/Skeleton.tsx` | loading: `Skeleton`, `SkeletonText`, `SkeletonStats`, `SkeletonTable`, `SkeletonPage` | waits over 10 seconds (show progress) |
| **Toast** | `components/Toast.tsx` | the result of an action that finishes in place: `toast.success / error / info(title, { detail, action })`. Offer Undo instead of asking first for reversible actions | anything the person must act on later |
| **Icon** | `components/Icon.tsx` | `<Icon name size />`, one stroke set in `currentColor`. Icon-only buttons need `aria-label` | decoration without meaning |
| **BulkBar** | `components/BulkBar.tsx` | actions on many selected CRM rows (`useSelection`) | single-record actions |
| **CommandPalette** | `components/CommandPalette.tsx` | Ctrl/Cmd K jump and quick actions; add actions in `QUICK_ACTIONS` | |
| **Shortcuts** | `components/Shortcuts.tsx` | global key handling and the `?` sheet | |
| **Tags** | `components/Tags.tsx` | coloured labels people define (`TagChips`, `TagPicker`, `TagFilter`) | system statuses (use `.badge`) |
| **Celebrate** | `components/Celebrate.tsx` | a real win: invoice paid, inbox zero, setup done. Once per win | routine saves |
| **BusinessPulse** | `components/BusinessPulse.tsx` | the Today strip | |

### New primitives (`components/ui/`)

Ready to adopt. Existing pages have not been moved to them yet.

**Stat** - a number tile with label, value, note, tone and sparkline. Same look as the Business Pulse tiles.
```tsx
import Stat from '@/components/ui/Stat';
<Stat label="Overdue" value={money(overdue)} note="4 invoices, oldest 21 days" tone="bad" href="/saas/accounting/invoices?status=overdue" />
<Stat label="Sales" value="$12,400" spark={weeks} sparkLabel="Sales over 8 weeks" />
```
`tone`: `good`, `warn`, `bad` (a coloured top edge). `href` makes the whole tile a link. Put several in a grid with `.stats` or your own `repeat(auto-fit, minmax(200px, 1fr))`. Use this for new dashboards instead of the older `.stats > .card > .stat-label` markup.

**KeyHint** - shows a shortcut as key chips. `mod` becomes the Command sign on a Mac and Ctrl elsewhere.
```tsx
import KeyHint from '@/components/ui/KeyHint';
<KeyHint keys={['mod', 'K']} />          // pressed together
<KeyHint keys={['G', 'A']} sequence />    // one, then the next
```
Use it in menus, tooltips, empty states and help text. It has a spoken label for screen readers.

**Segmented** - 2 to 5 mutually exclusive choices: date ranges, list or board, a filter.
```tsx
import Segmented from '@/components/ui/Segmented';
<Segmented label="Date range" value={range} onChange={setRange}
  options={[{ value: '7d', label: '7 days' }, { value: '30d', label: '30 days' }]} />
```
A real radio group: Tab lands on the chosen option, arrow keys, Home and End move and choose. `size="sm"` for toolbars. For switching whole panels of content use `.tabs`; for more than 5 choices use a `select`.

## 5. Controls and forms

- Buttons: plain `button` is secondary; add `.primary` (one per view), `.danger`, `.ghost`, `.small`, `.link`, `.icon-button`. `.button` makes a link look like a button. Viewers get `.read-only` on `<main>`, which hides primary buttons; add `always` to the ones a viewer may still use.
- Forms open in a `Modal` (short) or a `Drawer` (long). Lay fields out with `.form-grid`, put buttons in `.form-actions`, primary first.
- Every input sits inside a `<label>` with visible text. No placeholder-only fields.
- Mark a bad field with `aria-invalid="true"` and say what to do next to it ("Add an email so we can send the invoice").
- Submit with `useSubmit` from `lib/useSubmit` so double clicks never double post. Disable the button while it runs.
- Money inputs: `inputMode="decimal"`, right-aligned, currency shown beside the field.
- Checkboxes: `label.check`.

## 6. Tables

- Wrap in `.card.table-wrap`. Headers stick, rows highlight on hover.
- `.num` on numeric cells and their header, right-aligned with tabular figures. `td.wrap` for long text.
- Status as `<span className={`badge ${status}`}>`. Row buttons in `.row-actions`, at most two visible, the rest in a menu.
- Filters in a `.report-filters` row directly above. Empty result: `EmptyState compact` inside the card, not an empty table.
- Loading: `SkeletonTable` with the real number of columns.

## 7. Keyboard shortcuts

| Keys | Does |
| --- | --- |
| Ctrl/Cmd K, `/` | search or jump to anything |
| `?` | show all shortcuts |
| `Esc` | close the top dialog, drawer or menu |
| `g` then a letter | go to a product (t Today, a Accounting, c CRM, i Inventory, h HR, s Scheduler...) |
| `n` then a letter | create (i invoice, c contact, e employee, l lead, d deal, t item...) |

Shortcuts never fire while typing or while a dialog is open (`isTyping` in `lib/ui.ts`). Show them with `KeyHint`. Add new ones in `components/Shortcuts.tsx` and `lib/nav.ts`, never as page-level `keydown` listeners that shadow these.

## 8. Accessibility rules

- Text contrast at least 4.5:1 (3:1 for large numbers and icons). The tokens meet this in both themes; one-off hex colours usually do not.
- Never use colour alone: a status pill has a word, a tile tone has a note.
- Focus is always visible (`--ring`). Do not remove `outline` without adding `box-shadow: var(--ring)`.
- Every control reachable and usable by keyboard. Dialogs trap focus and return it on close (`trapTab`, `useReturnFocus`).
- Icon-only buttons have `aria-label`; decorative icons and sparklines are `aria-hidden` unless given a label.
- Use real elements: `button` for actions, `a` / `Link` for navigation, `table` for tables, `label` for fields.
- Touch targets at least 34px (buttons already are); 44px on phone-first screens like the scanner and kiosk.
- Respect `prefers-reduced-motion`.

## 9. Avoid

- Hard-coded hex colours in pages or CSS modules (`#fff` on an accent fill turns unreadable in dark mode). Use a token, or add one to `globals.css`.
- `color: #fff` on `var(--accent)`: use `var(--accent-text)`.
- Fallbacks to other systems' names (`var(--primary, #3b6ef5)`); use the real token with no fallback.
- One-off font sizes (`font-size: 15px`), radii and shadows. Pick the nearest token.
- More than one primary button in view, or primary buttons for destructive actions (use `.danger`).
- Spinners for short waits, "Loading..." text, layout that jumps when data arrives.
- Toasts for errors the person must fix in a form (show them by the field).
- Confirm dialogs for reversible actions (use Undo), and no confirmation for irreversible or financial ones.
- Duplicating a button, card or tile style in a module. Use the global class or a `components/ui` primitive; if neither fits, add the primitive.
- Celebrations for routine saves, guilt copy, fake urgency, nagging.

## 10. Audit, 2026-11-11

Measured on commit 8e58c54 with `grep -oE '#[0-9a-fA-F]{3,8}\b'`.

| | Before | After |
| --- | --- | --- |
| Hex colours in `globals.css`, total (mostly token definitions) | 128 | 129 (new tokens and the completed dark block) |
| Hex colours in `globals.css` outside token definitions | 31 | 26 |
| Hex colours in the new `ui.module.css` | - | 0 |
| Hex colours in the CSS modules | 30 across 14 files | unchanged (other teams are editing those files) |
| Undefined `var()` names used by pages and modules | 9 (`--success`, `--warning`, `--warning-bg`, `--bad`, `--primary`, `--card`, `--line`, `--radius`, `--text-base`) | 0 |
| Tokens missing from the system dark-mode block | 14 (stages, rings, shadows) | 0 |

Fixed in `globals.css`: aliases for the 9 missing names; the system dark-mode block now matches the chosen dark theme; the primary button's leftover indigo shadow became `--shadow-primary`; white text on solid fills became `--on-solid`; the company avatar uses `--signal`.

Known module issues left for their owners (each is a small, safe swap):

- `timeline.module.css` `.taskBar`: `color: #fff` on `var(--accent)`; unreadable in dark mode. Use `var(--accent-text)`.
- `marketing.module.css` `.frame`: `background: #f4f4f7`; use `var(--sunken)`.
- `developers.module.css` code block: a private dark palette; fine on purpose (code always dark), but should become `--code-*` tokens.
- `pulse.module.css`, `finance-fixed-income.module.css`, `inventory.module.css`: fallbacks in `var(--x, 12px)` are now unnecessary.
- Pages with inline fallbacks: `accounting/close.tsx`, `accounting/planning.tsx`, `accounting/anomalies.tsx`, `accounting/bill-inbox.tsx`, `iot/map.tsx` (also `#94a3b8`), `compensation/total-rewards.tsx`, `hr/recruitment/reports.tsx`.
- Duplicated tile styles: `pulse.module.css .tile` and the global `.stats > .card` are two looks for one idea. New work should use `components/ui/Stat`.
