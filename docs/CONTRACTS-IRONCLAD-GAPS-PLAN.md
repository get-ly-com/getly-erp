# Contracts vs Ironclad: build plan (preview only)

Date: 2026-12-17 · Base: origin/master 5961700db · Branch: `build/contracts-ironclad` · Migrations: block 8500-8549
Rule: preview deploy only. Nothing goes to prod or the live DB without a yes.

## Who this is for
- **Salesperson** – wants a signed NDA/MSA today without emailing legal.
- **Lawyer / owner** – wants their positions held without reading every line.
- **Other side (counterparty)** – wants to read, comment and sign from a link, no account.
- **New customer** – has 300 old PDFs and won't switch until they're in.

## What exists today (keep, build on)
`backend/services/accounting-service/contracts.js`: CRUD, submit/decide (approvals), status, versions + restore, contract clauses, obligations, clause playbook (`revenue.clause_playbooks`, 1598), risk calc, e-sign via `docs.sign_requests`.
Screens: `frontend/pages/dashboard/docs/contracts/` index, [id], templates, renewals, compliance, insights.

---

## Phase 1 – Bulk import of old contracts (the switching blocker)
**User story:** "I drop 300 PDFs, and by tomorrow I can search them by party, end date and renewal notice."

- Migration 8500: `docs.contract_imports` (batch: files, counts, status) and `docs.contract_import_items` (file, extracted fields JSON, confidence per field, review status, linked contract id).
- Upload screen `/dashboard/docs/contracts/import`: drag in many PDF/DOCX files, show a progress line per file.
- Extraction, rules first (fits [AI opt-in]): text layer → regex/date rules for parties, effective/end date, auto-renew, notice days, value, currency, governing law. AI pass only if the company has AI on, through `aiFor`.
- Review queue: each item shows the fields side by side with the page they came from; low-confidence fields highlighted; "Accept all high confidence" button; accepted → a real contract (status `active`/`expired`) with the file attached and obligations/renewal created.
- Scanned PDFs without a text layer: flag "needs OCR" rather than guessing.
- **Done when:** 50 sample PDFs import, ≥80% of fields right on clean files, nothing created without a click.

## Phase 2 – Counterparty link (other side works in the browser)
**User story:** "I send one link. They read, comment, suggest changes and sign; I see every move."

- Migration 8510: `docs.contract_shares` (contract, version, email, token hash, expires, permissions: view/comment/suggest/sign, revoked) and `docs.contract_comments` (contract, version, anchor = clause id or text range, author internal/external, body, resolved).
- Public page `/c/[token]`: no login; token is long random, stored hashed, expires, revocable, rate-limited; email one-time code before suggest/sign. Shows only that contract version, never other tenant data (RLS + server-side token check, no service key in the browser).
- Owner side: "Share with other side" on the detail page; activity line (opened, commented, suggested, signed); email alert on every new comment.
- When both sides agree → hands straight to the existing E-sign flow.
- **Done when:** outsider test passes (guessed/expired/revoked token sees nothing; can't reach another contract), full round trip works in preview.

## Phase 3 – Redlining with tracked changes
**User story:** "We both edit the same draft; I see their changes in red and accept or reject each one."

- Store the contract body as structured clauses (already have contract clauses) rather than one blob.
- Migration 8520: `docs.contract_suggestions` (contract, version, clause id, author, kind insert/delete/replace, old text, new text, status open/accepted/rejected, decided by/at).
- Editor on the detail page and on the counterparty page: suggestion mode by default for external people; inline red/green diff; accept/reject per change and "accept all from me".
- Every accept creates a new version (reuse versions + version notes), so history and restore keep working.
- Word round trip: export DOCX with real tracked changes; import a DOCX they edited and turn their tracked changes into suggestions. (Word add-in is later, not this build.)
- Approval reset rule: if an accepted change touches a playbook clause, the contract goes back to "in review".
- **Done when:** two-party edit with 10 changes, accept 6 / reject 4, version history correct, DOCX export opens in Word with tracked changes.

## Phase 4 – Playbook review that suggests the fix
**User story:** "Open the other side's draft and it tells me what's off-playbook and gives me our fallback wording in one click."

- Migration 8530: extend `revenue.clause_playbooks` with positions per clause: preferred / fallback / walk-away text, and "who must approve if we go below fallback".
- Check runs on every new version: each clause matched to a playbook clause → green (preferred), amber (fallback), red (walk-away or missing). Rules first (keywords, numbers like caps/days/%), AI wording match only if AI is on.
- "Use our wording" button creates a suggestion (Phase 3), so the other side sees it as a normal redline.
- Red clause → adds the named approver to the approval route automatically.
- **Done when:** a test MSA with 5 bad clauses gets 5 flags and 5 one-click suggestions; no AI needed for the numeric ones.

## Phase 5 – Our edge: did the deal keep its promises?
Ironclad stops at signature; we hold invoices, stock and projects.
- Migration 8540: link contract terms (rate, cap, SLA, delivery dates) to sales/purchase invoices and deliveries; reuse Promise Keeper 5420 tables where they fit.
- Contract detail shows "Billed vs contract rate", "Delivered on time x/y", "Price above contract" alerts.
- Renewal screen adds "renew / renegotiate / drop" with the reason from real numbers.
- **Done when:** a seeded supplier contract with 3 over-rate invoices shows 3 alerts and a "renegotiate" advice.

---

## Order, size, checks
| Phase | Size | Depends on |
|---|---|---|
| 1 Import | ~4 days | – |
| 2 Counterparty link | ~3 days | – |
| 3 Redlining | ~5 days | 2 for the external side |
| 4 Playbook fixes | ~3 days | 3 (suggestions) |
| 5 Promises | ~3 days | – |

Phases 1, 2 and 5 can run in parallel; 3 then 4 after 2.

Every phase:
- Tests first for the calc/rules files (same pattern as `contract-calc.test.js`), 80%+ on new code.
- Security review on Phase 2 (public, unauthenticated) before any preview link is shared.
- Migrations dry-run on a Supabase branch, not the live DB.
- Check every new import is committed before deploy (tsc passes on uncommitted imports).
- Open every new screen in preview, fill every field.
- Stage files by name, never `git add -A`.

## Not in this build
Word/Outlook add-ins, clickwrap, Slack approvals, no-code workflow designer, Salesforce. Next round.
