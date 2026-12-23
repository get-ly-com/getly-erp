import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { test } from 'node:test';
import ts from 'typescript';

const memory = () => {
  const m = new Map<string, string>();
  return {
    getItem: (k: string) => m.get(k) ?? null,
    setItem: (k: string, v: string) => {
      m.set(k, v);
    },
    removeItem: (k: string) => {
      m.delete(k);
    },
  };
};
(globalThis as any).window = {
  localStorage: memory(),
  sessionStorage: memory(),
  location: { pathname: '/', assign() {} },
};
(globalThis as any).localStorage = (globalThis as any).window.localStorage;

const { scan, covers } = createRequire(import.meta.url)('../scripts/words/scan.js');
const live = await import('../lib/words/live.ts');
const { replaceWord } = await import('../lib/words/replace.ts');

const run = (source: string) => {
  const out = scan(source, 'x.tsx');
  const { diagnostics } = ts.transpileModule(out.code, {
    reportDiagnostics: true,
    compilerOptions: { jsx: ts.JsxEmit.Preserve, target: ts.ScriptTarget.Latest },
    fileName: 'x.tsx',
  });
  assert.deepEqual(
    (diagnostics || []).map((d) => d.messageText),
    [],
    out.code,
  );
  return out;
};
const phrases = (source: string) => run(source).phrases.sort();

test('wraps wording between tags and in label properties', () => {
  const { code } = run(
    'const A = () => <label title="Who pays">Customer <input placeholder="Search" name="customer" /></label>;',
  );
  assert.match(code, /title=\{__w\("Who pays"\)\}/);
  assert.match(code, /\{__w\("Customer", "", " "\)\}/);
  assert.match(code, /name="customer"/);
});

test("never wraps a company's own data", () => {
  assert.deepEqual(
    phrases(
      'const A = ({ c, rows }) => <td title={c.title}>{c.name}{c.label}{rows.map((r) => <b>{r.label}</b>)}{`${c.name}`}</td>;',
    ),
    [],
  );
});

test('trusts a list only when every value is written in the file and nothing is added to it', () => {
  const view = '<p>{LIST.map(({ id, label }) => <b key={id}>{label}</b>)}</p>';
  assert.deepEqual(
    phrases(`const LIST = [{ id: 'a', label: 'Open' }, { id: 'b', label: 'Closed' }]; const A = () => ${view};`),
    ['Closed', 'Open'],
  );
  assert.deepEqual(
    phrases(
      `const A = ({ c }) => { const LIST = [{ id: 'a', label: 'Open' }, { id: 'b', label: c.name }]; return ${view}; };`,
    ),
    [],
  );
  assert.deepEqual(
    phrases(
      `const LIST = [{ id: 'a', label: 'Open' }]; const A = ({ c }) => { LIST.push({ id: 'b', label: c.name }); return ${view}; };`,
    ),
    [],
  );
  assert.deepEqual(
    phrases(
      "const LIST = [{ label: 'Open' }]; const A = ({ rows }) => LIST.map(({ label }) => rows.map((r) => { const label = r.label; return <b>{label}</b>; }));",
    ),
    [],
  );
  assert.deepEqual(
    phrases(
      "const LIST = [{ label: 'Open' }]; const A = ({ rows }) => LIST.map((x) => rows.map((x) => <b>{x.label}</b>));",
    ),
    [],
  );
});

test("a name of its own inside a list is never taken for the list's", () => {
  const list = "const T = ['Open', 'Closed'];";
  assert.deepEqual(
    phrases(`${list} const A = ({ rows }) => T.map((name) => rows.map(({ contact: { name } }) => <td>{name}</td>));`),
    [],
  );
  assert.deepEqual(
    phrases(
      `${list} const A = () => T.map((name) => { function Row({ name }) { return <td>{name}</td>; } return Row; });`,
    ),
    [],
  );
  assert.deepEqual(
    phrases(
      "const T = [{ n: 'Open' }]; const A = ({ c }) => { T.forEach((r) => { r.n = c.name; }); return <p>{T[0].n}{T.map((x) => <b>{x.n}</b>)}</p>; };",
    ),
    [],
  );
  assert.deepEqual(phrases(`${list} const A = () => T.map((name) => [1].map((n) => <td key={n}>{name}</td>));`), [
    'Closed',
    'Open',
  ]);
});

test('reads look-up tables, but not the value they fall back to', () => {
  const { code, phrases: found } = run(
    "const NAMES: Record<string, string> = { a: 'Owner', b: 'Admin' }; const A = ({ role }) => <b>{NAMES[role] || role}</b>;",
  );
  assert.deepEqual(found.sort(), ['Admin', 'Owner']);
  assert.match(code, /\{__w\(NAMES\[role\]\) \|\| role\}/);
});

test('an option keeps saving what it saved before', () => {
  assert.match(
    run('const A = () => <select><option>Customer</option></select>;').code,
    /<option value=\{"Customer"\}>\{__w\("Customer"\)\}/,
  );
  assert.match(
    run("const A = () => ['Paid', 'Open'].map((x) => <option key={x}>{x}</option>);").code,
    /<option value=\{x\} key=\{x\}>\{__w\(x\)\}/,
  );
  assert.match(run('const A = () => <option value="c">Customer</option>;').code, /<option value="c">\{__w/);
  assert.deepEqual(phrases('const A = ({ n }) => <option>Customer {n}</option>;'), []);
});

test('leaves code, styles and marked parts alone, and keeps line numbers', () => {
  assert.deepEqual(
    phrases(
      'const A = () => <div><code>Customer</code><style jsx>{`a { color: red }`}</style><p data-own-words>Customer</p></div>;',
    ),
    [],
  );
  const source = 'const A = () => (\n  <p>\n    Your next\n    invoice&apos;s total\n  </p>\n);\nconst last = 1;';
  const { code, phrases: found } = run(source);
  assert.deepEqual(found, ["Your next invoice's total"]);
  assert.equal(code.split('\n').indexOf('const last = 1;'), source.split('\n').indexOf('const last = 1;'));
});

test('handles sentences with values in them, conditions and messages', () => {
  assert.deepEqual(
    phrases(
      'const A = ({ n, busy }) => <button title={`More modules (${n})`}>{busy ? "Saving…" : `Save ${n} invoices`}</button>;',
    ),
    ['More modules', 'Save', 'Saving', 'invoices'],
  );
  assert.deepEqual(
    phrases(
      "toast.success('Saved', { detail: 'All done' }); setError('Pick a date'); save('Customer'); const a = kind === 'Customer';",
    ),
    ['All done', 'Pick a date', 'Saved'],
  );
  assert.deepEqual(phrases('const A = ({ n }) => <p>item{n === 1 ? "" : "ies"} (by {n})</p>;'), ['by', 'item']);
});

test('covers company screens only', () => {
  const at = (p: string) => covers(`D:\\x\\frontend\\${p.replace(/\//g, '\\')}`);
  for (const p of ['pages/dashboard/crm/index.tsx', 'components/AppShell.tsx', 'components/crm/A.tsx'])
    assert.equal(at(p), true, p);
  assert.equal(covers('/srv/app/pages/dashboard/crm/index.tsx'), true);
  for (const p of [
    'pages/dashboard/platform/index.tsx',
    'pages/dashboard/platform.tsx',
    'components/platform/A.tsx',
    'components/PlatformNav.tsx',
    'pages/shop/x.tsx',
    'pages/dashboard/setup/words.tsx',
    'pages/dashboard/hr/kiosk.tsx',
    'components/words/Editor.tsx',
    'lib/nav.ts',
  ])
    assert.equal(at(p), false, p);
});

test("uses the company's words inside the app, module first", () => {
  live.startWords('t1', '/dashboard/crm');
  assert.equal(live.w('Customer'), 'Customer');
  live.applyWords('t1', {
    version: 1,
    words: [
      ['', 'Customer', 'Patient'],
      ['crm', 'Customer', 'Client'],
      ['', 'New', 'Create'],
    ],
  });
  assert.equal(live.w('Customer'), 'Client');
  assert.equal(live.w('Customer', '', ': '), 'Client: ');
  assert.equal(live.w('Customer:'), 'Client:');
  assert.equal(live.ownWords('Create'), 'New');
  live.enterPage('/dashboard/hr');
  assert.equal(live.w('Customer'), 'Patient');
  assert.equal(live.w(42 as any), 42);
  assert.equal(live.w('constructor'), 'constructor');
  live.enterPage('/shop/abc');
  assert.equal(live.w('Customer'), 'Customer');
});

test("another company in the same tab never sees the last one's wording", async () => {
  live.enterPage('/dashboard/crm');
  live.applyWords('a', { version: 1, words: [['', 'Customer', 'Patient']] });
  let during = '';
  const seen = live.wordsVersion();
  await live.refreshWords('b', async () => {
    during = live.w('Customer');
    return { version: 1, words: [['', 'Customer', 'Guest']] };
  });
  assert.equal(during, 'Customer');
  assert.equal(live.w('Customer'), 'Guest');
  assert.ok(live.wordsVersion() > seen);
  await live.refreshWords('c', async () => ({ version: 1, words: [] }));
  assert.equal(live.w('Customer'), 'Customer');
  // An answer for the last company that arrives late is kept for it, not shown
  let answer: (list: any) => void = () => undefined;
  const late = live.refreshWords(
    'a',
    () =>
      new Promise((done) => {
        answer = done;
      }),
  );
  await live.refreshWords('c', async () => ({ version: 1, words: [] }));
  answer({ version: 2, words: [['', 'Customer', 'Member']] });
  await late;
  live.enterPage('/dashboard/crm');
  assert.equal(live.w('Customer'), 'Customer');
  live.applyWords('t1', {
    version: 1,
    words: [
      ['', 'Customer', 'Patient'],
      ['', 'New', 'Create'],
    ],
  });
  assert.equal(live.ownWords('Create Patient'), 'New Patient');
});

test('newer wording waits for the next page', async () => {
  live.enterPage('/dashboard/hr');
  await live.refreshWords('t1', async () => ({ version: 2, words: [['', 'Customer', 'Guest']] }));
  assert.equal(live.w('Customer'), 'Patient');
  live.enterPage('/dashboard/hr');
  assert.equal(live.w('Customer'), 'Guest');
  await live.refreshWords('t1', async () => ({ version: 3, words: 'nonsense' }) as any);
  live.enterPage('/dashboard/hr');
  assert.equal(live.w('Customer'), 'Guest');
});

test('changes one word in every phrase, keeping capitals, plurals and a or an', () => {
  const pair = { from: 'customer', to: 'attendee', fromMany: 'customers', toMany: 'attendees' };
  assert.equal(replaceWord('Add a customer', pair), 'Add an attendee');
  assert.equal(replaceWord('Customers and a Customer’s order', pair), 'Attendees and an Attendee’s order');
  assert.equal(replaceWord('ALL CUSTOMERS', pair), 'ALL ATTENDEES');
  const typed = { from: 'Customer', to: 'Patient', fromMany: 'Customers', toMany: 'Patients' };
  assert.equal(replaceWord('Your customers and a customer', typed), 'Your patients and a patient');
  assert.equal(replaceWord('New customer', { from: 'Customer', to: 'VIP' }), 'New VIP');
  assert.equal(replaceWord('Customers', { from: 'customer', to: 'patient' }), null);
  assert.equal(replaceWord('Customerless', pair), null);
  assert.equal(replaceWord('An order', { from: 'order', to: 'booking' }), 'A booking');
  assert.equal(replaceWord('C++ (new)', { from: 'c++', to: 'x' }), 'X (new)');
});
