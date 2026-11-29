# Go-live integration: restore/combined + live (2026-11-29)

Branch `golive/integration` (worktree D:\getly-restore\golive) = restore/combined (1630-1670, 1674-1679) + origin/master (a74fda20) + test/flow-runner (1673) + build/gm-group-elim (3061). Nothing applied, pushed or deployed.

## How overlap was checked
1. Name check: every `create [or replace] function|view|table|trigger` in our 47 files vs live-only files 1671-1673 + 3000-3061 (158 objects). **No object is defined by both.**
2. Reference check: our migrations/rollbacks that touch any object 1671-1673/30xx redefined. Only hits:
   - `einvoice.tax_checks` (redefined by live 1672): our 1661 patches the **current live body in place** (pg_get_functiondef + exact-once replace) and its rollback removes only its own branch. Works on the 1672 body (dry run).
   - `scheduler.tz`, `field.*`, `document_branding_core`: referenced only, not replaced.
3. 3000-3061 did **not** replace planning.decide_agent, run_agent, agents_overview, morning_build, morning_kick, morning_srv_due, procure.on_order or any core.ai_* function our files wrap/replace. 3020 wraps `brain.agent_auto_ok` (renames body to agent_auto_ok_base) and adds BEFORE/AFTER UPDATE triggers on planning.agent_proposals; none of our files touch agent_auto_ok. Our rollbacks' captured "previous bodies" therefore still equal the current live bodies: proven by the dry run (apply all 47, roll back all 47 in reverse, md5 of every function body / table list / triggers / cron jobs / agent_registry identical to before).
   No migration or rollback needed re-basing.

## Per migration
Legend: none = no conflict with live; overlap = similar feature exists live (no object clash), decision listed.

| # | Conflict with live | Resolution |
|---|---|---|
| 1630 lead to cash | none | keep |
| 1631 business simulator | overlap: live 3030 analytics.fix_scenarios ("Fix profit" what-if on last 90 days of books) | keep. Different inputs (1631: hires, marketing, prices, investment, 6-24 months, ranges; 3030: profit levers, 3/6/12 months). Founder decision: later link the two pages or retire one. |
| 1632 knowledge library | none | keep |
| 1633 known bug fixes + AI server gate | none in DB (replaces procure.safe_qty/on_order, unchanged by live). Frontend aiGate conflict with 3000 routing resolved in merge | keep |
| 1634-1638 | none | keep |
| 1639 agent profiles (dept, human owner, job, track record; auto needs a named owner) | overlap: live 3040 core.ai_employees (dept, job title, manager, goals, pause/stop) | keep. 1639 = accountability owner + auto-gate; 3040 = workforce directory. Both shown on workforce-ai page. Founder decision: one place to set an agent's department (two today). |
| 1640, 1641 | none | keep |
| 1642 reporting lines + delegated tasks | overlap: 3040 manager_ai_id / hand-offs | keep (tasks with evidence and acceptance don't exist in 3040). Same founder decision as 1639 for reporting line vs manager. |
| 1643-1648 | none (1648 replaces agents_overview; not changed by live) | keep |
| 1649 agent capability level 1-5 (evidence, eligibility only) | overlap: live 3020 autonomy L0-L5 (enforced permission) | keep, but founder decision: two "level" ladders confuse users. Recommend renaming 1649's UI label to "Track record" or dropping 1649's level grant flow later; 3020 is the one that enforces. Not dropped. |
| 1650-1653 | none | keep |
| 1654 small fixes | none (morning_kick/srv_due unchanged live; md5 checks pass) | keep. **Apply from LF text** (see notes) |
| 1655, 1656 decide_agent / morning_build / send | none (3020 trigger on agent_proposals is compatible: 25 approvals through decide_agent passed with it live) | keep |
| 1657-1660 | none | keep |
| 1661 home country, payment source, tax_checks wording | touches 1672's tax_checks body - patched in place, works | keep |
| 1662-1670 | none | keep |
| 1674-1677 | none | keep |
| 1678 banking/cash agents | overlap: `idle_cash` vs older 'cash' agent (planning.propose_cash, Finance command centre) | keep; **founder decision**: keep both, or drop idle_cash / retire 'cash'. |
| 1679 close/budget agents | none | keep |

Counts: keep 47 (of which 5 overlaps need a founder decision: 1631, 1639/1642, 1649, 1678), adjust 0, drop 0.

## Production dry run (rolled back)
One transaction on live tgnlwebvbuppafytztym: all 47 files in number order on current live (incl. 1671-1673, 3000-3060 batch, 3061), smoke as Northwind owner (aal2), all 47 rollbacks in reverse, diff, `raise exception`.
- Apply: 47/47 OK; 315 new functions.
- 14/14 new (p_tenant uuid) functions granted to authenticated: called OK.
- 52/52 new registry agents: planning.run_agent OK. 25 produced a pending proposal; 25/25 approved via planning.decide_agent OK. 27 made no new proposal on Northwind's data (no error).
- Rollback: function bodies, tables, triggers, cron jobs, agent_registry identical to before (0 differences).
- Read-only after: 0 schema_migrations rows for ours; accounting.ai_srv_begin, brain.decide_agent_level, brain.agent_profiles absent.
Issues found: (1) CRLF checkout: with core.autocrlf=true the 1654 rollback md5 check fails; generated SQL with LF fixes it. (2) One retry hit a deadlock with live traffic on status_checks while taking locks; re-run passed. Apply in a quiet window, `lock_timeout` set.

## Apply / rollback
Apply (LF text, each in its own transaction): 1630 ... 1670, 1674, 1675, 1676, 1677, 1678, 1679 (number order).
Rollback: exact reverse, 1679 → 1630, using supabase/rollback/<name>_down.sql. Roll ours back before ever rolling back live 1672 (1672's down restores a tax_checks body without 1661's branch).

## Local (D:\getly-restore\localtest, 127.0.0.1:56322)
Fresh restore of db-2026-11-28, sandboxed; applied 1671, 1672, 1673, 3000, 3010, 3011, 3020, 3030, 3040, 3050, 3060, 3061, then our 47 (LF text, one transaction each): 59/59 OK. Harness (20 countries x 1 trade): 20/20 companies pass (75-76 checks each), 0 outbound HTTP calls.

## Frontend
Merged origin/master (aiGate, agreements, packs, workforce-ai resolved), test/flow-runner (1673) and build/gm-group-elim (3061) so the repo matches what live has. tsc --noEmit: exit 0.
