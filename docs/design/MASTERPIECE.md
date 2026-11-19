# Screen quality bar: 5/5

Every ERP screen is scored 1–5 on the seven areas below. A screen ships at 5 only when every area is 5.
Reference build: the Revenue redesign (ShareBar, BarChart with period picker, CompareBars).

| Area | 5 means |
|---|---|
| Accessibility | Every control has a visible label or aria-label; focus ring visible; text contrast ≥ 4.5:1 in light and dark; status never shown by colour alone; live region for async results. |
| Interaction & feedback | Loading skeleton, empty state with a next action, error with retry, disabled/busy states on buttons, confirm before destructive actions, success announced. |
| Layout & responsive | No horizontal page scroll at 375px; tables collapse low-value columns; touch targets ≥ 44px on phone; nothing overlaps next to the sidebar. |
| Visual hierarchy | One clear headline number or question answered above the fold; consistent spacing tokens; no more than one primary button per view. |
| Charts & data | Charts have an axis or direct labels, hover + keyboard readout, and a table/list fallback. Numbers are tabular and formatted in the record's currency. |
| Filtering & navigation | Search plus the 1–2 filters people actually use (Segmented), with counts; "clear filters" in empty results; deep-linkable where cheap. |
| Decision support | The screen tells the user what needs attention next (overdue, behind, at risk) instead of making them work it out. |

## Building blocks (use these, don't reinvent)
- `components/ui/Segmented` — filters, period pickers, view switches.
- `components/ui/DataViz` — `ShareBar`, `BarChart`, `CompareBars`.
- `components/ui/Stat`, `components/EmptyState`, `components/ErrorNotice`, `components/Skeleton`, `components/Toast`.
- Theme tokens in `styles/globals.css` (`--good --warn --danger --accent --muted --border --surface --s-* --r-*`). No raw hex.

## Rules for each redesign session
0. Use the **ui-ux-pro-max** skill (`~/.claude/skills/ui-ux-pro-max`) and no other design skill. Invoke it at the start, and for every screen run its search (`python ~/.claude/skills/ui-ux-pro-max/scripts/search.py "<query>" --domain ux|chart|... ` and `--stack nextjs`) for that screen's concerns. Score and check against its priority table and `references/quick-reference.md`. Keep the app's existing theme tokens and fonts (don't adopt a new palette or dark-only style from its design-system output).
1. Work only on your assigned module's pages, its `*Nav`/`*Kit`/`*Forms` components and its own `styles/<module>.module.css`. Do **not** edit `styles/globals.css`, `components/AppShell.tsx`, `components/ui/*` or other modules — if a shared change is needed, say so in your final report.
2. Keep every existing feature, API call and DB/RPC contract. No schema migrations. UI only.
3. For each screen: score before, fix, score after, all seven areas at 5.
4. Verify in the browser: light, dark, 375px, keyboard only. Typecheck with `npx tsc --noEmit -p .` in `frontend`.
5. Commit to your own branch. Never deploy, never push to GitHub. The coordinating session merges, runs `npx next build`, and deploys.
6. Final report: branch name, screens done with before→after scores, anything left below 5 and why.
