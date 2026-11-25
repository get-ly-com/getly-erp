# Tier pass (2026-11-20): add the everyday screens real users expect

Same screen rules as BRIEF.md and GOLD.md (4-8 trade-specific fields, a required field, a number field used
by balance, keys ^[a-z_]+$ with no digits, no em dashes, code unique within the sub-industry, select 2-8 options).
Use balance {"count": true} for count-style totals; never sum scores, temperatures, percentages or IDs
(see badkeys.txt). Keep every existing screen unchanged. Max 15 screens per sub-industry.

For each sub-industry in your files, read its existing screens, then ADD a screen only where a practitioner in
that trade would genuinely expect it AND no existing screen already covers it (check names and fields, not just
keywords). Skip what does not fit: a software firm needs no equipment calibration, a mine needs no appointments.

Tier 1 (customer-facing and compliance):
- Bookings / appointments (clinics, salons, gyms, garages, hotels, tutors, viewings, consultations)
- Complaints / feedback (anyone serving customers, patients, guests, students, members)
- Licences / permits / certificates register (regulated trades: health, food, finance, legal, mining, construction, transport, agriculture chemicals)
- Safety incidents (physical work: factories, farms, sites, mines, clinics, kitchens, transport, gyms)
- Returns / warranty / refunds (anyone selling or making goods, repair trades)

Tier 2 (operations):
- Equipment maintenance / calibration (trades that run machines, vehicles, instruments, buildings)
- Quality checks / inspections / assessments (production, care, food, education assessments, construction)

Tier 3 (depth): sub-industries that still have 5 or fewer screens after tiers 1-2 get 1-2 more core
trade-specific record screens from GOLD.md thinking (what the best-run business in that trade records).

Names and fields must use the trade's own words (e.g. "Chair bookings" for a barber, "Guest complaints" for a hotel,
"Pesticide applicator licences" for a crop sprayer, "Kiln maintenance" for a pottery), not generic copy-paste.

Edit only your assigned out/NN.json files with a Python script (load, append, json.dump ensure_ascii=False).
Run `python scripts/industry-screens.py` and fix every problem in your files. Do not commit, deploy or touch the DB.
