// Prints every out/<trade>.html to pdf/<trade>.pdf through one headless Chrome (no npm packages needed).
//   node scripts/brochure-file/pdf.mjs            all trades, skipping PDFs newer than their page
//   node scripts/brochure-file/pdf.mjs plumbing   only trades whose code contains a word
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const out = path.join(here, 'out');
const pdf = path.join(here, 'pdf');
fs.mkdirSync(pdf, { recursive: true });
const CHROME = [process.env.CHROME, 'C:/Program Files/Google/Chrome/Application/chrome.exe', 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe'].find((p) => p && fs.existsSync(p));
if (!CHROME) { console.error('Chrome or Edge not found. Set CHROME to the browser path.'); process.exit(1); }

const want = process.argv.slice(2);
const files = fs.readdirSync(out).filter((f) => f.endsWith('.html') && f !== 'index.html' && !f.startsWith('_'))
  .filter((f) => !want.length || want.some((w) => f.includes(w)))
  .filter((f) => { const o = path.join(pdf, f.replace(/\.html$/, '.pdf')); return want.length || !fs.existsSync(o) || fs.statSync(o).mtimeMs < fs.statSync(path.join(out, f)).mtimeMs; });
if (!files.length) { console.log('Nothing to print. Every PDF is up to date.'); process.exit(0); }

const PORT = 9300 + Math.floor(Math.random() * 500);
const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'getly-pdf-'));
const chrome = spawn(CHROME, ['--headless=new', '--disable-gpu', `--remote-debugging-port=${PORT}`, `--user-data-dir=${profile}`, 'about:blank'], { stdio: 'ignore' });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let ver;
for (let i = 0; i < 60 && !ver; i++) { await sleep(250); ver = await fetch(`http://127.0.0.1:${PORT}/json/version`).then((r) => r.json()).catch(() => null); }
if (!ver) { chrome.kill(); console.error('Chrome did not start.'); process.exit(1); }

// one browser-level connection, one tab per worker
const ws = new WebSocket(ver.webSocketDebuggerUrl);
await new Promise((r) => { ws.onopen = r; });
let id = 0;
const waiting = new Map(), events = new Map();
ws.onmessage = (m) => {
  const d = JSON.parse(m.data);
  if (d.id && waiting.has(d.id)) { const [ok, no] = waiting.get(d.id); waiting.delete(d.id); d.error ? no(new Error(d.error.message)) : ok(d.result); }
  else if (d.method && events.has(d.sessionId + d.method)) { events.get(d.sessionId + d.method)(); events.delete(d.sessionId + d.method); }
};
const send = (method, params = {}, sessionId) => new Promise((ok, no) => { const i = ++id; waiting.set(i, [ok, no]); ws.send(JSON.stringify({ id: i, method, params, sessionId })); });
const once = (sessionId, method) => new Promise((r) => events.set(sessionId + method, r));

let next = 0, done = 0, failed = [];
async function worker() {
  const { targetId } = await send('Target.createTarget', { url: 'about:blank' });
  const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
  await send('Page.enable', {}, sessionId);
  while (next < files.length) {
    const f = files[next++];
    try {
      const loaded = once(sessionId, 'Page.loadEventFired');
      await send('Page.navigate', { url: pathToFileURL(path.join(out, f)).href }, sessionId);
      await loaded;
      // wait for the web fonts and for the word wall to be fitted
      await send('Runtime.evaluate', { expression: 'document.fonts.ready.then(()=>new Promise(r=>setTimeout(r,120)))', awaitPromise: true }, sessionId);
      const { data } = await send('Page.printToPDF', { printBackground: true, preferCSSPageSize: true, displayHeaderFooter: false }, sessionId);
      fs.writeFileSync(path.join(pdf, f.replace(/\.html$/, '.pdf')), Buffer.from(data, 'base64'));
    } catch (e) { failed.push(f + ': ' + e.message); }
    if (++done % 100 === 0) console.log(`${done} / ${files.length}`);
  }
}
await Promise.all(Array.from({ length: 10 }, worker));
ws.close(); chrome.kill();
await sleep(1500);
try { fs.rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 400 }); } catch { /* Chrome still holds the temp profile; Windows clears it later */ }
console.log(`Printed ${done - failed.length} PDF(s) to ${pdf}`);
if (failed.length) { console.log('Failed:\n' + failed.join('\n')); process.exit(1); }
