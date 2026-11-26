# Brief: translate 1,339 trade names into ONE language

You will be given one target language. The source is four files in `D:\multi-saas-production\scripts\brochures\i18n\trades-src\` (part1.json to part4.json). Each row is `{"code", "name", "sector"}`: `name` is the English name of a line of business, `sector` tells you which sense is meant (for example "Plumbing" in "Specialized construction").

The translated name is printed alone, very large, as the title of a one-page brochure for businesses of that kind, under a small label meaning "Your business". So write what a business owner in a country where the language is spoken would call their own line of business.

Rules
- Heading form: the dictionary/nominative form used on a sign or in a business directory. No article unless the language requires one in headings. Capitalise as the language does for headings (sentence case, not English Title Case). No full stop.
- Use the real local term, not a word-for-word rendering. If local businesses use an English or international term (for example "Fintech", "SaaS", "E-commerce"), keep that term, written the way they write it.
- Keep abbreviations that are used locally (HVAC, IT, AI, 3D...); otherwise expand them into the local term.
- Keep it short: aim for the length of the English or shorter.
- Use the sector to pick the right sense. Do not mention the sector in the output.
- Native script only (no transliteration), correct spelling and diacritics.
- Every one of the codes must appear exactly once. No empty values.

Output
- Work one part at a time. For each source part write `D:\multi-saas-production\scripts\brochures\i18n\trades\<LANG>.part<N>.json`: one JSON object `{ "<code>": "<translated name>", ... }` for the rows of that part, valid UTF-8.
- After writing each part, re-read your file against the source: fix wrong senses, literal renderings, spelling, and inconsistent terms (the same English word should get the same local word across related trades).
- Finally run this check and fix anything it reports:
  `python -I D:\multi-saas-production\scripts\brochures\i18n\check_trades.py <LANG>`
  It merges the parts into `trades\<LANG>.json` when everything is complete.

Report in at most four lines: the check's final line, and up to three trade names you were least sure of.
