// "Why am I seeing this?" on Today: the rule that puts each item on the page, and what takes it off again.
// The to-do rules live in backend/services/analytics-service (business.js and assistant.js) and the approval rules in
// core.approvals_inbox (migrations 888, 8910, 8960, 9350). When a rule changes there, change its line here:
// tests/today-why.test.mts fails if a kind has no explanation or a limit below no longer matches.

export type Why = { rule: string; clears: string };

export const LIMITS = { bankMatchDays: 30, usageDays: 30, restockDays: 14, quietDealDays: 14 };

const TODO_WHY: Record<string, Why> = {
  overdue_invoice: {
    rule: 'This invoice was sent, its due date has passed and money is still owed on it.',
    clears: 'It goes when the invoice is paid in full, credited or voided.'
  },
  bank_match: {
    rule: `A bank line that isn’t matched yet has the same amount as this open invoice or bill, within ${LIMITS.bankMatchDays} days of its dates. It is a likely match, not a certain one.`,
    clears: 'It goes when the bank line is matched or ignored, or the invoice or bill is settled.'
  },
  stock: {
    rule: `At the speed this item went out over the last ${LIMITS.usageDays} days, it has run out or will within ${LIMITS.restockDays} days, the time we allow for a restock.`,
    clears: 'It goes when there is enough stock again, or the item sells more slowly.'
  },
  chat: {
    rule: 'Someone on your website chat or WhatsApp is waiting for a person to reply. The chat is yours, or nobody has taken it yet.',
    clears: 'It goes when someone replies, a colleague takes the chat, or it is closed.'
  },
  leave: {
    rule: 'Someone else’s leave request has no decision yet, and you can see it.',
    clears: 'It goes when the request is approved, turned down or cancelled.'
  },
  pay_run: {
    rule: 'This pay run is still a draft and the month it covers has ended.',
    clears: 'It goes when the pay run is no longer a draft.'
  },
  quiet_deal: {
    rule: `This deal is still open, but nobody has changed it or logged an activity on it for ${LIMITS.quietDealDays} days or more.`,
    clears: 'It goes when you update the deal, log an activity on it, or mark it won or lost.'
  },
  setup: {
    rule: 'This is the next unfinished step in setting up your company.',
    clears: 'It goes when the step is done, or when you hide Getting started.'
  }
};

const DECIDED = 'It goes when the request is decided or withdrawn.';

const APPROVAL_WHY: Record<string, Why> = {
  leave: { rule: 'This leave request is waiting for a decision, and you decide leave for this person.', clears: DECIDED },
  expense: { rule: 'This expense claim was sent in for approval, and you decide claims for this person.', clears: DECIDED },
  bill: { rule: 'This bill is on hold until someone approves it: a bill rule covers it, it doesn’t match its order, or a bill check flagged it. You are allowed to approve it.', clears: 'It goes when the bill is decided, or a new check finds it no longer needs approval.' },
  purchase_order: { rule: 'This purchase order is waiting for approval. Owners and admins approve orders that someone else asked for.', clears: DECIDED },
  purchase_request: { rule: 'This purchase request is waiting for approval, someone else asked for it, and your role can approve it.', clears: DECIDED },
  timesheet: { rule: 'A contractor sent this timesheet for approval, and you are allowed to decide it.', clears: DECIDED },
  job_request: { rule: 'Someone else asked to hire a contractor, and you manage contractors.', clears: DECIDED },
  project_time: { rule: 'These hours were sent in for approval, and you manage the project or all projects.', clears: DECIDED },
  overtime: { rule: 'This overtime request is waiting for a decision, and you decide overtime for this person.', clears: DECIDED },
  staff_loan: { rule: 'This loan or salary advance is waiting for a decision, and you handle staff loans.', clears: DECIDED },
  quote_discount: { rule: 'The discount on this quote needs approval under your pricing rules, and your role can approve it.', clears: 'It goes when the discount is decided or the quote lines change.' },
  contract: { rule: 'This contract is in review and has reached a step that you can approve.', clears: 'It goes when the step is decided or the contract leaves review.' },
  access_request: { rule: 'Someone else asked for extra access. Owners and admins decide these.', clears: DECIDED },
  rota_claim: { rule: 'Someone asked to take a shift that is still open, and you plan the rota for this person.', clears: 'It goes when the claim is decided or withdrawn, or the shift is filled.' },
  spend_request: { rule: 'Someone else asked for a card, a budget or a higher limit, and you handle expenses.', clears: DECIDED },
  stock_change: { rule: 'Your company checks stock changes like this one first. Owners and admins approve changes that someone else asked for.', clears: DECIDED },
  approval_chain: { rule: 'This request has reached a step in an approval chain that your role can decide.', clears: 'It goes when the step is decided or the request is withdrawn.' }
};

const find = (list: Record<string, Why>, kind: string): Why | null => (Object.hasOwn(list, kind) ? list[kind] : null);

export const todoWhy = (kind: string) => find(TODO_WHY, kind);
export const approvalWhy = (kind: string) => find(APPROVAL_WHY, kind);
