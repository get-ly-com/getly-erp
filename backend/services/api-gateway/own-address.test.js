const test = require('node:test');
const assert = require('node:assert');
const { originChecker } = require('./own-address');

const setup = (answers) => {
  const calls = [];
  let time = 0;
  const fetchFn = async (_url, init) => {
    const host = JSON.parse(init.body).p_host;
    calls.push(host);
    const a = answers[host];
    if (a instanceof Error) throw a;
    return { ok: true, json: async () => a ?? null };
  };
  const check = originChecker(['https://app.erpjoy.com'], { url: 'https://db.test/', key: 'k', fetchFn, now: () => time });
  return { check, calls, answers, wait: (ms) => { time += ms; } };
};

test('our own sites pass without asking the database', async () => {
  const s = setup({});
  assert.equal(await s.check('https://app.erpjoy.com'), true);
  assert.deepEqual(s.calls, []);
});

test('a proven company address passes, an unknown one does not', async () => {
  const s = setup({ 'app.alpha.com': { company: 'Alpha' } });
  assert.equal(await s.check('https://app.alpha.com'), true);
  assert.equal(await s.check('https://app.evil.com'), false);
});

test('odd origins are refused without asking', async () => {
  const s = setup({});
  for (const o of [undefined, '', 'null', 'http://app.alpha.com', 'https://app.alpha.com:8443', 'https://app.alpha.com/x', 'https://localhost', 'https://a@app.alpha.com']) assert.equal(await s.check(o), false);
  assert.deepEqual(s.calls, []);
});

test('asks again after a minute, and keeps the last answer through an error', async () => {
  const s = setup({ 'app.alpha.com': { company: 'Alpha' } });
  await s.check('https://app.alpha.com'); await s.check('https://app.alpha.com');
  assert.equal(s.calls.length, 1);
  s.wait(61000); s.answers['app.alpha.com'] = new Error('down');
  assert.equal(await s.check('https://app.alpha.com'), true);
  s.answers['app.alpha.com'] = null;
  assert.equal(await s.check('https://app.alpha.com'), false);
});

test('a flood of made-up addresses causes at most 20 lookups at once', async () => {
  let calls = 0; const waiting = [];
  const check = originChecker([], { url: 'https://db.test', key: 'k', fetchFn: () => { calls += 1; return new Promise((done) => waiting.push(done)); } });
  const answers = Array.from({ length: 200 }, (_, n) => check(`https://a${n}.made.up.com`));
  assert.equal(calls, 20);
  waiting.forEach((done) => done({ ok: true, json: async () => null }));
  assert.ok((await Promise.all(answers)).every((ok) => ok === false));
  const next = check('https://app.real.com');
  assert.equal(calls, 21);
  waiting.at(-1)({ ok: true, json: async () => ({ company: 'Real' }) });
  assert.equal(await next, true);
});
