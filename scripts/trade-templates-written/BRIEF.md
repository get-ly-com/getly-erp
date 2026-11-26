# Written templates per trade — brief for writers

Goal: every customer-facing template a trade sees reads as if the owner of that exact business wrote it.
Today these are made by rules (base, sector, pack, generated from screens and landing copy). You rewrite them.

## What you get
`in/<code>.json`: the trade's current templates, already resolved for that trade:
`[{"module_key","kind","key","title","body"}]` where kind is `email` (body has `subject` and `body`),
`sms` (body has `body`) or `canned` (body has `replies`: a list).

## What you write
`out/<code>.json`: the same list, same `module_key`/`kind`/`key` for every row, same body shape. Rewrite `title` and the text.

## Voice
- Write as the owner of that business talking to their own customer: a dental receptionist, a plumber, a florist. Use the words that trade uses (patient, guest, client, pet owner, learner, tenant).
- Plain English. Short sentences. One clear point per message. Say exactly what happens next and what the reader should do.
- Specific to the trade: name the real things (a scale and polish, a boiler service, a bouquet for delivery, a puppy's second jab). No generic "your order" when the trade has a better word.
- Warm, not gushing. No exclamation marks except where a real person would (at most one per message).
- Text messages: under 160 characters where you can, never over 300. Start with the business: `{company}: ...`.
- Emails: a subject under 60 characters; body 40-120 words unless the template lists details.
- Canned replies: each one answers one question in 1-3 sentences.

## Never
- No em dashes or en dashes. No "we're excited", "thrilled", "delighted", "seamless", "elevate", "unlock", "journey", "leverage", "don't hesitate", "rest assured", "valued customer", "tailored", "cutting-edge".
- No made-up facts: no prices, times, phone numbers, legal promises or medical advice that the original did not have. If the business must fill something in, keep a `[like this]` fill-in.
- Do not translate; English only.

## Placeholders (must survive)
Keep every `{...}` placeholder that the original has, spelled exactly the same (`{name}`, `{company}`, `{f:exam_date}`, `{invoice_no}`, `{link}`, ...).
You may move them, but not drop, rename or invent new ones. Exception: you may add `{name}` (greeting) and `{company}` (sign-off) where they read naturally. `[...]` fill-ins may be kept, reworded or dropped.

## Check before you finish
`python scripts/trade-templates-written/check.py <code>` must print `OK`. Fix anything it lists.
