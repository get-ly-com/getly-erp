# Industry screens brief

Goal: every level-3 sub-industry in `scripts/industry-templates/src/NN.json` (items with `"level": 3`)
gets 3-5 work screens (target 4) specific to that trade. ~1,339 sub-industries -> 5,000+ screens.
Examples: Date farming -> Palm register, Pollination log, Harvest batches, Grading and packing.
Dentistry -> Tooth chart, Treatment plans, Lab orders, Sterilisation log.

Output: `scripts/industry-screens/out/NN.json` (same NN as the src file), shape:
{ "<level-3 code>": [ <screen>, ... ], ... }

Screen:
{
  "code": "pollination_log",          // ^[a-z_]+$, max 40 chars, unique within the sub-industry
  "name": "Pollination log",          // plain words, sentence case, max 40 chars
  "link": "item" | "customer",        // what each record belongs to (a palm block/product = item; patient/client = customer)
  "sign": true, "photos": true,
  "fields": [                          // 4-8 fields, all specific to the trade, no generic "notes"-only screens
    {"key": "tree_count", "label": "Trees pollinated", "type": "number", "required": true},
    {"key": "method", "label": "Method", "type": "select", "options": ["Hand", "Mechanical"]},
    ...                                 // types: text|longtext|number|date|check|select (select needs 2-8 options)
  ],
  "balance": {"out": "tree_count", "label": "Trees pollinated to date"}   // running total; "out" (and optional "in",
}                                                                          // subtracted) must be number fields of this screen

Rules: field keys ^[a-z_]+$ and unique per screen; at least one required field; at least one number field
(used by balance). Real terminology a practitioner would use. Never use em dashes. No duplicate screens
copy-pasted across unrelated sub-industries; similar trades may share patterns but adapt names/fields.
Write the JSON with a small Python script (json.dump, ensure_ascii=False, indent=None) to keep files valid.
Then run `python scripts/industry-screens.py` and fix every problem it reports for your files.
