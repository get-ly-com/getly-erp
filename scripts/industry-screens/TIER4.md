# Tier 4 pass (2026-11-20): audit-grade records

Same rules as BRIEF.md, GOLD.md and TIERS.md (4-8 trade-specific fields, a required field, a number field used by
balance, keys ^[a-z_]+$ with no digits, no em dashes, code unique within the sub-industry, select 2-8 options,
balance {"count": true} for count-style totals, never sum scores/temperatures/percentages/IDs per badkeys.txt).
Keep every existing screen unchanged. Max 20 screens per sub-industry.

For each sub-industry, read its existing screens (names AND field labels), then ADD a screen only where a
practitioner, regulator, auditor or major customer in that trade would genuinely expect it and nothing existing covers it:

- Risk assessments (task/site/activity risk register: hazard, who is at risk, likelihood, severity, controls, review date)
- Consent and data protection (patient/client/student/member consent, data subject requests, marketing opt-ins)
- Environmental records (waste transfer notes, emissions, spills, effluent, energy and carbon, noise and dust)
- Contracts and SLAs (client contracts, service levels, engagement letters, subcontracts, renewals)
- Staff training and competence (inductions, tickets/cards, CPD, refresher due dates)
- Traceability, recalls and chain of custody (lot/batch trace, recalls, evidence or sample custody)

Skip what does not fit (a software studio needs no effluent log; a sole consultant no chain of custody).
Use the trade's own words ("Hot works risk assessments", "Chair-side consent forms", "Lot trace and recall",
"Driver CPC training"), not generic copy-paste. Edit only your assigned out/NN.json files with a Python
script (load, append, json.dump ensure_ascii=False). Run `python scripts/industry-screens.py` and fix every
problem in your files. Do not commit, deploy or touch the DB.
