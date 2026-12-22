// Finds the wording ErpJoy itself puts on a screen, and wraps it so a company can change it (Setup, Words and language).
//
// Only text written in the source code is ever wrapped: JSX text, text in label-like properties, and values read from a
// constant in the same file whose every value is written there. Anything else ({customer.name}) is left alone, so
// a record can never be reworded, even when it is spelled the same as a label.
//
// Used twice: by loader.js while the app is built, and by catalogue.js to list the phrases for the editor.
const ts = require('typescript');

const RUNTIME = '@/lib/words/live';
const CALL = '__w';
// Properties that hold wording people read. Not name, value, text or message: those can be saved or sent.
const TEXT_PROPS = new Set([
  'title',
  'placeholder',
  'aria-label',
  'label',
  'alt',
  'heading',
  'subtitle',
  'line',
  'detail',
  'hint',
  'description',
  'confirmLabel',
  'cancelLabel',
  'data-tip',
  'empty',
]);
const SKIP_TAGS = new Set(['style', 'script', 'code', 'pre', 'kbd', 'title', 'textarea', 'Head']);
const ERROR_SETTERS = /^set(Error|Notice|Problem)$/;
const LIST_CALLS = new Set(['filter', 'slice', 'concat', 'reverse', 'sort']);
const EDGES = /^([\s·•:,;.)–—-]*)([\s\S]*?)([\s·•:,;(–—…-]*)$/;
const PLURAL_END = /^(es|ies|ed|ing)$/;
const ENTITIES = {
  amp: '&',
  lt: '<',
  gt: '>',
  quot: '"',
  apos: "'",
  nbsp: '\u00a0',
  hellip: '…',
  mdash: '—',
  ndash: '–',
  rsquo: '’',
  lsquo: '‘',
  rdquo: '”',
  ldquo: '“',
  middot: '·',
  bull: '•',
  times: '×',
  rarr: '→',
  larr: '←',
  copy: '©',
  pound: '£',
  euro: '€',
};

const decode = (text) => {
  let ok = true;
  const out = text.replace(/&(#x?[0-9a-f]+|[a-z]+[0-9]*);/gi, (all, name) => {
    if (name[0] === '#')
      return String.fromCodePoint(/^#x/i.test(name) ? parseInt(name.slice(2), 16) : Number(name.slice(1)));
    if (Object.hasOwn(ENTITIES, name)) return ENTITIES[name];
    ok = false;
    return all;
  });
  return ok ? out : null;
};

// The same whitespace rules React's compiler applies to text between tags
const jsxText = (raw) => {
  const lines = raw.split(/\r\n|\n|\r/);
  const kept = [];
  lines.forEach((line, n) => {
    let text = line.replace(/\t/g, ' ');
    if (n > 0) text = text.replace(/^ +/, '');
    if (n < lines.length - 1) text = text.replace(/ +$/, '');
    if (text) kept.push(text);
  });
  return kept.join(' ');
};

// "Backups (" is the phrase "Backups" with " (" after it
const split = (text) => {
  let [, lead, core, tail] = EDGES.exec(text);
  // Half of a pair of brackets belongs to what comes before or after: "(by" in "(by {name})"
  if (core.startsWith('(') && !core.includes(')')) {
    lead += '(';
    core = core.slice(1);
  }
  if (core.endsWith(')') && !core.includes('(')) {
    tail = `)${tail}`;
    core = core.slice(0, -1);
  }
  return /\p{L}{2}/u.test(core) && core.length <= 300 && !/[\u0000-\u001f]/.test(core) && !PLURAL_END.test(core)
    ? { lead, core, tail }
    : null;
};

function scan(source, fileName) {
  const file = ts.createSourceFile(fileName, source, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX);
  const edits = [];
  const phrases = new Set();
  const start = (node) => node.getStart(file);
  const edit = (from, to, text) => edits.push({ from, to, text });

  const call = (text) => {
    const parts = split(text);
    if (!parts) return null;
    phrases.add(parts.core);
    const args = [parts.core, parts.lead, parts.tail];
    while (args.length > 1 && !args[args.length - 1]) args.pop();
    return `${CALL}(${args.map((arg) => JSON.stringify(arg)).join(', ')})`;
  };

  // Constants declared once in this file. A name used twice could mean something else, so it is not trusted.
  const constants = new Map();
  const seen = new Map();
  // Names made by const or let: one can hide a list item's name further in, so those are not trusted as list items
  const variables = new Set();
  const CHANGES = new Set(['push', 'unshift', 'splice', 'fill']);
  const changed = new Set();
  // x.label = customer.name: x may be an item of any list, so no list is trusted for that property
  const setProps = new Set();
  const rootName = (node) => {
    while (
      node &&
      (ts.isPropertyAccessExpression(node) || ts.isElementAccessExpression(node) || ts.isNonNullExpression(node))
    )
      node = node.expression;
    return node && ts.isIdentifier(node) ? node.text : '';
  };
  const collect = (node) => {
    if (ts.isCallExpression(node)) {
      // rows.push(customer.name), Object.assign(LABELS, saved): no longer only what is written here
      if (ts.isPropertyAccessExpression(node.expression) && CHANGES.has(node.expression.name.text))
        changed.add(rootName(node.expression.expression));
      if (/^Object\.assign$/.test(node.expression.getText(file)) && node.arguments[0])
        changed.add(rootName(node.arguments[0]));
    }
    if (
      ts.isBinaryExpression(node) &&
      node.operatorToken.kind === ts.SyntaxKind.EqualsToken &&
      !ts.isIdentifier(node.left)
    ) {
      changed.add(rootName(node.left));
      if (ts.isPropertyAccessExpression(node.left)) setProps.add(node.left.name.text);
      if (ts.isElementAccessExpression(node.left) && ts.isStringLiteral(node.left.argumentExpression))
        setProps.add(node.left.argumentExpression.text);
    }
    if (
      (ts.isVariableDeclaration(node) || ts.isParameter(node) || ts.isBindingElement(node)) &&
      ts.isIdentifier(node.name)
    ) {
      seen.set(node.name.text, (seen.get(node.name.text) || 0) + 1);
      let root = node;
      while (ts.isBindingElement(root)) root = root.parent.parent;
      if (ts.isVariableDeclaration(root)) variables.add(node.name.text);
      if (
        ts.isVariableDeclaration(node) &&
        node.initializer &&
        ts.isVariableDeclarationList(node.parent) &&
        node.parent.flags & ts.NodeFlags.Const
      )
        constants.set(node.name.text, node.initializer);
    }
    ts.forEachChild(node, collect);
  };
  collect(file);

  const bare = (node) => {
    while (
      node &&
      (ts.isParenthesizedExpression(node) ||
        ts.isAsExpression(node) ||
        ts.isSatisfiesExpression(node) ||
        ts.isNonNullExpression(node) ||
        ts.isTypeAssertionExpression(node))
    )
      node = node.expression;
    return node;
  };
  const isText = (node) => ts.isStringLiteral(node) || ts.isNoSubstitutionTemplateLiteral(node);
  const keyOf = (name) =>
    ts.isIdentifier(name) || ts.isStringLiteral(name) || ts.isNumericLiteral(name) ? name.text : null;
  const all = (list, depth) => {
    const out = [];
    for (const item of list) {
      const found = valuesOf(item, depth);
      if (!found) return null;
      out.push(...found);
    }
    return out;
  };
  const elements = (arrays, depth) => {
    const out = [];
    for (const array of arrays) {
      if (!ts.isArrayLiteralExpression(array)) return null;
      for (const item of array.elements) {
        const found = ts.isSpreadElement(item)
          ? (() => {
              const inner = valuesOf(item.expression, depth);
              return inner && elements(inner, depth);
            })()
          : valuesOf(item, depth);
        if (!found) return null;
        out.push(...found);
      }
    }
    return out;
  };
  // The values a property can have. Missing on some items is fine; a spread or a computed name is not.
  const property = (objects, key, depth) => {
    if (key !== null && setProps.has(key)) return null;
    const out = [];
    for (const object of objects) {
      if (!ts.isObjectLiteralExpression(object)) return null;
      for (const prop of object.properties) {
        if (ts.isSpreadAssignment(prop) || !prop.name) return null;
        const name = keyOf(prop.name);
        if (name === null) return null;
        if (key !== null && name !== key) continue;
        const found = ts.isPropertyAssignment(prop) ? valuesOf(prop.initializer, depth) : null;
        if (!found) return null;
        out.push(...found);
      }
    }
    return out;
  };

  // Every name a function's parameters make, however deep: ({ contact: { name } }) makes name
  const binds = (name, id) =>
    ts.isIdentifier(name)
      ? name.text === id
      : name.elements.some((item) => ts.isBindingElement(item) && binds(item.name, id));

  // What a name stands for inside LIST.map((name) => ...)
  const fromCallback = (id, depth) => {
    for (let node = id.parent; node; node = node.parent) {
      if (!ts.isFunctionLike(node) || !node.parameters.some((item) => binds(item.name, id.text))) continue;
      if (!ts.isArrowFunction(node) && !ts.isFunctionExpression(node)) return null;
      const param = node.parameters[0];
      const mapped =
        ts.isCallExpression(node.parent) &&
        node.parent.arguments[0] === node &&
        ts.isPropertyAccessExpression(node.parent.expression) &&
        ['map', 'flatMap'].includes(node.parent.expression.name.text)
          ? node.parent.expression.expression
          : null;
      const list = () => {
        const arrays = mapped && valuesOf(mapped, depth);
        return arrays && elements(arrays, depth);
      };
      if (ts.isIdentifier(param.name)) {
        if (param.name.text === id.text) return list();
      } else {
        const part = param.name.elements.find(
          (item) => ts.isBindingElement(item) && ts.isIdentifier(item.name) && item.name.text === id.text,
        );
        if (part) {
          if (part.dotDotDotToken || part.initializer) return null;
          const items = list();
          if (!items) return null;
          if (ts.isObjectBindingPattern(param.name))
            return property(items, part.propertyName ? keyOf(part.propertyName) : id.text, depth);
          const index = param.name.elements.indexOf(part);
          const picked = items.map((item) =>
            ts.isArrayLiteralExpression(item) && !item.elements.some(ts.isSpreadElement) ? item.elements[index] : null,
          );
          return picked.every(Boolean) ? all(picked, depth) : null;
        }
      }
      return null;
    }
    return undefined;
  };

  // Every value an expression can have, when all of them are written in this file; otherwise null
  function valuesOf(expression, depth = 0) {
    const node = bare(expression);
    if (!node || depth > 12) return null;
    const next = depth + 1;
    if (isText(node) || ts.isObjectLiteralExpression(node) || ts.isArrayLiteralExpression(node)) return [node];
    if (ts.isConditionalExpression(node)) return all([node.whenTrue, node.whenFalse], next);
    if (ts.isIdentifier(node)) {
      const bound = fromCallback(node, next);
      if (bound !== undefined) return variables.has(node.text) ? null : bound;
      return seen.get(node.text) === 1 && !changed.has(node.text) && constants.has(node.text)
        ? valuesOf(constants.get(node.text), next)
        : null;
    }
    if (ts.isPropertyAccessExpression(node)) {
      const objects = valuesOf(node.expression, next);
      return objects && property(objects, node.name.text, next);
    }
    if (ts.isElementAccessExpression(node)) {
      const from = valuesOf(node.expression, next);
      if (!from || !from.length) return null;
      if (from.every(ts.isArrayLiteralExpression)) return elements(from, next);
      return property(from, isText(node.argumentExpression) ? node.argumentExpression.text : null, next);
    }
    if (ts.isCallExpression(node) && ts.isPropertyAccessExpression(node.expression)) {
      const { expression: target, name } = node.expression;
      if (ts.isIdentifier(target) && target.text === 'Object' && name.text === 'entries') return null;
      if (LIST_CALLS.has(name.text) && name.text !== 'concat') return valuesOf(target, next);
    }
    return null;
  }

  // Wraps the wording an expression can end up showing. Conditions and other calls are left alone.
  const wrap = (expression) => {
    const node = bare(expression);
    if (!node) return;
    if (isText(node)) {
      const text = call(node.text);
      if (text) edit(start(node), node.end, text);
    } else if (ts.isConditionalExpression(node)) {
      wrap(node.whenTrue);
      wrap(node.whenFalse);
    } else if (ts.isBinaryExpression(node)) {
      const kind = node.operatorToken.kind;
      if (kind === ts.SyntaxKind.BarBarToken || kind === ts.SyntaxKind.QuestionQuestionToken) {
        wrap(node.left);
        wrap(node.right);
      } else if (kind === ts.SyntaxKind.AmpersandAmpersandToken) wrap(node.right);
    } else if (ts.isTemplateExpression(node)) {
      // `More modules (${n})`: each written part is a phrase, like text between tags
      const piece = (part, close) => {
        const text = part.text && call(part.text);
        if (text) edit(start(part) + 1, part.end - close, `\${${text}}`);
      };
      piece(node.head, 2);
      node.templateSpans.forEach(({ literal }) => piece(literal, ts.isTemplateTail(literal) ? 1 : 2));
    } else if (ts.isIdentifier(node) || ts.isPropertyAccessExpression(node) || ts.isElementAccessExpression(node)) {
      const values = valuesOf(node);
      if (!values || !values.length || !values.every(isText)) return;
      const cores = values.map((value) => split(value.text)).filter(Boolean);
      if (!cores.length) return;
      cores.forEach(({ core }) => phrases.add(core));
      edit(start(node), start(node), `${CALL}(`);
      edit(node.end, node.end, ')');
    }
  };

  const wrapProps = (object) =>
    object.properties.forEach((prop) => {
      if (ts.isPropertyAssignment(prop) && TEXT_PROPS.has(keyOf(prop.name))) wrap(prop.initializer);
    });

  // Without a value, the browser saves an option's text. Pin the original so new wording never changes what is saved.
  const pinOption = (element) => {
    const opening = element.openingElement;
    const attributes = opening.attributes.properties;
    if (attributes.some((item) => ts.isJsxSpreadAttribute(item))) return false;
    if (attributes.some((item) => item.name.getText(file) === 'value')) return true;
    const children = element.children.filter((child) => !(ts.isJsxText(child) && !jsxText(child.text)));
    if (children.length !== 1) return false;
    const [child] = children;
    let value = null;
    if (ts.isJsxText(child)) {
      const text = decode(jsxText(child.text));
      value = text === null ? null : JSON.stringify(text);
    } else if (ts.isJsxExpression(child) && child.expression) {
      const node = bare(child.expression);
      if (isText(node) || ts.isIdentifier(node) || ts.isPropertyAccessExpression(node)) value = node.getText(file);
    }
    if (value === null) return false;
    edit(opening.tagName.end, opening.tagName.end, ` value={${value}}`);
    return true;
  };

  const visit = (node) => {
    if (ts.isJsxElement(node)) {
      const opening = node.openingElement;
      const tag = opening.tagName.getText(file);
      const optedOut = opening.attributes.properties.some(
        (item) => ts.isJsxAttribute(item) && item.name.getText(file) === 'data-own-words',
      );
      if (SKIP_TAGS.has(tag) || optedOut) return;
      if (tag === 'option' && !pinOption(node)) return;
    }
    if (ts.isJsxText(node)) {
      const text = decode(jsxText(node.text));
      const wrapped = text && call(text);
      if (wrapped) edit(node.pos, node.end, `{${wrapped}${'\n'.repeat((node.text.match(/\n/g) || []).length)}}`);
      return;
    }
    if (ts.isJsxAttribute(node) && node.initializer) {
      const name = node.name.getText(file);
      if (ts.isStringLiteral(node.initializer)) {
        const raw = TEXT_PROPS.has(name) ? source.slice(start(node.initializer) + 1, node.initializer.end - 1) : '';
        const text = raw && !/[\r\n]/.test(raw) ? decode(raw) : null;
        const wrapped = text && call(text);
        if (wrapped) edit(start(node.initializer), node.initializer.end, `{${wrapped}}`);
        return;
      }
      if (ts.isJsxExpression(node.initializer) && node.initializer.expression) {
        const value = bare(node.initializer.expression);
        if (TEXT_PROPS.has(name)) wrap(value);
        else if (['action', 'secondary'].includes(name) && ts.isObjectLiteralExpression(value)) wrapProps(value);
      }
    }
    if (ts.isJsxExpression(node) && node.expression && !ts.isJsxAttribute(node.parent)) wrap(node.expression);
    if (ts.isCallExpression(node)) {
      const callee = node.expression;
      const isToast =
        ts.isPropertyAccessExpression(callee) &&
        ts.isIdentifier(callee.expression) &&
        callee.expression.text === 'toast' &&
        ['success', 'error', 'info'].includes(callee.name.text);
      if (isToast || (ts.isIdentifier(callee) && ERROR_SETTERS.test(callee.text))) {
        if (node.arguments[0]) wrap(node.arguments[0]);
        if (isToast && node.arguments[1] && ts.isObjectLiteralExpression(node.arguments[1]))
          wrapProps(node.arguments[1]);
      }
    }
    ts.forEachChild(node, visit);
  };
  visit(file);

  if (!phrases.size) return { code: source, phrases: [] };
  // Last edit first, so earlier positions stay right. Two at the same place keep the order they were made in.
  let code = source;
  edits
    .map((item, order) => ({ ...item, order }))
    .sort((a, b) => b.from - a.from || b.to - a.to || b.order - a.order)
    .forEach(({ from, to, text }) => {
      code = code.slice(0, from) + text + code.slice(to);
    });
  // At the end, so line numbers in error reports stay the same
  return { code: `${code}\nimport { w as ${CALL} } from '${RUNTIME}';\n`, phrases: [...phrases] };
}

// Which files hold company screens. Platform admin and the editor itself keep their own wording, and so does
// the clock-in kiosk: it is drawn on the server and never signs in to a company, so it could show two wordings at once.
const covers = (path) => {
  const p = path.replace(/\\/g, '/');
  // Not tied to the folder's name: on-premises copies are built elsewhere
  return (
    /\/(components|pages\/dashboard)\/.*\.tsx$/.test(p) &&
    !/\/node_modules\//.test(p) &&
    !/\/(pages\/dashboard|components)\/(platform\b|words\b)|\/setup\/words\.tsx$|\/hr\/kiosk\.tsx$|\/Platform[A-Z][^/]*\.tsx$/.test(
      p,
    )
  );
};

module.exports = { scan, covers, split };
