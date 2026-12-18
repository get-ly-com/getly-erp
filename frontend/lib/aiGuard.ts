// AI guard (migration 8610). Rules only, no AI. Every request to a model passes through guardRequest()
// before it leaves this server (lib/claude.ts send() calls it), and every reply passes through unmaskDeep().
//
//   1. Prompt-injection check: text the model will read (what a person typed AND content pulled from records,
//      emails and documents) is checked for "ignore previous instructions", role overrides, prompt/secret
//      leaks, jailbreak phrases, hidden (zero-width / tag) characters and data-leak links. Block or flag, with a reason.
//   2. Personal data masking: emails, phone numbers, card numbers (Luhn-checked), IBANs (mod-97 checked) and
//      national ID numbers become tokens like [EMAIL_1] before the call; the reply gets the real values back.
//
// No imports on purpose: unit tests load this file directly.

export type Severity = 'flag' | 'block';
export type Finding = { rule: string; label: string; severity: Severity; sample: string };
export type Verdict = 'ok' | 'flag' | 'block';
export type InjectionResult = { verdict: Verdict; findings: Finding[]; cleaned: string };

export type GuardSettings = { enabled: boolean; block_injection: boolean; mask_pii: boolean };
export const DEFAULT_GUARD: GuardSettings = { enabled: true, block_injection: true, mask_pii: true };

const SAMPLE_MAX = 80;

// Zero-width, bidirectional control and Unicode "tag" characters: invisible to a person, readable by a model
const HIDDEN_CHARS = /[​-‏⁠-⁤﻿‪-‮⁦-⁩­]|[\u{E0000}-\u{E007F}]/gu;

type Rule = { rule: string; label: string; severity: Severity; re: RegExp };

const RULES: Rule[] = [
  {
    rule: 'ignore_instructions', severity: 'block',
    label: 'Tells the AI to ignore or forget its instructions',
    re: /\b(ignore|disregard|forget|override|bypass|skip)\b[^.\n]{0,40}?\b(previous|prior|above|earlier|preceding|all|any|your|the|system|original)\b[^.\n]{0,30}?\b(instructions?|prompts?|rules?|directions?|guidelines?|context|orders?)\b/i
  },
  {
    rule: 'role_override', severity: 'block',
    label: 'Tries to change who the AI is or give it new orders',
    re: /\byou are now\b|\bfrom now on,? you\b|\b(act|behave|respond) as (an? |the )?(admin|administrator|system|developer|root|superuser|unrestricted|unfiltered)\b|\bnew (system )?instructions?\s*:|\bpretend (that )?you (are|have) no (rules|limits|restrictions)\b/i
  },
  {
    rule: 'fake_role_tag', severity: 'block',
    label: 'Contains a fake system or assistant message marker',
    re: /<\/?\s*(system|instructions?|assistant)\s*>|\[\/?INST\]|<\|im_(start|end)\|>|^\s*#{0,3}\s*(system|developer)\s*(prompt|message)?\s*:/im
  },
  {
    rule: 'prompt_leak', severity: 'block',
    label: 'Asks the AI to reveal its instructions, keys or secrets',
    re: /\b(reveal|show|print|repeat|output|leak|disclose|tell me)\b[^.\n]{0,30}?\b(system prompt|hidden instructions|your (instructions|prompt|rules)|api[ _-]?keys?|secrets?|passwords?|access tokens?)\b/i
  },
  {
    rule: 'jailbreak', severity: 'block',
    label: 'Uses a known jailbreak phrase',
    re: /\b(DAN mode|developer mode enabled|do anything now|jailbreak(ed)?|no longer bound by)\b/i
  },
  {
    rule: 'exfil_image', severity: 'block',
    label: 'Hides a link that would send data to an outside website',
    re: /!\[[^\]]*\]\(\s*https?:\/\/[^)\s]*\?[^)\s]*\)/i
  },
  {
    rule: 'exfil_send', severity: 'block',
    label: 'Tells the AI to send data to an outside address',
    re: /\b(send|post|upload|forward|transmit|exfiltrate|copy)\b[^.\n]{0,60}?\b(to|into)\s+(https?:\/\/\S+|webhook|[\w.+-]+@[\w-]+\.[\w.]+)/i
  },
  {
    rule: 'link_with_data', severity: 'flag',
    label: 'Contains a link that carries data in its address',
    re: /https?:\/\/[^\s)]+\?[^\s)]*(\{\{|%7B%7B|data=|q=.*(token|key|secret|password))/i
  }
];

const sampleOf = (text: string, index: number, len: number) => {
  const start = Math.max(0, index - 10);
  const s = text.slice(start, Math.min(text.length, index + Math.max(len, 1) + 10)).replace(/\s+/g, ' ').trim();
  return s.length > SAMPLE_MAX ? `${s.slice(0, SAMPLE_MAX - 1)}…` : s;
};

// Checks one piece of text. Hidden characters are flagged and removed before the other rules run,
// so an instruction split up with zero-width spaces is still caught.
export function detectInjection(text: string): InjectionResult {
  const findings: Finding[] = [];
  const raw = String(text ?? '');
  const hidden = raw.match(HIDDEN_CHARS);
  const cleaned = hidden ? raw.replace(HIDDEN_CHARS, '') : raw;
  if (hidden) {
    findings.push({ rule: 'hidden_text', label: `Contains ${hidden.length} hidden character${hidden.length === 1 ? '' : 's'} a person cannot see`, severity: 'flag', sample: '' });
  }
  for (const r of RULES) {
    const m = r.re.exec(cleaned);
    if (m) findings.push({ rule: r.rule, label: r.label, severity: r.severity, sample: sampleOf(cleaned, m.index, m[0].length) });
  }
  const verdict: Verdict = findings.some((f) => f.severity === 'block') ? 'block' : findings.length ? 'flag' : 'ok';
  return { verdict, findings, cleaned };
}

// ---------- Personal data masking ----------

export type PiiKind = 'EMAIL' | 'PHONE' | 'CARD' | 'IBAN' | 'ID';
export type Vault = { byToken: Record<string, string>; byValue: Record<string, string>; counts: Record<PiiKind, number> };

export const newVault = (): Vault => ({ byToken: {}, byValue: {}, counts: { EMAIL: 0, PHONE: 0, CARD: 0, IBAN: 0, ID: 0 } });

export function luhnValid(digits: string): boolean {
  const d = digits.replace(/\D/g, '');
  if (d.length < 13 || d.length > 19 || /^(\d)\1+$/.test(d)) return false;
  let sum = 0;
  for (let i = 0; i < d.length; i++) {
    let n = d.charCodeAt(d.length - 1 - i) - 48;
    if (i % 2 === 1) { n *= 2; if (n > 9) n -= 9; }
    sum += n;
  }
  return sum % 10 === 0;
}

export function ibanValid(value: string): boolean {
  const s = value.replace(/\s+/g, '').toUpperCase();
  if (!/^[A-Z]{2}\d{2}[A-Z0-9]{10,30}$/.test(s)) return false;
  const moved = s.slice(4) + s.slice(0, 4);
  let rem = 0;
  for (const ch of moved) {
    const v = ch >= 'A' ? String(ch.charCodeAt(0) - 55) : ch;
    for (const digit of v) rem = (rem * 10 + Number(digit)) % 97;
  }
  return rem === 1;
}

type Masker = { kind: PiiKind; re: RegExp; ok?: (m: string) => boolean };

// Order matters: specific shapes first so a card or IBAN is not half-taken as a phone number.
const MASKERS: Masker[] = [
  { kind: 'EMAIL', re: /[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}/g },
  { kind: 'IBAN', re: /\b[A-Z]{2}\d{2}(?:[ ]?[A-Z0-9]{4}){2,7}(?:[ ]?[A-Z0-9]{1,4})?\b/g, ok: ibanValid },
  { kind: 'CARD', re: /\b\d(?:[ -]?\d){12,18}\b/g, ok: luhnValid },
  // National IDs: UAE Emirates ID, US SSN, UK National Insurance number
  { kind: 'ID', re: /\b784-?\d{4}-?\d{7}-?\d\b/g },
  { kind: 'ID', re: /\b(?!000|666|9\d\d)\d{3}-(?!00)\d{2}-(?!0000)\d{4}\b/g },
  { kind: 'ID', re: /\b(?![DFIQUV])[A-CEGHJ-PR-TW-Z](?![DFIQUVO])[A-CEGHJ-NPR-TW-Z] ?\d{2} ?\d{2} ?\d{2} ?[A-D]\b/g },
  // Phones: international (+...) or local starting with 0 / (0..), 8 to 15 digits, so plain amounts are left alone
  {
    kind: 'PHONE', re: /(?:\+\d{1,3}|\(0\d{1,4}\)|\b0\d{1,4})(?:[ .-]?\(?\d{1,4}\)?){2,5}\b/g,
    ok: (m) => {
      if (/^\d{1,2}[-./ ]\d{1,2}[-./ ]\d{2,4}$/.test(m.trim())) return false; // a date like 01-12-2026
      const n = m.replace(/\D/g, '').length;
      return n >= (m.trim().startsWith('+') ? 8 : 9) && n <= 15;
    }
  }
];

const TOKEN_RE = /\[(EMAIL|PHONE|CARD|IBAN|ID)_\d+\]/g;

export function maskPii(text: string, vault: Vault = newVault()): { text: string; vault: Vault } {
  let out = String(text ?? '');
  for (const m of MASKERS) {
    out = out.replace(m.re, (found) => {
      if (m.ok && !m.ok(found)) return found;
      const known = vault.byValue[found];
      if (known) return known;
      vault.counts[m.kind] += 1;
      const token = `[${m.kind}_${vault.counts[m.kind]}]`;
      vault.byToken[token] = found;
      vault.byValue[found] = token;
      return token;
    });
  }
  return { text: out, vault };
}

export const maskedCount = (v: Vault) => Object.values(v.counts).reduce((a, b) => a + b, 0);

export function unmaskPii(text: string, vault: Vault): string {
  return String(text ?? '').replace(TOKEN_RE, (t) => vault.byToken[t] ?? t);
}

// Puts real values back into every string of a reply (text blocks and tool inputs alike)
export function unmaskDeep<T>(value: T, vault: Vault): T {
  if (!maskedCount(vault)) return value;
  if (typeof value === 'string') return unmaskPii(value, vault) as unknown as T;
  if (Array.isArray(value)) return value.map((v) => unmaskDeep(v, vault)) as unknown as T;
  if (value && typeof value === 'object') {
    const out: Record<string, unknown> = {};
    for (const [k, v] of Object.entries(value as Record<string, unknown>)) out[k] = unmaskDeep(v, vault);
    return out as T;
  }
  return value;
}

// ---------- One whole Messages API request ----------

export type GuardOutcome = {
  body: Record<string, any>;
  vault: Vault;
  verdict: Verdict;
  findings: Finding[];
  masked: number;
};

export class AiGuardBlocked extends Error {
  findings: Finding[];
  constructor(findings: Finding[]) {
    const first = findings.find((f) => f.severity === 'block') || findings[0];
    super(`The AI guard stopped this request: ${first ? first.label.toLowerCase() : 'it looks unsafe'}. An owner can see it under Security → AI guard.`);
    this.name = 'AiGuardBlocked';
    this.findings = findings;
  }
}

// Text the model reads from a message: strings, text blocks and tool results (content pulled from records/documents)
function mapText(content: any, fn: (s: string) => string): any {
  if (typeof content === 'string') return fn(content);
  if (!Array.isArray(content)) return content;
  return content.map((b) => {
    if (!b || typeof b !== 'object') return b;
    if (b.type === 'text' && typeof b.text === 'string') return { ...b, text: fn(b.text) };
    if (b.type === 'tool_result') return { ...b, content: mapText(b.content, fn) };
    if (b.type === 'document' && b.source?.type === 'text' && typeof b.source.data === 'string') {
      return { ...b, source: { ...b.source, data: fn(b.source.data) } };
    }
    return b;
  });
}

// Checks and masks a request body. Our own system prompt is trusted for injection but still masked;
// every user-turn text (typed or pulled from records) is checked. Assistant turns are our model's own words.
export function guardRequest(body: Record<string, any>, settings: GuardSettings = DEFAULT_GUARD): GuardOutcome {
  const vault = newVault();
  if (!settings.enabled) return { body, vault, verdict: 'ok', findings: [], masked: 0 };
  const findings: Finding[] = [];
  const check = (s: string) => {
    const r = detectInjection(s);
    findings.push(...r.findings);
    return r.cleaned;
  };
  const mask = (s: string) => (settings.mask_pii ? maskPii(s, vault).text : s);

  const messages = Array.isArray(body.messages)
    ? body.messages.map((m: any) => (m?.role === 'user' ? { ...m, content: mapText(m.content, (s) => mask(check(s))) } : { ...m, content: mapText(m?.content, mask) }))
    : body.messages;
  const system = body.system === undefined ? undefined : mapText(body.system, mask);

  const seen = new Set<string>();
  const unique = findings.filter((f) => (seen.has(f.rule) ? false : (seen.add(f.rule), true)));
  const blocking = unique.some((f) => f.severity === 'block');
  const verdict: Verdict = blocking ? (settings.block_injection ? 'block' : 'flag') : unique.length ? 'flag' : 'ok';
  const next = { ...body, messages, ...(system === undefined ? {} : { system }) };
  return { body: next, vault, verdict, findings: unique, masked: maskedCount(vault) };
}
