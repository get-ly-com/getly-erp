# Landing page templates that convert — brief

One template per sub-industry code. A small business in that trade picks it, swaps in its name,
offer and photos, and publishes. Each page has ONE goal: get the visitor to send the form
(book, get a quote, reserve, register, call back...). Pick the goal that trade really sells on.

## Output
`scripts/landing-templates/out/NN.json` = `{ "<code>": [ <template> ], ... }` (array with one template).

Template:
```json
{
  "key": "book_visit",                 // snake_case goal key
  "goal": "Book a first visit",        // what a sign-up means, shown in the picker
  "title": "...",                      // page title, <=150 chars
  "description": "...",                // search/link preview, <=300 chars
  "thanks": "...",                     // what happens next after sending, specific, <=500
  "blocks": [ ...see order below... ]
}
```

## Block order (the conversion sequence) and exact shapes
1. `{"type":"hero","heading":"","text":"","button":""}` — heading = the OUTCOME the buyer wants, in their words (<=12 words, no company name). text = who it is for + the offer + one friction remover (1-2 sentences). button = first-person action ("Book my visit", "Get my quote"), <=30 chars.
2. `{"type":"text","heading":"","text":""}` — the problem: name the 2-3 real frustrations buyers of this trade have with the usual options. Speak to them ("you"). 2 short paragraphs separated by a blank line.
3. `{"type":"features","heading":"","items":[{"title":"","text":""}]}` — 3 to 6 benefits. Title = the gain, text = the concrete how. Trade-specific, never generic ("quality service", "experienced team" are banned).
4. `{"type":"steps","heading":"How it works","items":[{"title":"","text":""}]}` — exactly 3 steps from sending the form to getting the result. Step 1 is the form.
5. `{"type":"proof","heading":"","text":"","items":[]}` — items MUST be empty. text tells the owner what proof works best for this trade, starting with "Add ": e.g. "Add 2-3 real quotes from patients, with first name and town, and your rating on Google." NEVER write a testimonial, rating, statistic, client name, award or certification.
6. `{"type":"faq","heading":"Questions people ask first","items":[{"title":"question","text":"answer"}]}` — 4 to 6 real objections for this trade (price, timing, trust, what's included, area served, cancellations). Answers honest and general; use "[your ...]" placeholders for facts only the owner knows (prices, hours, area, years). Don't promise specific prices, licences or guarantees.
7. `{"type":"cta","heading":"","text":"","button":""}` — risk reversal: why it's safe to ask now (no obligation, reply time placeholder like "[within 1 working day]"). Button same verb as the hero.
8. `{"type":"form","heading":"","fields":[...],"button":"","consent":"Email me news and offers. You can unsubscribe at any time."}` — fields from name, email, phone, company, message; ask only what this trade needs (B2B adds company; urgent/local trades add phone; quotes add message). Email is always included. heading restates the offer; button same as hero.

## Rules
- Write for the buyer of that trade, not for the business owner. Plain words, short sentences, 2nd person.
- No hype words (revolutionary, world-class, best-in-class, cutting-edge, seamless, unlock), no exclamation marks, no emoji.
- No invented facts: no numbers of customers, years, ratings, prices, awards, certifications, legal or medical claims. Use `[placeholders]` the owner fills.
- Regulated trades (health, finance, legal, pharma, alcohol, firearms, gambling, childcare): keep claims cautious, no outcome promises, no medical/financial advice; mention qualified staff only as "[your qualifications]".
- B2B trades write for a buyer at a company (procurement, ops manager) — goal is usually a quote, demo or site visit.
- Each code gets copy that could only belong to that trade. Two neighbour trades must not read the same.
- Valid JSON, UTF-8, straight quotes inside strings escaped.
