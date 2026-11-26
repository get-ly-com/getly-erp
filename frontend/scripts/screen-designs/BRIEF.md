# 50 screen patterns from top-1% apps — research brief

Get-ly ERP has 17,190 industry record screens (1,339 trades, 97 modules). Every screen is DATA:
`{code, name, link: item|customer, sign, photos, fields:[{key,label,type:text|longtext|number|date|datetime|check|select, options?, required?}], balance}`
plus each record has `status` (open/done/failed/cancelled), `due_on`, `number`, `created_at`, signatures, photos, history.
Sample: `public/data/industry-screens.json` (read a few screens matching your patterns to see real field shapes).

One renderer (`pages/dashboard/accounting/records.tsx`) draws them all. We are giving each screen one of 50 patterns,
each modelled on how the best apps design that kind of screen.

## Your job (per pattern assigned to you)
1. Search Mobbin (`search_screens`, platform `web`, mode `standard`, limit 4-6, output_destination `code`) for that kind of screen.
   Use ONLY top-tier apps: Stripe, Linear, Notion, Airtable, Figma, Slack, Shopify, Calendly, Asana, Monday, Jira/Atlassian, Salesforce,
   HubSpot, Intercom, Zendesk, Front, Gusto, Rippling, Deel, Ramp, Brex, Mercury, Vanta, Drata, incident.io, PagerDuty, Datadog, Sentry,
   Vercel, GitHub, Retool, Attio, Plane, ClickUp, Coda, Loom, Docusign, Ironclad, Toast, Square, ServiceTitan, Procore, Samsara, Flexport,
   ShipBob, Deputy, Lattice, Culture Amp, 15Five, Qualtrics, Typeform, SurveyMonkey, Zocdoc, One Medical, Oura, Whoop, Airbnb, Uber, DoorDash,
   Xero, QuickBooks, Pilot, Carta, Expensify, Navan, Workday, BambooHR, Greenhouse, Ashby, Cal.com, Acuity, Mindbody, ClassPass, Fresha.
   Skip results from small/unknown apps. Search again with the app named (e.g. "Vanta risk register") when results are weak.
2. LOOK at the images. Note the layout ideas that make it best-in-class.
3. Write a spec for the pattern using ONLY this vocabulary (the renderer implements exactly these):

- `list.view`: table | agenda | cards | checklist | board | timeline | matrix | gauge | stepper | chart | ledger | wallet | roster | calendar
  (matrix = likelihood x impact grid; gauge = target vs actual bars; stepper = stage progress per row; chart = line of a measure above a table;
  ledger = running total column; wallet = expiry cards with countdown; roster = people x yes/no grid; calendar = month grid)
- `list.groupBy`: none | day | week | month | status | severity | result | party | title
- `list.sort`: newest | oldest | due | expiry | severity | metric_desc
- `summary` (2-4 tiles), each `calc` from: open | late | failed | done_month | pass_rate | in_range_rate | avg_metric | sum_metric | latest_metric |
  expiring_30 | expired | valid | by_severity_high | unsigned | this_week | today | next_up | sla_breached | active_now | ending_30 | total_records
- `detail.blocks` (ordered) from: properties_row | metric_tiles | checklist | stepper | term_bar | expiry_ring | matrix_cell | timeline | facts | notes | photos | signatures | history
- `form.style`: sections | single | wizard (wizard = one section per step) ; `form.first`: who | when | outcome | measure | checks | notes
- `stages` (for stepper/board): 3-5 short stage names mapped from status, e.g. ["Reported","Investigating","Resolved"]
- `copy`: { primaryVerb (button, e.g. "Log reading", "Raise complaint"), emptyTitle, emptyLine, nextUp (one line shown on a record that needs action) }
- `triggers`: { nameWords: [lowercase words/phrases found in screen NAMES that should get this pattern], fieldHints: [label regex hints] }

## Output
Write ONE file per pattern: `scripts/screen-designs/patterns/<NN>-<slug>.json`:
```json
{ "id": 7, "slug": "risk-assessment", "name": "Risk assessment",
  "references": [{ "app": "Vanta", "mobbin_url": "https://mobbin.com/screens/...", "idea": "5x5 heat grid with counts per cell" }],
  "triggers": { "nameWords": ["risk assessment","risk register","hazard"], "fieldHints": ["likelihood","impact|severity","control"] },
  "list": { "view": "matrix", "groupBy": "severity", "sort": "severity" },
  "summary": [{ "label": "High risks", "calc": "by_severity_high" }, { "label": "Open", "calc": "open" }],
  "detail": { "blocks": ["properties_row","matrix_cell","checklist","facts","notes","photos","signatures","history"] },
  "form": { "style": "sections", "first": "who" },
  "stages": ["Identified","Controlled","Reviewed"],
  "copy": { "primaryVerb": "Assess risk", "emptyTitle": "No risks assessed yet", "emptyLine": "...", "nextUp": "..." } }
```
At least 2 references per pattern, every one from a top-tier app with its real mobbin_url. Do NOT invent URLs.
Do not edit any other file. Reply with a 1-line-per-pattern summary (pattern, view, apps used).
