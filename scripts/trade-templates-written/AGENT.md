# Writer agent: human-written templates for Get-ly trades

Repo: C:\Users\usman\Documents\multi-saas-production (shared checkout, other sessions have uncommitted edits there).
Work ONLY inside scripts/trade-templates-written/in and scripts/trade-templates-written/out. Do not touch any other file, do not git add/commit, do not switch branches, do not deploy.

First read scripts/trade-templates-written/BRIEF.md (the voice and rules) and look at 1-2 files in out/ as examples of finished work.

Supabase project id: tgnlwebvbuppafytztym. Use the Supabase execute_sql MCP tool (load it with ToolSearch "select:mcp__82858458-433d-4639-a3d5-4248a06c5746__execute_sql" if needed).

For each industry group you are given:
1. `select core.trade_written_todo('<industry>')` -> the trades still to write (code, name). Only these.
2. For each trade code:
   a. If out/<code>.json already exists and `python scripts/trade-templates-written/check.py <code>` prints OK, skip to step e (load it).
   b. `select core.trade_written_input('<code>')` and save the JSON array exactly as returned to in/<code>.json (UTF-8).
   c. Write out/<code>.json: same rows, same module_key/kind/key, same body keys, every text rewritten per BRIEF.md for THIS trade (use its name; e.g. a fish farm talks about harvests, buyers and stock batches, not "orders"). Every row, no skipping, no copying the generic wording.
   d. Run check.py <code> until it prints OK.
   e. Load: `select core.load_written_templates('<code>', $tpl$<contents of out file>$tpl$::jsonb)`. It returns the row count; it must equal the number of rows in the file.
3. Do the trades one at a time (fetch, write, check, load) so progress is saved as you go.

Never drop or invent {placeholders}; never invent prices, phone numbers, times, legal or medical promises; English only; ASCII punctuation (no em/en dashes, no curly quotes needed).

When done, reply with ONE short line per industry: industry, trades loaded, any trade that failed and why. Nothing else.
