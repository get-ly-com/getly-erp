// Lists every phrase a company can change, and which modules show it, for the Words and language screen.
// Runs before each build (npm run build), so new screens are picked up without anyone keeping a list.
//   node scripts/words/catalogue.js        writes public/words/catalogue.json
const fs = require('node:fs');
const path = require('node:path');
const { scan, covers, split } = require('./scan');

const root = path.join(__dirname, '../..');
const EVERYWHERE = '';
// A phrase used in more modules than this is shown once, as "Everywhere"
const MANY = 4;
// Far fewer than this means the build isn't finding our screens, and nobody's wording would work
const FEWEST = 10000;

const files = (dir) =>
  fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const full = path.join(dir, entry.name);
    return entry.isDirectory() ? files(full) : /\.tsx?$/.test(entry.name) ? [full] : [];
  });

const cache = new Map();
const find = (from, target) => {
  const base = target.startsWith('@/')
    ? path.join(root, target.slice(2))
    : target.startsWith('.')
      ? path.resolve(path.dirname(from), target)
      : null;
  if (!base) return null;
  if (!cache.has(base))
    cache.set(
      base,
      ['.tsx', '.ts', '/index.tsx', '/index.ts']
        .map((end) => path.normalize(base + end))
        .find((file) => fs.existsSync(file)) || null,
    );
  return cache.get(base);
};

function build() {
  const info = new Map();
  const read = (file) => {
    if (!info.has(file)) {
      const source = fs.readFileSync(file, 'utf8');
      const imports = [...source.matchAll(/(?:from\s*|import\s*\(\s*)['"]([^'"]+)['"]/g)]
        .map((match) => find(file, match[1]))
        .filter(Boolean);
      info.set(file, { imports, phrases: covers(file) ? scan(source, file).phrases : [] });
    }
    return info.get(file);
  };
  const reach = (start, into = new Set()) => {
    const queue = [start];
    while (queue.length) {
      const file = queue.pop();
      if (into.has(file)) continue;
      into.add(file);
      queue.push(...read(file).imports);
    }
    return into;
  };

  const found = new Map();
  const add = (phrase, area) => found.set(phrase, (found.get(phrase) || new Set()).add(area));

  // The frame around every page, its menus and the shared pieces it uses
  const shell = reach(path.join(root, 'components/AppShell.tsx'));
  for (const file of shell) read(file).phrases.forEach((phrase) => add(phrase, EVERYWHERE));
  // The menu itself: module, group and section names
  const nav = fs.readFileSync(path.join(root, 'lib/nav.ts'), 'utf8');
  for (const [, , text] of nav.matchAll(/\b(name|label): '((?:[^'\\]|\\.)+)'/g)) {
    const part = split(text.replace(/\\(.)/g, '$1'));
    if (part) add(part.core, EVERYWHERE);
  }

  const pages = path.join(root, 'pages/dashboard');
  const areas = new Map();
  for (const file of files(pages)) {
    if (!covers(file)) continue;
    const area = path
      .relative(pages, file)
      .split(path.sep)[0]
      .replace(/\.tsx$/, '');
    if (area.startsWith('[')) continue;
    if (!areas.has(area)) areas.set(area, new Set());
    reach(file, areas.get(area));
  }
  for (const [area, reached] of areas)
    for (const file of reached) if (!shell.has(file)) read(file).phrases.forEach((phrase) => add(phrase, area));

  const names = [...areas.keys()].sort();
  const phrases = [...found]
    .map(([phrase, where]) => [
      phrase,
      ...(where.has(EVERYWHERE) || where.size > MANY ? [] : [...where].map((area) => names.indexOf(area))),
    ])
    .sort(([a], [b]) =>
      a.toLowerCase() < b.toLowerCase() ? -1 : a.toLowerCase() > b.toLowerCase() ? 1 : a < b ? -1 : 1,
    );
  return { areas: names, phrases };
}

if (require.main === module) {
  const started = Date.now();
  const list = build();
  if (list.phrases.length < FEWEST)
    throw new Error(`Words: only ${list.phrases.length} phrases found. Check covers() in scripts/words/scan.js`);
  const out = path.join(root, 'public/words');
  fs.mkdirSync(out, { recursive: true });
  fs.writeFileSync(path.join(out, 'catalogue.json'), JSON.stringify(list));
  console.log(`Words: ${list.phrases.length} phrases in ${list.areas.length} modules (${Date.now() - started} ms)`);
}

module.exports = { build };
