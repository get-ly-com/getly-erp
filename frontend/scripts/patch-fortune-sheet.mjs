// Makes the spreadsheet editor (FortuneSheet, MIT) safe to run in this app. Runs before every dev start and build.
//
//  1. The editor writes cell text, notes, dropdown hints and pasted pages into the screen as raw HTML, so a shared or
//     imported spreadsheet could run script as whoever opens it. Every such write now goes through a cleaner that
//     keeps a short list of harmless tags. Anything else is shown as the text it is.
//  2. Adding rows used new Function(), which this app's Content-Security-Policy blocks, so it failed in production.
//  3. Links in cells open without handing over this window.
//  4. Data bars never drew, colour scales lost their colours and ignored decimals, and neither could be picked from
//     the menu. Both are worked out here instead, and the menu offers them.
//
// Strict on purpose: if the package changes, the build stops here instead of shipping an unpatched editor.
import { readFileSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';

const VERSION = '1.0.4';
const MARK = '/* erpjoy-patched-4 */';
const require = createRequire(import.meta.url);

export const CLEANER = `${MARK}
var __ejKeep = { SPAN: 1, DIV: 1, BR: 1, P: 1, B: 1, I: 1, U: 1, S: 1, STRONG: 1, EM: 1, FONT: 1, TABLE: 1, THEAD: 1, TBODY: 1, TFOOT: 1, TR: 1, TD: 1, TH: 1, COLGROUP: 1, COL: 1 };
var __ejAttr = /^(class|style|dir|index|rangeindex|colspan|rowspan|width|height|color|face|size|data-[a-z-]+)$/i;
function __ejClean(html, pasted) {
  if (html === null || html === undefined) return "";
  html = String(html);
  if (html.indexOf("<") === -1) return html;
  var box = document.createElement("template");
  box.innerHTML = html;
  var all = Array.prototype.slice.call(box.content.querySelectorAll("*"));
  for (var i = 0; i < all.length; i += 1) {
    var el = all[i];
    if (!box.content.contains(el)) continue;
    var html5 = el.namespaceURI === "http://www.w3.org/1999/xhtml";
    if (!html5 || !(__ejKeep[el.tagName] || (pasted && el.tagName === "STYLE"))) {
      if (pasted && el.tagName !== "SCRIPT" && html5 && el.tagName !== "TEMPLATE") { while (el.firstChild) el.parentNode.insertBefore(el.firstChild, el); el.remove(); }
      else el.replaceWith(document.createTextNode(pasted ? "" : el.outerHTML));
      continue;
    }
    for (var j = el.attributes.length - 1; j >= 0; j -= 1) {
      var a = el.attributes[j];
      if (!__ejAttr.test(a.name) || (a.name.toLowerCase() === "style" && /url\\s*\\(|expression|@import|position\\s*:\\s*fixed/i.test(a.value.replace(/\\\\/g, "")))) el.removeAttribute(a.name);
    }
  }
  return box.innerHTML;
}
`;

// Data bars and colour scales: how full each cell's bar is, and which colour it gets
export const SCALES = `
function __ejNumbers(cellrange, d, each) {
  (cellrange || []).forEach(function (range) {
    var lastRow = Math.min(range.row[1], d.length - 1);
    for (var r = Math.max(range.row[0], 0); r <= lastRow; r += 1) {
      var line = d[r] || [];
      var lastCol = Math.min(range.column[1], line.length - 1);
      for (var c = Math.max(range.column[0], 0); c <= lastCol; c += 1) {
        var cell = line[c];
        if (!cell || cell.v === null || cell.v === undefined || cell.v === "" || typeof cell.v === "boolean" || (cell.ct && cell.ct.t !== "n" && cell.ct.t !== "g")) continue;
        var n = Number(cell.v);
        if (isFinite(n)) each(r + "_" + c, n);
      }
    }
  });
}
function __ejMix(from, to, share) {
  var parts = [from, to].map(function (hex) { return [1, 3, 5].map(function (i) { return parseInt(String(hex).slice(i, i + 2), 16) || 0; }); });
  return "rgb(" + parts[0].map(function (v, i) { return Math.round(v + (parts[1][i] - v) * share); }).join(", ") + ")";
}
function __ejBars(map, cellrange, format, d) {
  if (!Array.isArray(format)) return;
  var low = 0, high = 0;
  __ejNumbers(cellrange, d, function (key, n) { low = Math.min(low, n); high = Math.max(high, n); });
  if (high === low) return;
  __ejNumbers(cellrange, d, function (key, n) {
    if (!map[key]) map[key] = {};
    map[key].dataBar = { valueType: n < 0 ? "minus" : "plus", minusLen: -low / (high - low), plusLen: high / (high - low), valueLen: n < 0 ? n / low : high ? n / high : 0, format: format };
  });
}
// format: the colour of the highest number first, the lowest last, and the average in between when there are three
function __ejScale(map, cellrange, format, d) {
  if (!Array.isArray(format) || format.length < 2) return;
  var low = Infinity, high = -Infinity, sum = 0, count = 0;
  __ejNumbers(cellrange, d, function (key, n) { low = Math.min(low, n); high = Math.max(high, n); sum += n; count += 1; });
  if (!count) return;
  var top = format[0], bottom = format[format.length - 1], middle = sum / count;
  __ejNumbers(cellrange, d, function (key, n) {
    if (!map[key]) map[key] = {};
    if (high === low) map[key].cellColor = top;
    else if (format.length === 2) map[key].cellColor = __ejMix(bottom, top, (n - low) / (high - low));
    else map[key].cellColor = n <= middle ? __ejMix(bottom, format[1], (n - low) / (middle - low || 1)) : __ejMix(format[1], top, (n - middle) / (high - middle || 1));
  });
}
`;

// The menu entries: a name, and the colours the rule keeps
const CHOICES = `var __ejChoices = {
  dataBar: [["Blue", ["#638ec6", "#ffffff"]], ["Green", ["#63c384", "#ffffff"]], ["Red", ["#ff555a", "#ffffff"]], ["Orange", ["#ffb628", "#ffffff"]], ["Purple", ["#8a63c6", "#ffffff"]]],
  colorGradation: [["High is green", ["#63be7b", "#ffeb84", "#f8696b"]], ["High is red", ["#f8696b", "#ffeb84", "#63be7b"]], ["White to blue", ["#5a8ac6", "#ffffff"]], ["White to green", ["#63be7b", "#ffffff"]], ["White to red", ["#f8696b", "#ffffff"]]]
};
`;
const menuFor = (h, updateItem) => `if (__ejChoices[name]) {
      return ${h}(Option, { key: name, onMouseEnter: showSubMenu, onMouseLeave: hideSubMenu },
        ${h}("div", { className: "fortune-toolbar-menu-line" }, name === "dataBar" ? "Data bars" : "Colour scales", ${h}(SVGIcon, { name: "rightArrow", width: 18 }),
          ${h}("div", { className: "condition-format-sub-menu", style: { display: "none", width: 170 } }, __ejChoices[name].map(function (choice) {
            return ${h}("div", { className: "condition-format-item", key: choice[0], tabIndex: 0, onClick: function () {
              setOpen(false);
              setContext(function (ctx) {
                var tab = ctx.luckysheetfile.find(function (s) { return s.id === ctx.currentSheetId; });
                var had = (tab.luckysheet_conditionformat_save || []).length;
                ${updateItem}(ctx, name);
                var rules = tab.luckysheet_conditionformat_save || [];
                if (rules.length > had) rules[rules.length - 1].format = choice[1].slice();
              });
            } }, choice[0], ${h}("div", { style: { width: 40, height: 14, border: "1px solid #d0d7de", background: "linear-gradient(to left, " + choice[1].join(", ") + ")" } }));
          }))));
    }
    if (name === "dataBar") {`;

// [file, raw innerHTML writes expected, raw outerHTML writes, new Function calls expected, window.open calls expected, font lists, colour rule and menu places]
const FILES = [
  ['@fortune-sheet/core', 'dist/index.js', 23, 1, 3, 1, 10, 2],
  ['@fortune-sheet/core', 'dist/index.esm.js', 23, 1, 3, 1, 10, 2],
  ['@fortune-sheet/react', 'dist/index.js', 9, 0, 0, 0, 0, 2],
  ['@fortune-sheet/react', 'dist/index.esm.js', 9, 0, 0, 0, 0, 2]
];

export function patchSource(source, writes, outer, evals, opens, fonts, rules, name = 'file') {
  if (source.includes(MARK)) return source;
  if (source.includes('erpjoy-patched-')) throw new Error(`patch-fortune-sheet: ${name} has an older patch. Reinstall @fortune-sheet, then run this again.`);
  const count = { writes: 0, outer: 0, evals: 0, opens: 0, fonts: 0, rules: 0 };
  let out = source.replace(/\.innerHTML = ([^;\n]+);$/gm, (_, value) => {
    count.writes += 1;
    return `.innerHTML = __ejClean(${value}${value === 'txtdata' ? ', true' : ''});`;
  });
  out = out.replace(/\.outerHTML = ([^;\n]+);$/gm, (_, value) => { count.outer += 1; return `.outerHTML = __ejClean(${value});`; });
  out = out.replace(/new Function\("d", "return d\.(unshift|splice)\((.*)arr\.join\(","\), "\)"\)\)\(d\);/g, (_, kind, middle) => {
    count.evals += 1;
    const at = kind === 'unshift' ? '0' : middle.includes('index + 1') ? 'index + 1' : 'index';
    return `Array.prototype.splice.apply(d, [${at}, 0].concat(arr.map(function (x) { return JSON.parse(x); })));`;
  });
  // Cells with no font of their own use the first one: Arial, not Times New Roman
  out = out.replace(/\["Times New Roman", "Arial"/g, () => { count.fonts += 1; return '["Arial", "Times New Roman"'; })
    .replace(/"times new roman": 0,(\s+)arial: 1,/g, (_, gap) => { count.fonts += 1; return `arial: 0,${gap}"times new roman": 1,`; });
  out = out.replace(/if \(type === "(dataBar|colorGradation)"\) \{/g, (_, type) => {
    count.rules += 1;
    return `if (type === "${type}") {
        ${type === 'dataBar' ? '__ejBars' : '__ejScale'}(computeMap, cellrange, format, d);
      } else if (false) {`;
  });
  const element = out.match(/(\S+createElement)\(MenuDivider, \{\n\s+key: name/)?.[1];
  const updateItem = out.match(/(\S*updateItem)\(ctx, "delSheet"\)/)?.[1];
  if (element && updateItem) out = out.replace('if (name === "dataBar") {', () => { count.rules += 1; return menuFor(element.replace('/*#__PURE__*/', ''), updateItem); })
    .replace('"itemSelectionRules", "-", "deleteRule"]', () => { count.rules += 1; return '"itemSelectionRules", "dataBar", "colorGradation", "-", "deleteRule"]'; });
  out = out.replace(/window\.open\(linkAddress\);/g, () => { count.opens += 1; return 'window.open(linkAddress, "_blank", "noopener,noreferrer");'; });
  if (count.writes !== writes || count.outer !== outer || count.evals !== evals || count.opens !== opens || count.fonts !== fonts || count.rules !== rules || /new Function\(|insertAdjacentHTML|document\.write|(inner|outer)HTML \+?= (?!__ejClean)/.test(out)) {
    throw new Error(`patch-fortune-sheet: ${name} is not what was expected (${JSON.stringify(count)}). Check the package before shipping it.`);
  }
  // After the imports for the ES build, after 'use strict' for the other
  const lines = out.split('\n');
  let last = lines.findIndex((l) => /^['"]use strict['"];/.test(l));
  lines.forEach((l, i) => { if (i < 40 && /^import .* from /.test(l)) last = i; });
  lines.splice(last + 1, 0, CLEANER + SCALES + CHOICES);
  return lines.join('\n');
}

export function run() {
  for (const [pkg, file, ...expected] of FILES) {
    const root = dirname(dirname(require.resolve(pkg)));
    const { version } = JSON.parse(readFileSync(join(root, 'package.json'), 'utf8'));
    if (version !== VERSION) throw new Error(`patch-fortune-sheet: ${pkg} is ${version}, expected ${VERSION}`);
    const path = join(root, file);
    const before = readFileSync(path, 'utf8');
    const after = patchSource(before, ...expected, `${pkg}/${file}`);
    if (after !== before) writeFileSync(path, after);
  }
}

if (process.argv[1]?.endsWith('patch-fortune-sheet.mjs')) { run(); console.log('Spreadsheet editor patched'); }
