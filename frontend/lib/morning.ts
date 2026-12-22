// Server only: the morning email. Everyone can get their own shift, approvals and tasks (scope
// 'personal', migration 9280); owners and managers also get the company's money and agent decisions.
// The numbers come from planning.morning_build (worked out as the person it goes to). When the company opted in to AI, Claude writes a short plain-English opening from
// those numbers (otherwise a rule-based paragraph does); the
// lists underneath are drawn straight from the database so every figure in the email is exact.
// Each pending agent proposal gets signed Approve / Reject links (HMAC, short-lived, single use).
import { createHmac, randomBytes } from 'node:crypto';
import { textOf } from './claude';
import type { AiGate } from './aiGate';
import { sameSecret } from './waServer';
import { wakeKey } from './serverKeys';

export type MorningData = {
  company: string; name: string; date: string; currency: string; tenant: string; user: string;
  cash: { kind: string; amount: number; detail: string; currency?: string; closing?: number; lowest?: number; opening_cash?: number; week_start?: string; customer?: string }[];
  owed: { name: string; total: number; overdue: number; over_60: number }[];
  owed_total: number; overdue_total: number;
  proposals: { id: string; agent: string; title: string; summary: string; total: number | null; currency: string | null; items: number; expires_soon?: boolean }[];
  tasks: { title: string; due_date: string; priority: string; overdue: boolean }[];
  // The person's own part (9280). Missing until that migration is in, and then the email is as before.
  scope?: 'personal' | 'company';
  shifts?: { start: string; end: string; role: string | null; location: string | null }[];
  approvals?: { title: string; detail: string | null; link: string | null; since: string | null }[];
  blocked?: string; // why the company's sign-in rules keep this person's details out of a scheduled email
  failed?: string[]; // parts that couldn't be read: 'shifts', 'approvals', 'tasks'
};

const isPersonal = (d: MorningData) => d.scope === 'personal';
const shiftLine = (s: NonNullable<MorningData['shifts']>[number]) => [`${s.start} to ${s.end}`, s.role, s.location].filter(Boolean).join(', ');

// Staff get no email on a day with nothing in it. Owners always get theirs, and so does anyone we couldn't check properly.
export const nothingToSay = (d: MorningData) =>
  isPersonal(d) && !d.shifts?.length && !d.approvals?.length && !d.tasks.length && !d.failed?.length;

// Yesterday and the week ahead (planning.morning_yesterday, migration 1608). Optional: when the
// function isn't there yet or fails, the email is exactly as before. Money parts are present only
// for owners and admins.
type Sum = { count: number; total: number; usual?: number };
export type MorningExtra = {
  date: string; weekday: string; today: string; money_visible: boolean; currency: string;
  invoiced?: Sum; received?: Sum; paid_out?: Sum;
  bills_due?: { count: number; total: number; late_count: number; items: { vendor: string; number: string | null; due_date: string; amount: number; late: boolean }[] };
  payroll?: { pay_date: string; net: number };
  won: { count: number; total: number | null; titles: string[] };
  low_stock: { count: number; items: { name: string; quantity: number; reorder_level: number }[] };
  tickets: { unanswered: number; late: number };
};

// "Above / below a usual Friday" only when there is a usual to compare with and the gap is real
const vsUsual = (s: Sum | undefined, weekday: string, cur: string) => {
  if (!s || !s.usual || s.usual <= 0) return '';
  const pct = Math.round(((s.total - s.usual) / s.usual) * 100);
  if (Math.abs(pct) < 10) return ` About the same as a usual ${weekday}.`;
  return ` A usual ${weekday} is about ${fmt(s.usual, cur)}.`;
};

// ---- Signed links ---------------------------------------------------------------------------
// MORNING_LINK_SECRET signs the links; without it a key is derived from the server key.
const linkSecret = () => {
  const own = process.env.MORNING_LINK_SECRET || '';
  if (own.length >= 32) return own;
  const server = wakeKey();
  return server.length >= 32 ? createHmac('sha256', server).update('morning-links').digest('hex') : '';
};
export const LINK_HOURS = () => Math.min(72, Math.max(1, Number(process.env.MORNING_LINK_HOURS) || 24));

export type LinkClaims = { t: string; u: string; p: string; a: 1 | 0; e: number; j: string };

export function signLink(c: Omit<LinkClaims, 'e' | 'j'>): string {
  const secret = linkSecret();
  if (!secret) throw new Error('Signed links need MORNING_LINK_SECRET or EINVOICE_SERVER_KEY');
  const claims: LinkClaims = { ...c, e: Math.floor(Date.now() / 1000) + LINK_HOURS() * 3600, j: randomBytes(12).toString('base64url') };
  const body = Buffer.from(JSON.stringify(claims)).toString('base64url');
  return `${body}.${createHmac('sha256', secret).update(body).digest('base64url')}`;
}

export function readLink(token: string): { ok: true; claims: LinkClaims } | { ok: false; error: string } {
  const secret = linkSecret();
  if (!secret) return { ok: false, error: 'Links aren’t switched on for this server' };
  const [body, sig] = String(token || '').split('.');
  if (!body || !sig || !sameSecret(sig, createHmac('sha256', secret).update(body).digest('base64url'))) return { ok: false, error: 'This link isn’t valid' };
  let claims: LinkClaims;
  try { claims = JSON.parse(Buffer.from(body, 'base64url').toString()); } catch { return { ok: false, error: 'This link isn’t valid' }; }
  if (!claims.e || claims.e < Date.now() / 1000) return { ok: false, error: 'This link has expired. Open the proposal in ErpJoy instead.' };
  return { ok: true, claims };
}

// ---- Words ----------------------------------------------------------------------------------
export const esc = (v: unknown) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c] as string));
export const fmt = (n: number | null | undefined, currency: string) => {
  try { return new Intl.NumberFormat('en', { style: 'currency', currency, maximumFractionDigits: 0 }).format(Number(n || 0)); }
  catch { return `${Math.round(Number(n || 0)).toLocaleString('en')} ${currency}`; }
};

const taskNote = (d: MorningData) => `You have ${d.tasks.length} task${d.tasks.length === 1 ? '' : 's'} due today or late.`;
const approvalNote = (n: number) => `${n} request${n === 1 ? ' is' : 's are'} waiting for your approval.`;

function personalNote(d: MorningData) {
  const out: string[] = [];
  if (d.shifts?.length) out.push(`You’re working ${d.shifts.map((s) => `${s.start} to ${s.end}`).join(' and ')} today.`);
  if (d.approvals?.length) out.push(approvalNote(d.approvals.length));
  if (d.tasks.length) out.push(taskNote(d));
  if (!out.length) out.push(d.failed?.length ? 'We couldn’t check everything this morning.' : 'Nothing is waiting for you this morning.');
  return out.join(' ');
}

function plainNote(d: MorningData, x?: MorningExtra | null) {
  if (isPersonal(d)) return personalNote(d);
  const out: string[] = [];
  const short = d.cash.find((c) => c.kind === 'shortfall');
  if (short) out.push(`Cash runs short in the week of ${short.week_start}: you need about ${fmt(short.amount, d.currency)} more to stay above zero.`);
  else out.push('No cash shortfall is forecast in the next 13 weeks.');
  if (x?.received && x.invoiced) out.push(`Yesterday you invoiced ${fmt(x.invoiced.total, x.currency)} and received ${fmt(x.received.total, x.currency)}.`);
  if (x?.bills_due?.count) out.push(`${x.bills_due.count} bill${x.bills_due.count === 1 ? '' : 's'} worth ${fmt(x.bills_due.total, x.currency)} ${x.bills_due.count === 1 ? 'is' : 'are'} due in the next 7 days or already late.`);
  if (d.overdue_total > 0) out.push(`Customers owe ${fmt(d.owed_total, d.currency)}, of which ${fmt(d.overdue_total, d.currency)} is overdue${d.owed[0]?.overdue ? ` (most from ${d.owed[0].name})` : ''}.`);
  if (d.proposals.length) out.push(`${d.proposals.length} thing${d.proposals.length === 1 ? ' is' : 's are'} waiting for your yes or no below.`);
  if (d.approvals?.length) out.push(approvalNote(d.approvals.length));
  if (d.tasks.length) out.push(taskNote(d));
  return out.join(' ');
}

const SYSTEM = `You write the first paragraph of a small-business owner's morning email.
Use only the numbers in the JSON you are given; never invent or round differently than whole currency units.
3 to 5 short sentences, plain words, no jargon, no greeting, no sign-off, no lists, no markdown.
Lead with the most urgent money matter (a cash shortfall first, then overdue customers or bills due), then what is waiting for approval, then today's tasks. Mention yesterday's figures only if they are given.
If nothing is urgent say so briefly.`;

// ai: the company's AI gate (aiFor / aiForServer). Without one (the company has not switched AI on in
// Settings → AI) the opening is the plain rule-based paragraph; the platform key is never used here.
export async function writeNote(d: MorningData, x?: MorningExtra | null, ai?: AiGate | null): Promise<{ text: string; ai: boolean }> {
  if (!ai || isPersonal(d)) return { text: plainNote(d, x), ai: false };
  try {
    const reply = await ai.call({
      max_tokens: 400,
      system: SYSTEM,
      messages: [{ role: 'user', content: JSON.stringify({
        currency: d.currency, date: d.date,
        cash: d.cash.slice(0, 4).map(({ kind, amount, detail }) => ({ kind, amount, detail })),
        owed_total: d.owed_total, overdue_total: d.overdue_total, top_owing: d.owed.slice(0, 3),
        waiting_for_approval: d.proposals.map((p) => ({ title: p.title, amount: ['close', 'triage', 'chase'].includes(p.agent) ? null : p.total })),
        staff_requests_waiting: d.approvals?.length || 0,
        tasks_due: d.tasks.map((t) => ({ title: t.title, late: t.overdue })),
        ...(x ? { yesterday: { invoiced: x.invoiced?.total, received: x.received?.total, deals_won: x.won.count },
                  bills_due_7_days: x.bills_due ? { count: x.bills_due.count, total: x.bills_due.total } : undefined } : {})
      }) }]
    }, { timeoutMs: 15000 }); // the plain wording goes out instead of a late email
    const text = textOf(reply.content).replace(/\s+/g, ' ').trim();
    return text ? { text: text.slice(0, 1200), ai: true } : { text: plainNote(d, x), ai: false };
  } catch {
    return { text: plainNote(d, x), ai: false };
  }
}

// ---- Email ----------------------------------------------------------------------------------
const INK = '#1f2328', MUTED = '#667085', LINE = '#e4e7ec', RED = '#b42318', GREEN = '#067647';

export type Links = Record<string, { approve: string; reject: string }>;

export function linksFor(d: MorningData, origin: string): Links {
  const out: Links = {};
  for (const p of d.proposals.slice(0, 10)) {
    const base = { t: d.tenant, u: d.user, p: p.id };
    out[p.id] = {
      approve: `${origin}/api/morning/decide?k=${signLink({ ...base, a: 1 })}`,
      reject: `${origin}/api/morning/decide?k=${signLink({ ...base, a: 0 })}`
    };
  }
  return out;
}

const heading = (t: string) => `<h2 style="font-size:15px;margin:24px 0 8px;color:${INK}">${esc(t)}</h2>`;
const mutedLine = (t: string) => `<p style="font-size:13px;color:${MUTED};margin:4px 0">${esc(t)}</p>`;
const MOST_APPROVALS = 10;
type Section = { parts: string[]; text: string[] };

// Links come from the database; only a path inside ErpJoy is ever put in the email
const inApp = (link: string | null, origin: string) => (link && /^\/[a-z]/i.test(link) ? `${origin}${link}` : '');

function shiftSection(d: MorningData): Section {
  if (d.failed?.includes('shifts')) {
    const l = 'We couldn’t check your shift. Look at the rota in ErpJoy.';
    return { parts: [heading('Your shift today'), mutedLine(l)], text: ['YOUR SHIFT TODAY', l, ''] };
  }
  if (!d.shifts?.length) return { parts: [], text: [] };
  const lines = d.shifts.map(shiftLine);
  return {
    parts: [heading('Your shift today'), ...lines.map((l) => `<p style="font-size:14px;color:${INK};margin:4px 0">${esc(l)}</p>`)],
    text: ['YOUR SHIFT TODAY', ...lines.map((l) => `- ${l}`), '']
  };
}

function approvalSection(d: MorningData, origin: string): Section {
  const all = d.approvals || [];
  const failed = d.failed?.includes('approvals');
  if (!all.length && !failed) return { parts: [], text: [] };
  const parts = [heading('Waiting for your approval')], text = ['WAITING FOR YOUR APPROVAL'];
  for (const a of all.slice(0, MOST_APPROVALS)) {
    const url = inApp(a.link, origin);
    const title = url ? `<a href="${esc(url)}" style="color:${INK};font-weight:600">${esc(a.title)}</a>` : `<b>${esc(a.title)}</b>`;
    parts.push(`<p style="font-size:14px;color:${INK};margin:8px 0">${title}${a.detail ? `<br><span style="font-size:13px;color:${MUTED}">${esc(a.detail)}</span>` : ''}</p>`);
    text.push(`- ${a.title}${a.detail ? ` (${a.detail})` : ''}`, ...(url ? [`  ${url}`] : []));
  }
  const notes = [
    ...(all.length > MOST_APPROVALS ? [`And ${all.length - MOST_APPROVALS} more on Today in ErpJoy.`] : []),
    ...(failed ? ['We couldn’t check all your approvals. Open Today in ErpJoy to be sure.'] : [])
  ];
  return { parts: [...parts, ...notes.map(mutedLine)], text: [...text, ...notes, ''] };
}

function taskSection(d: MorningData): Section {
  if (d.failed?.includes('tasks')) {
    const l = 'We couldn’t check your tasks. Open My tasks in ErpJoy to be sure.';
    return { parts: [heading('Today'), mutedLine(l)], text: ['TODAY', l] };
  }
  if (!d.tasks.length) return { parts: [heading('Today'), mutedLine('No tasks due today.')], text: ['TODAY', 'No tasks due today.'] };
  const list = d.tasks.slice(0, 15);
  return {
    parts: [heading('Today'), `<ul style="padding-left:18px;margin:4px 0;font-size:13px;color:${INK}">${list.map((t) => `<li style="margin:3px 0">${esc(t.title)}${t.overdue ? ` <span style="color:${RED}">(late, due ${esc(t.due_date)})</span>` : ''}</li>`).join('')}</ul>`],
    text: ['TODAY', ...list.map((t) => `- ${t.title}${t.overdue ? ` (late, due ${t.due_date})` : ''}`)]
  };
}

const page = (d: MorningData, parts: string[], origin: string) => `<!doctype html><html><body style="margin:0;background:#f6f7f9;font-family:-apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif">
  <table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr><td align="center" style="padding:24px 12px">
  <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:600px;background:#fff;border-radius:12px;border:1px solid ${LINE}"><tr><td style="padding:24px">
    <div style="font-size:12px;color:${MUTED}">${esc(d.company)} · ${esc(d.date)}</div>
    <h1 style="font-size:20px;margin:6px 0 16px;color:${INK}">Good morning${d.name ? `, ${esc(d.name)}` : ''}</h1>
    ${parts.join('\n')}
    <p style="font-size:12px;color:${MUTED};margin-top:28px;border-top:1px solid ${LINE};padding-top:12px">
      <a href="${esc(origin)}/dashboard/today" style="color:${MUTED}">Open ErpJoy</a> · <a href="${esc(origin)}/dashboard/morning" style="color:${MUTED}">Change or stop this email</a></p>
  </td></tr></table></td></tr></table></body></html>`;

const noteLine = (note: string) => `<p style="font-size:15px;line-height:1.55;color:${INK};margin:0 0 8px">${esc(note)}</p>`;

function renderPersonal(d: MorningData, note: string, origin: string) {
  const sections = [shiftSection(d), approvalSection(d, origin), taskSection(d)];
  const bits = [
    d.approvals?.length ? `${d.approvals.length} to approve` : '',
    d.tasks.length ? `${d.tasks.length} task${d.tasks.length === 1 ? '' : 's'}` : '',
    d.shifts?.length ? `shift at ${d.shifts[0].start}` : ''
  ].filter(Boolean);
  return {
    subject: bits.length ? `${d.company}: ${bits.join(', ')}` : `${d.company} this morning`,
    html: page(d, [noteLine(note), ...sections.flatMap((s) => s.parts)], origin),
    text: [note, '', ...sections.flatMap((s) => s.text)].join('\n')
  };
}

export function renderMorning(d: MorningData, note: string, links: Links, origin: string, x?: MorningExtra | null) {
  if (isPersonal(d)) return renderPersonal(d, note, origin);
  const cur = d.currency;
  const h = heading, muted = mutedLine;
  const short = d.cash.find((c) => c.kind === 'shortfall');
  const risks = d.cash.filter((c) => c.kind !== 'shortfall').slice(0, 4);
  const parts: string[] = [];
  const text: string[] = [];

  parts.push(noteLine(note));
  text.push(note, '');

  // Yesterday (1608): only what the person may see; skipped when there is nothing to say
  if (x) {
    const xc = x.currency || cur;
    const lines: string[] = [];
    if (x.invoiced) lines.push(`Invoiced ${fmt(x.invoiced.total, xc)} across ${x.invoiced.count} invoice${x.invoiced.count === 1 ? '' : 's'}.${vsUsual(x.invoiced, x.weekday, xc)}`);
    if (x.received) lines.push(`Received ${fmt(x.received.total, xc)} from customers (${x.received.count} payment${x.received.count === 1 ? '' : 's'}).${vsUsual(x.received, x.weekday, xc)}`);
    if (x.paid_out?.count) lines.push(`Paid ${fmt(x.paid_out.total, xc)} to suppliers (${x.paid_out.count} payment${x.paid_out.count === 1 ? '' : 's'}).`);
    if (x.won.count) lines.push(`Won ${x.won.count} deal${x.won.count === 1 ? '' : 's'}${x.won.total ? ` worth ${fmt(x.won.total, xc)}` : ''}: ${x.won.titles.join(', ')}${x.won.count > x.won.titles.length ? ' and more' : ''}.`);
    if (lines.length) {
      parts.push(h(`Yesterday (${x.weekday})`));
      lines.forEach((l) => parts.push(`<p style="font-size:14px;color:${INK};margin:4px 0">${esc(l)}</p>`));
      text.push(`YESTERDAY (${x.weekday.toUpperCase()})`, ...lines.map((l) => `- ${l}`), '');
    }
  }

  parts.push(h('Cash'));
  text.push('CASH');
  if (short) {
    parts.push(`<p style="font-size:14px;color:${RED};margin:4px 0"><b>Shortfall of ${esc(fmt(short.amount, cur))}</b> from the week of ${esc(short.week_start)}.</p>`, muted(short.detail));
    text.push(`Shortfall of ${fmt(short.amount, cur)} from the week of ${short.week_start}.`, short.detail);
    if (short.opening_cash != null) { parts.push(muted(`Cash today: ${fmt(short.opening_cash, cur)}.`)); text.push(`Cash today: ${fmt(short.opening_cash, cur)}.`); }
  } else {
    parts.push(`<p style="font-size:14px;color:${GREEN};margin:4px 0">No shortfall forecast in the next 13 weeks.</p>`);
    text.push('No shortfall forecast in the next 13 weeks.');
  }
  risks.forEach((r) => { parts.push(muted(r.detail)); text.push(`- ${r.detail}`); });

  // Coming up (1608): bills due in the next 7 days, and payroll
  if (x && (x.bills_due?.count || x.payroll)) {
    const xc = x.currency || cur;
    parts.push(h('Coming up this week'));
    text.push('', 'COMING UP THIS WEEK');
    if (x.payroll) {
      const l = `Payroll of ${fmt(x.payroll.net, xc)} is due on ${x.payroll.pay_date}.`;
      parts.push(`<p style="font-size:14px;color:${INK};margin:4px 0">${esc(l)}</p>`); text.push(`- ${l}`);
    }
    if (x.bills_due?.count) {
      const b = x.bills_due;
      parts.push(`<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;font-size:13px">
      <tr><th align="left" style="padding:6px;border-bottom:1px solid ${LINE};color:${MUTED}">Bill to pay</th><th align="left" style="padding:6px;border-bottom:1px solid ${LINE};color:${MUTED}">Due</th><th align="right" style="padding:6px;border-bottom:1px solid ${LINE};color:${MUTED}">Amount</th></tr>
      ${b.items.map((i) => `<tr><td style="padding:6px;border-bottom:1px solid ${LINE}">${esc(i.vendor)}${i.number ? ` <span style="color:${MUTED}">${esc(i.number)}</span>` : ''}</td><td style="padding:6px;border-bottom:1px solid ${LINE};color:${i.late ? RED : INK}">${esc(i.due_date)}${i.late ? ' (late)' : ''}</td><td align="right" style="padding:6px;border-bottom:1px solid ${LINE}">${esc(fmt(i.amount, xc))}</td></tr>`).join('')}
    </table>`, muted(`In all: ${b.count} bill${b.count === 1 ? '' : 's'}, ${fmt(b.total, xc)}${b.late_count ? `, ${b.late_count} already late` : ''}.`));
      b.items.forEach((i) => text.push(`- ${i.vendor}${i.number ? ` ${i.number}` : ''}: ${fmt(i.amount, xc)} due ${i.due_date}${i.late ? ' (late)' : ''}`));
      if (b.count > b.items.length) text.push(`  and ${b.count - b.items.length} more`);
    }
  }

  parts.push(h('Who owes you'));
  text.push('', 'WHO OWES YOU');
  if (d.owed.length) {
    parts.push(`<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;font-size:13px">
      <tr><th align="left" style="padding:6px;border-bottom:1px solid ${LINE};color:${MUTED}">Customer</th><th align="right" style="padding:6px;border-bottom:1px solid ${LINE};color:${MUTED}">Overdue</th><th align="right" style="padding:6px;border-bottom:1px solid ${LINE};color:${MUTED}">Total</th></tr>
      ${d.owed.map((o) => `<tr><td style="padding:6px;border-bottom:1px solid ${LINE}">${esc(o.name)}</td><td align="right" style="padding:6px;border-bottom:1px solid ${LINE};color:${o.overdue > 0 ? RED : INK}">${esc(fmt(o.overdue, cur))}</td><td align="right" style="padding:6px;border-bottom:1px solid ${LINE}">${esc(fmt(o.total, cur))}</td></tr>`).join('')}
    </table>`, muted(`In all: ${fmt(d.owed_total, cur)} owed, ${fmt(d.overdue_total, cur)} overdue.`));
    d.owed.forEach((o) => text.push(`- ${o.name}: ${fmt(o.total, cur)} (${fmt(o.overdue, cur)} overdue)`));
  } else { parts.push(muted('Nobody owes you money right now.')); text.push('Nobody owes you money right now.'); }

  parts.push(h('Waiting for your decision'));
  text.push('', 'WAITING FOR YOUR DECISION');
  if (d.proposals.length) {
    d.proposals.slice(0, 10).forEach((p) => {
      const l = links[p.id];
      // Some agents keep a count, not money, in total
      const amount = p.total && !['close', 'triage', 'chase'].includes(p.agent) ?` · ${fmt(p.total, p.currency || cur)}` : '';
      parts.push(`<div style="border:1px solid ${LINE};border-radius:8px;padding:12px;margin:8px 0">
        <div style="font-size:14px;font-weight:600;color:${INK}">${esc(p.title)}${esc(amount)}</div>
        <div style="font-size:13px;color:${MUTED};margin:4px 0 10px">${esc(p.summary)}</div>
        ${p.expires_soon ? `<div style="font-size:12px;color:${RED};margin:-6px 0 10px">Decide today: the agent's next run (06:15 UTC) may replace this.</div>` : ''}
        ${l ? `<a href="${esc(l.approve)}" style="display:inline-block;background:${GREEN};color:#fff;text-decoration:none;padding:8px 16px;border-radius:6px;font-size:13px;font-weight:600;margin-right:8px">Approve</a><a href="${esc(l.reject)}" style="display:inline-block;background:#fff;color:${RED};border:1px solid ${RED};text-decoration:none;padding:7px 16px;border-radius:6px;font-size:13px;font-weight:600">Reject</a>` : ''}
      </div>`);
      text.push(`- ${p.title}${amount}${p.expires_soon ? ' (decide today)' : ''}`, l ? `  Approve: ${l.approve}\n  Reject: ${l.reject}` : '');
    });
    if (d.proposals.length > 10) parts.push(muted(`And ${d.proposals.length - 10} more in ErpJoy.`));
    parts.push(muted(`Links work once and expire after ${LINK_HOURS()} hours.`));
  } else { parts.push(muted('Your agents have nothing for you to decide.')); text.push('Your agents have nothing for you to decide.'); }

  for (const section of [approvalSection(d, origin), shiftSection(d), taskSection(d)]) {
    if (section.text.length) { parts.push(...section.parts); text.push('', ...section.text); }
  }

  // Also worth a look (1608): low stock and customers waiting for a first reply
  if (x && (x.low_stock.count || x.tickets.unanswered)) {
    parts.push(h('Also worth a look'));
    text.push('', 'ALSO WORTH A LOOK');
    if (x.low_stock.count) {
      const names = x.low_stock.items.map((i) => `${i.name} (${i.quantity} left)`).join(', ');
      const l = `${x.low_stock.count} item${x.low_stock.count === 1 ? ' is' : 's are'} at or below the reorder level: ${names}${x.low_stock.count > x.low_stock.items.length ? ' and more' : ''}.`;
      parts.push(muted(l)); text.push(`- ${l}`);
    }
    if (x.tickets.unanswered) {
      const l = `${x.tickets.unanswered} support ticket${x.tickets.unanswered === 1 ? ' is' : 's are'} waiting for a first reply${x.tickets.late ? `, ${x.tickets.late} past the reply time` : ''}.`;
      parts.push(muted(l)); text.push(`- ${l}`);
    }
  }

  const toApprove = d.proposals.length + (d.approvals?.length || 0);
  const subject = short
    ? `${d.company}: cash short by ${fmt(short.amount, cur)}${toApprove ? `, ${toApprove} to approve` : ''}`
    : `${d.company} this morning${toApprove ? `: ${toApprove} to approve` : ''}`;
  const html = page(d, parts, origin);

  return { subject, html, text: text.filter((x) => x !== undefined).join('\n') };
}

// WhatsApp: short text. Behind MORNING_WHATSAPP=1 and the company's WhatsApp connection.
export function whatsappText(d: MorningData, note: string, origin: string) {
  if (isPersonal(d)) {
    const n = d.approvals?.length || 0;
    return `${d.company} · ${d.date}\n\n${note}\n\n${n ? `${n} waiting for you: ` : ''}${origin}/dashboard/today`.trim().slice(0, 1000);
  }
  return `${d.company} · ${d.date}\n\n${note}\n\n${d.proposals.length ? `${d.proposals.length} waiting for you: ${origin}/dashboard/brain/agents` : ''}`.trim().slice(0, 1000);
}
