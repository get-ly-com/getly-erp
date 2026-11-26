# EN 16931 e-invoice validation (migration 990)

Checks the XML from `frontend/lib/en16931.ts` against the official rules.

1. Make an empty folder for the rule packs (outside the repo) and download into it:
   - KoSIT XRechnung validator configuration (XSDs + XRechnung XSLT): `xrechnung-3.0.2-validator-configuration-2026-08-31.zip` from github.com/itplr-kosit/validator-configuration-xrechnung, unzipped to `xr-config/`
   - CEN EN 16931 rules 1.3.17: `en16931-ubl-1.3.17.zip` and `en16931-cii-1.3.17.zip` from github.com/ConnectingEurope/eInvoicing-EN16931, unzipped to `en-ubl/` and `en-cii/`
   - Peppol BIS Billing 3.0.22 source (github.com/OpenPEPPOL/peppol-bis-invoice-3, tag 3.0.22), unzipped to `peppol/`
   - SchXslt 1.10.1 jar from Maven Central (`name.dmaus.schxslt:schxslt`), unzipped to `schxslt/`
2. `pip install lxml saxonche`
3. `node scripts/en16931/samples.mts <out-folder>` writes the sample invoices
4. `python -I scripts/en16931/validate.py <rule-folder> <out-folder>` prints pass/fail per file and rule set

Result on 2026-11-22: 19 files (standard VAT, reverse charge, intra-EU, exempt + tax number only, credit notes) in
XRechnung, ZUGFeRD/Factur-X CII and Peppol BIS all pass XSD and every rule set with 0 errors and 0 warnings.
