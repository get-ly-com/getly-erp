# Gold-standard pass

For each sub-industry in your out/NN.json files, ask: what records does the best-run business in this
trade keep (regulator, insurer, auditor, customer and ops needs)? Compare with its current screens and ADD
only the missing ones, so the count reflects real need: a simple trade may stay at 4, a regulated or
complex one (hospitals, dentistry, aviation, food processing, pharma, mining, banks) may reach 8-10.
Typical gaps: compliance/inspection logs, safety incidents, calibration/maintenance, consent/certificates,
quality checks, chain of custody, recalls, training records.

Same screen rules as BRIEF.md (4-8 trade-specific fields, a required field, a number field used by
balance, no digits in keys, no em dashes, code unique within the sub-industry). Keep existing screens
unchanged. Max 10 screens per sub-industry. Edit with a Python script (load, append, dump).
Validate with `python scripts/industry-screens.py`; fix only problems in your files. Do not commit.
Report per file: sub-industries, screens before, screens after, and the min/max per sub-industry.
