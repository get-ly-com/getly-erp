import test from 'node:test';
import assert from 'node:assert/strict';
import { checkAnswers, jsonIn, perHot, replyDraft, setupIdea, siteOf, wanted } from '@/lib/discoveryFinder';
import { type Ctx, prompt } from '@/lib/discoveryResearch';

test('websites alone mean similar companies, anything else is a request in plain words', () => {
  assert.deepEqual(wanted(' https://www.Acme.com/about '), { kind: 'similar', ask: 'acme.com' });
  assert.deepEqual(wanted('acme.com, beta.co.uk'), { kind: 'similar', ask: 'acme.com, beta.co.uk' });
  assert.equal(wanted('companies like acme.com').kind, 'ask');
  assert.equal(wanted('a.com b.com c.com d.com').kind, 'ask');
  assert.deepEqual(wanted('dental  clinics\nin Dubai'), { kind: 'ask', ask: 'dental clinics in Dubai' });
  assert.deepEqual(wanted('   '), { kind: 'ask', ask: '' });
  assert.equal(wanted('x'.repeat(900)).ask.length, 500);
});

test('a website is reduced to its domain and social networks are refused', () => {
  assert.equal(siteOf('http://shop.acme.co.uk/x?y=1'), 'shop.acme.co.uk');
  for (const bad of ['', 'acme', 'https://linkedin.com/company/acme', 'uk.linkedin.com', 'http://127.0.0.1', 'a b.com', '-acme.com', 'Domain 524']) assert.equal(siteOf(bad), '', bad);
});

test('JSON is found inside a fence or prose, and rubbish gives null', () => {
  assert.deepEqual(jsonIn('Here:\n```json\n{"a":1}\n```'), { a: 1 });
  assert.deepEqual(jsonIn('Sure {"a":{"b":2}} done'), { a: { b: 2 } });
  assert.equal(jsonIn('no json'), null);
  assert.equal(jsonIn('{broken}'), null);
});

test('a setup suggestion needs an offer and a customer, and keeps five distinct segments, best first', () => {
  assert.equal(setupIdea(null), null);
  assert.equal(setupIdea({ offer: 'Software' }), null);
  const seg = (name: string, fit: unknown) => ({ name, who: 'Clinics', why: 'Needs it', fit });
  const idea = setupIdea({ offer: 'Software', ideal_customer: 'Clinics', segments: [seg('A', 20), seg('a', 99), seg('B', 300), seg('', 5), seg('C', 'high'), seg('D', 1), seg('E', 2), seg('F', 3)] });
  assert.deepEqual(idea?.segments.map((s) => [s.name, s.fit]), [['B', 100], ['A', 20], ['E', 2], ['D', 1], ['C', null]]);
});

test('a yes or no counts only with a page read on the company’s own site', () => {
  const company = { id: 'p1', domain: 'acme.com' };
  const checks = ['q1', 'q2', 'q3', 'q4', 'q5'].map((id) => ({ id, question: id }));
  const raw = { answers: [
    { n: 1, answer: 'yes', note: 'Two branches', url: 'https://www.acme.com/about/' },
    { n: 2, answer: 'no', note: 'x', url: 'https://acme.com/never-read' },
    { n: 3, answer: 'yes', note: 'x', url: 'https://evil-acme.com/about' },
    { n: 4, answer: 'maybe', note: 'x', url: 'https://acme.com/about' }
  ] };
  const got = checkAnswers(raw, company, checks, ['https://acme.com/about', 'https://evil-acme.com/about']);
  assert.deepEqual(got.map((a) => a.answer), ['yes', 'unknown', 'unknown', 'unknown', 'unknown']);
  assert.equal(got[1].url, '');
  assert.equal(checkAnswers(null, company, checks, []).length, 5);
});

test('drafts offer the booking link, never greet with an address, and stay empty when no answer should go out', () => {
  assert.match(replyDraft('interested', 'Sara Khan', 'Acme', 'https://x.test/b'), /^Hi Sara,[\s\S]*https:\/\/x\.test\/b$/);
  assert.match(replyDraft('interested', 'info@acme.com', 'Acme', ''), /^Hello,[\s\S]*Which day and time/);
  assert.match(replyDraft('later', 'Acme Clinics', 'Acme Clinics', ''), /^Hello,/);
  for (const kind of ['unsubscribe', 'not_interested', 'out_of_office', 'other', null] as const) assert.equal(replyDraft(kind, 'Sara', 'Acme', ''), '');
});

test('cost per interested reply is blank until there is one', () => {
  assert.equal(perHot(5, 0), null);
  assert.equal(perHot(5, 2), 2.5);
});

test('each kind of search gets its own instructions and the same source rules', () => {
  const ctx = (mode: Ctx['mode'], ask: string): Ctx => ({ run: 'r', mode, ask, max_searches: 5, company: 'Us', offer: 'ERP', ideal_customer: '', countries: ['UAE'], languages: [], known: [], watched: [] });
  const asked = prompt(ctx('ask', 'dental clinics in Dubai')), similar = prompt(ctx('similar', 'acme.com'));
  assert.match(asked, /match this request: dental clinics in Dubai/);
  assert.match(similar, /similar to these good customers: acme\.com/);
  assert.match(similar, /Never return the customers themselves/);
  for (const p of [asked, similar, prompt(ctx('research', ''))]) assert.match(p, /Every claim must cite a source URL/);
  assert.doesNotMatch(prompt(ctx('research', '')), /match this request/);
  // The score decides who outreach picks, so it always measures the ideal customer
  for (const p of [asked, similar]) assert.match(p, /score is 0-100 for fit with the ideal customer/);
  assert.match(prompt({ ...ctx('ask', 'only in Sharjah'), segment: 'Dental clinics' }), /also belong to this customer segment: Dental clinics/);
});
