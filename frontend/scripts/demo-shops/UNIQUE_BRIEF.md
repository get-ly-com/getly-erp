# Brief: make each demo shop unique and shopper-first

Input: KITS.json (industry key, name, collections, subscribe, preorder) and products-N.json (sample products per kit).
Output per kit key:
{
  "brand": "invented shop name, 1-3 words, max 24 chars. Must sound like a real independent shop in this industry. Must NOT be a known brand, chain or trademark (no Glossier, Sephora, Zara-like names). Avoid the words Shop, Store, Demo. Every brand in your file must be different.",
  "tagline": "max 70 chars, what makes this shop different for its shoppers",
  "lead": "which block the home page opens with after the welcome: one of guide | steps | collections | featured",
  "guide": { "title": "max 50 chars", "text": "max 420 chars. A practical buying guide for THIS industry's shoppers, the thing they worry about before buying: size and fit, shade matching, freshness and storage, compatibility, care, choosing the right size for a pet, how to pick a gift, etc. Concrete, helpful, plain English." },
  "steps": { "title": "max 50 chars", "cards": [ { "title": "max 32 chars", "text": "max 110 chars" } x exactly 3 ] , "about": "how buying works here from the shopper's side, e.g. choose, (subscribe or pre-order if this kit has it), track your order" }
}

What the shop really supports (only promise these): buy once; subscribe and save on a repeat the shopper picks (only if the kit has subscribe); cancel a subscription from the link on the order confirmation, or message the shop to change or skip; pre-orders with an expected ship date (only if the kit has preorder); "email me when it is back" alerts on sold-out items; saved items list; reviews; an order tracking link; a returns request page; product options like size and colour; delivery, or pickup with a collection time slot; pay by card, bank transfer or pay on delivery; one free-text note at checkout.
Never promise: accounts or logging in, self-serve skip/pause/swap, gift wrap options at checkout (only via the note), choosing a delivery date at checkout, live chat, free delivery or specific delivery times, money-back guarantees, health/medical/safety claims.

Style: warm, plain, everyday English a shop owner would keep. No em dashes. Never use square brackets. No brand names of real companies anywhere.
