# PINT AE (UAE e-invoicing) validation (migration 1031)

Checks the XML from `frontend/lib/pintae.ts` against the official PINT AE 1.0.4 rules.

1. In an empty folder outside the repo, download and unzip:
   - https://docs.peppol.eu/poac/ae/pint-ae/resources.zip into `ae/`
   - https://docs.peppol.eu/poac/ae/pint-ae-sb/resources.zip into `sb/` (self-billing)
2. `pip install lxml saxonche`
3. `node scripts/pintae/samples.mts <out-folder>` writes the samples (and prints any pre-check gaps)
4. `python -I scripts/pintae/validate.py <rules-folder> <out-folder>/*.xml` runs both schematron sets
   (PINT-UBL-validation-preprocessed and PINT-jurisdiction-aligned-rules) per file

Result on 2026-11-22: 9 files (two built from database-shaped data through fromData, plus standard tax invoice with goods and services, zero-rated export in USD with AED
totals, reverse charge, exempt plus standard, credit note, commercial invoice 480, self-billed 389) pass with
0 errors and 0 warnings. The official examples in resources.zip also pass, so the runner is wired correctly.
