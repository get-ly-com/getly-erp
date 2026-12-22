import { useRouter } from 'next/router';
import { Fragment, KeyboardEvent, useEffect, useMemo, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import Icon from '@/components/Icon';
import { api, money } from '@/lib/api';
import { cachedGet } from '@/lib/cache';
import { rpc } from '@/lib/db';
import { Plan, checkPlan, looksLikeCommand, parseLocal } from '@/lib/commandParser';
import { logCommand, logOutcome, planWithModel, prepare } from '@/lib/commandRun';
import { intelligence } from '@/lib/intelligence';
import { PAGE_INDEX, QUICK_ACTIONS, productFor } from '@/lib/nav';
import { isAppPage, latestCompanyLinks } from '@/lib/companyLinks';
import { fitsIndustry, isProductOn, latestModules } from '@/lib/installedModules';
import { ThemePref, setThemePref } from '@/lib/theme';
import { isMac, store, trapTab, useReturnFocus, useScrollLock } from '@/lib/ui';
import { w } from '@/lib/words/live';

// Ctrl+K or Cmd+K anywhere in the app. Jump to any page, run a quick action, or find a
// record. Other code can open it with openPalette(), optionally with text already typed.

const OPEN_EVENT = 'getly:palette';
const RECENT_KEY = 'getly:recent';
const MAX_RECENT = 5;
const MAX_RECORDS = 18;

export const openPalette = (query = '') => window.dispatchEvent(new CustomEvent(OPEN_EVENT, { detail: query }));

type Item = {
  id: string;
  group: string;
  title: string;
  hint?: string;
  icon: string;
  keys?: string[];
  path?: string;
  run?: () => void;
  // Commands run with the palette still open (an answer shows inline)
  command?: () => void;
};

type Answer = { text?: string; result?: any; link?: string; error?: string };

const SpeechRecognition = () => (typeof window === 'undefined' ? null : (window as any).SpeechRecognition || (window as any).webkitSpeechRecognition || null);

const ICON_FOR: Record<Plan['tool'], string> = { navigate: 'search', answer: 'assistant', prepare: 'sparkle' };

const cell = (value: any, kind: string | undefined, currency: string) => {
  if (value === null || value === undefined || value === '') return '';
  if (kind === 'money') return money(Number(value), currency);
  if (kind === 'number') return Number(value).toLocaleString();
  if (kind === 'percent') return `${value}%`;
  if (kind === 'date') return new Date(`${String(value).slice(0, 10)}T00:00:00`).toLocaleDateString();
  return String(value);
};

const localToday = () => {
  const d = new Date();
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};

type Recent = { id: string; title: string; hint?: string; icon: string; path: string };

// Remember a page or record for the "Recent" group
export const rememberRecent = (entry: Recent) => {
  const list = store.get<Recent[]>(RECENT_KEY, []).filter((item) => item.path !== entry.path);
  store.set(RECENT_KEY, [entry, ...list].slice(0, 12));
};

// Substring matches first. Otherwise each letter must either follow the one before it or
// start a word, so "gl" finds "General ledger" but "acme" doesn't find "Match the theme".
// 0 means no match.
const WORD_START = /[\s/·()-]/;
export const fuzzyScore = (query: string, text: string) => {
  const q = query.toLowerCase().trim().replace(/\s+/g, ' ');
  const t = text.toLowerCase();
  if (!q) return 1;
  const at = t.indexOf(q);
  if (at === 0) return 1000 - t.length;
  if (at > 0) return (WORD_START.test(t[at - 1]) ? 800 : 500) - at;
  let score = 0;
  let from = 0;
  for (const char of q.replace(/ /g, '')) {
    let found = -1;
    if (t[from] === char && from > 0) found = from;
    else {
      for (let n = from; n < t.length; n++) {
        if (t[n] === char && (n === 0 || WORD_START.test(t[n - 1]))) { found = n; break; }
      }
    }
    if (found < 0) return 0;
    score += found === from ? 20 : 12;
    from = found + 1;
  }
  return score;
};

const THEME_ACTIONS: { pref: ThemePref; title: string; icon: string }[] = [
  { pref: 'light', title: 'Use the light theme', icon: 'sun' },
  { pref: 'dark', title: 'Use the dark theme', icon: 'moon' },
  { pref: 'system', title: 'Match the system theme', icon: 'monitor' }
];

// Rows from core.search_records and the icon each kind shows with
type SearchRow = { kind: string; id: string; title: string; hint: string; link: string; amount?: number | null; currency?: string | null };
const SEARCH_KINDS: Record<string, string> = {
  employee: 'hr', supplier: 'company', bill: 'invoice', purchase_order: 'item', project: 'projects', document: 'docs'
};

const searchRecords = async (text: string): Promise<Item[]> => {
  const needle = text.toLowerCase();
  const has = (...values: (string | null | undefined)[]) => values.some((value) => value && String(value).toLowerCase().includes(needle));
  // Each source is on its own: one that fails or is off limits is just left out
  const safe = <T,>(work: Promise<T>) => work.catch(() => null);

  const [crm, invoices, customers, items, more] = await Promise.all([
    safe(api.get(`/api/crm/search?q=${encodeURIComponent(text)}`)),
    safe(cachedGet('/api/accounting/invoices', 60_000)),
    safe(cachedGet('/api/accounting/customers', 60_000)),
    safe(cachedGet('/api/inventory/items', 60_000)),
    // Employees, suppliers, bills, purchase orders, projects and documents. The server only
    // returns records this person is allowed to open.
    safe(rpc<SearchRow[]>('core', 'search_records', { p_q: text }))
  ]);

  const found: Item[] = [];
  if (crm) {
    for (const row of crm.contacts || []) found.push({ id: `contact:${row.id}`, group: 'Records', title: row.name, hint: 'Contact', icon: 'contact', path: `/dashboard/crm/contact/${row.id}` });
    for (const row of crm.leads || []) found.push({ id: `lead:${row.id}`, group: 'Records', title: row.name, hint: 'Lead', icon: 'lead', path: `/dashboard/crm/lead/${row.id}` });
    for (const row of crm.companies || []) found.push({ id: `company:${row.id}`, group: 'Records', title: row.name, hint: 'Company', icon: 'company', path: `/dashboard/crm/company/${row.id}` });
    for (const row of crm.deals || []) found.push({ id: `deal:${row.id}`, group: 'Records', title: row.title, hint: 'Deal', icon: 'deal', path: `/dashboard/crm/deal/${row.id}` });
  }
  if (Array.isArray(invoices)) {
    invoices.filter((row: any) => has(row.invoice_number, row.customer_name)).slice(0, 4).forEach((row: any) => found.push({
      id: `invoice:${row.id}`, group: 'Records', title: `${row.invoice_number}${row.customer_name ? ` · ${row.customer_name}` : ''}`,
      hint: `Invoice · ${money(row.amount, row.currency)}`, icon: 'invoice', path: `/dashboard/accounting/invoice/${row.id}`
    }));
  }
  if (Array.isArray(customers)) {
    customers.filter((row: any) => has(row.name, row.email)).slice(0, 3).forEach((row: any) => found.push({
      id: `customer:${row.id}`, group: 'Records', title: row.name, hint: 'Customer', icon: 'crm', path: '/dashboard/accounting/customers'
    }));
  }
  if (Array.isArray(items)) {
    items.filter((row: any) => has(row.name, row.sku, row.barcode)).slice(0, 3).forEach((row: any) => found.push({
      id: `item:${row.id}`, group: 'Records', title: row.name, hint: `Item${row.sku ? ` · ${row.sku}` : ''}`, icon: 'item', path: '/dashboard/inventory'
    }));
  }
  // Interleave the server rows by kind, and keep room for them so CRM matches can't push them all out
  const extra = Array.isArray(more) ? more.filter((row) => row && row.id && row.link && SEARCH_KINDS[row.kind]) : [];
  const byKind = new Map<string, SearchRow[]>();
  extra.forEach((row) => byKind.set(row.kind, [...(byKind.get(row.kind) || []), row]));
  const lists = Array.from(byKind.values());
  const others: Item[] = [];
  for (let n = 0; lists.some((list) => n < list.length); n++) {
    for (const list of lists) {
      const row = list[n];
      if (!row) continue;
      const hint = row.amount !== null && row.amount !== undefined ? `${row.hint} · ${money(Number(row.amount), row.currency || undefined)}` : row.hint;
      others.push({ id: `${row.kind}:${row.id}`, group: 'Records', title: row.title, hint, icon: SEARCH_KINDS[row.kind], path: row.link });
    }
  }
  const room = Math.min(others.length, MAX_RECORDS / 2);
  return [...found.slice(0, MAX_RECORDS - room), ...others].slice(0, MAX_RECORDS);
};

export default function CommandPalette({ onShortcuts }: { onShortcuts: () => void }) {
  const router = useRouter();
  const [open, setOpen] = useState(false);
  const [query, setQuery] = useState('');
  const [active, setActive] = useState(0);
  const [records, setRecords] = useState<Item[]>([]);
  const [searching, setSearching] = useState(false);
  const [recent, setRecent] = useState<Recent[]>([]);
  const [answer, setAnswer] = useState<Answer | null>(null);
  const [working, setWorking] = useState('');
  const [listening, setListening] = useState(false);
  const [canSpeak, setCanSpeak] = useState(false);
  const voice = useRef<any>(null);
  const spoken = useRef(false);
  const box = useRef<HTMLDivElement>(null);
  const input = useRef<HTMLInputElement>(null);
  const list = useRef<HTMLDivElement>(null);
  const openRef = useRef(false);
  openRef.current = open;

  useReturnFocus(open, box, input);
  useScrollLock(open);

  useEffect(() => {
    const show = (event: Event) => {
      setQuery((event as CustomEvent).detail || '');
      setAnswer(null);
      setActive(0);
      setRecent(store.get<Recent[]>(RECENT_KEY, []));
      setOpen(true);
    };
    const key = (event: globalThis.KeyboardEvent) => {
      if ((event.metaKey || event.ctrlKey) && !event.altKey && event.key.toLowerCase() === 'k') {
        event.preventDefault();
        if (openRef.current) return setOpen(false);
        setQuery('');
        setAnswer(null);
        setActive(0);
        setRecent(store.get<Recent[]>(RECENT_KEY, []));
        setOpen(true);
      }
    };
    window.addEventListener(OPEN_EVENT, show);
    window.addEventListener('keydown', key);
    return () => {
      window.removeEventListener(OPEN_EVENT, show);
      window.removeEventListener('keydown', key);
    };
  }, []);

  // Records come from the server, a moment after typing stops
  useEffect(() => {
    const text = query.trim();
    if (!open || text.length < 2) {
      setRecords([]);
      setSearching(false);
      return;
    }
    let current = true;
    setSearching(true);
    const timer = setTimeout(() => {
      searchRecords(text)
        .then((found) => current && setRecords(found))
        .finally(() => current && setSearching(false));
    }, 220);
    return () => {
      current = false;
      clearTimeout(timer);
    };
  }, [query, open]);

  useEffect(() => setCanSpeak(Boolean(SpeechRecognition())), []);

  const close = () => {
    voice.current?.abort?.();
    setListening(false);
    setOpen(false);
  };

  // The local parse is pure and fast, so it runs on every keystroke
  const local = useMemo(() => {
    const text = query.trim();
    if (!looksLikeCommand(text)) return null;
    const started = performance.now();
    const plan = parseLocal(text, localToday());
    return { plan, ms: performance.now() - started };
  }, [query]);

  // Carry out a checked plan. Nothing here saves: prepare only opens a filled-in form.
  const runPlan = async (text: string, plan: Plan, source: string, ms: number) => {
    const logged = logCommand(text, plan.tool, plan, source, ms);
    if (plan.tool === 'navigate') {
      close();
      router.push(plan.path);
      logged.then((id) => logOutcome(id, 'opened'));
      return;
    }
    if (plan.tool === 'answer') {
      setWorking('Looking in your books…');
      try {
        const reply = await intelligence<any>('ask', { key: plan.key, params: plan.params, question: text });
        setAnswer({ text: reply.answer, result: reply.result, link: plan.link || reply.result?.link });
        logged.then((id) => logOutcome(id, 'answered'));
      } catch (err: any) {
        setAnswer({ error: err.message || 'That didn’t work. Please try again.' });
        logged.then((id) => logOutcome(id, 'failed'));
      } finally {
        setWorking('');
      }
      return;
    }
    setWorking('Preparing it…');
    try {
      const done = await prepare(plan.action, plan.fields);
      close();
      router.push(done.path);
      logged.then((id) => logOutcome(id, 'opened'));
    } catch (err: any) {
      setAnswer({ error: err.message || 'That didn’t work. Please try again.' });
      logged.then((id) => logOutcome(id, 'failed'));
    } finally {
      setWorking('');
    }
  };

  // Local first. Only when it can't tell does the server get asked, and it skips the model for demo companies.
  const runCommand = async (text: string, viaVoice = false) => {
    const started = performance.now();
    const plan = parseLocal(text, localToday());
    if (plan) return runPlan(text, plan, viaVoice ? 'voice_local' : 'local', performance.now() - started);
    setWorking('Working out what you mean…');
    setAnswer(null);
    try {
      const reply = await planWithModel(text);
      const checked = checkPlan(reply.plan);
      const ms = performance.now() - started;
      if (checked) {
        setWorking('');
        return runPlan(text, checked, viaVoice ? 'voice_model' : 'model', ms);
      }
      logCommand(text, 'unknown', {}, viaVoice ? 'voice_model' : 'model', ms);
      setAnswer({
        error: reply.ai === 'demo'
          ? 'The demo company understands set phrases only. Try “create an invoice for …”, “find unpaid invoices” or “which products are running low”.'
          : reply.reply || 'I couldn’t tell what to do. Try “create an invoice for Acme for 3 hours consulting” or “show delayed deliveries”.'
      });
    } catch (err: any) {
      setAnswer({ error: err.message || 'That didn’t work. Please try again.' });
    } finally {
      setWorking('');
    }
  };

  // Voice: the browser's own speech recognition, where there is one. It feeds the same box.
  const listen = () => {
    const Recognition = SpeechRecognition();
    if (!Recognition) return;
    if (listening) { voice.current?.stop?.(); return; }
    const rec = new Recognition();
    rec.lang = navigator.language || 'en-US';
    rec.interimResults = true;
    rec.maxAlternatives = 1;
    spoken.current = false;
    rec.onresult = (event: any) => {
      const said = Array.from(event.results as ArrayLike<any>).map((r: any) => r[0]?.transcript || '').join(' ').trim();
      setQuery(said);
      setActive(0);
      setAnswer(null);
      const last = event.results[event.results.length - 1];
      if (last?.isFinal && said && !spoken.current) {
        spoken.current = true;
        if (looksLikeCommand(said)) runCommand(said, true);
      }
    };
    rec.onerror = () => setListening(false);
    rec.onend = () => setListening(false);
    voice.current = rec;
    setListening(true);
    try { rec.start(); } catch { setListening(false); }
  };

  const items = useMemo<Item[]>(() => {
    const text = query.trim();
    const actions: Item[] = [
      ...QUICK_ACTIONS.map((action) => ({ id: action.id, group: 'Quick actions', title: w(action.title), icon: action.icon, keys: action.keys, path: action.path })),
      { id: 'ask', group: 'Quick actions', title: 'Ask the assistant', icon: 'assistant', path: '/dashboard/assistant' },
      { id: 'shortcuts', group: 'Quick actions', title: 'Keyboard shortcuts', icon: 'keyboard', keys: ['?'], run: onShortcuts },
      ...THEME_ACTIONS.map(({ pref, title, icon }) => ({ id: `theme:${pref}`, group: 'Quick actions', title, icon, run: () => setThemePref(pref) }))
    ];
    // pages of switched-off modules stay out of search
    const mods = latestModules();
    const reachable = (path: string) => { const owner = productFor(path.split('?')[0]); return !owner || (isProductOn(owner, mods) && fitsIndustry(owner, mods)); };
    const pages: Item[] = PAGE_INDEX.filter((page) => reachable(page.path)).map((page) => ({ id: page.id, group: 'Go to', title: w(page.title), hint: page.hint === 'App' ? undefined : w(page.hint), icon: page.icon, path: page.path, words: `${page.words} ${page.title}` } as Item & { words: string }));

    const links: Item[] = latestCompanyLinks()
      .filter(({ url }) => !isAppPage(url) || reachable(url))
      .map(({ id, name, url, icon, new_tab }) => ({
        id: `link:${id}`, group: 'Company links', title: name, icon,
        run: () => {
          if (new_tab) window.open(url, '_blank', 'noopener,noreferrer');
          else if (isAppPage(url)) router.push(url);
          else window.location.assign(url);
        }
      }));

    const commandRows: Item[] = [];
    if (local) {
      const plan = local.plan;
      commandRows.push(plan
        ? { id: 'command', group: 'Command', title: plan.label, hint: plan.tool === 'prepare' ? 'Opens the form for you to check' : plan.tool === 'answer' ? 'Answers here' : 'Opens the page', icon: ICON_FOR[plan.tool], command: () => runPlan(text, plan, 'local', local.ms) }
        : { id: 'command', group: 'Command', title: `Work out “${text.length > 60 ? `${text.slice(0, 60)}…` : text}”`, hint: 'Ask the assistant', icon: 'assistant', command: () => runCommand(text) });
    }

    if (!text) {
      const recents: Item[] = recent
        .filter((item) => item.path !== router.asPath)
        .slice(0, MAX_RECENT)
        .map((item) => ({ ...item, id: `recent:${item.id}`, group: 'Recent' }));
      return [
        ...recents,
        ...actions.filter(({ id }) => id.startsWith('new:')).slice(0, 4),
        ...pages.filter(({ hint }) => !hint)
      ];
    }

    const rank = (list: (Item & { words?: string })[], limit: number) => list
      .map((item) => ({
        item,
        score: Math.max(fuzzyScore(text, item.title), fuzzyScore(text, `${item.hint || ''} ${item.title}`) * 0.8, fuzzyScore(text, item.words || '') * 0.5)
      }))
      .filter(({ score }) => score > 0)
      .sort((a, b) => b.score - a.score)
      .slice(0, limit)
      .map(({ item }) => item);

    return [...commandRows, ...rank(links, 4), ...rank(actions, 4), ...rank(pages, 8), ...records];
  }, [query, records, recent, open, local]);

  useEffect(() => {
    if (active >= items.length) setActive(Math.max(0, items.length - 1));
  }, [items.length]);

  // Keep the highlighted row in view
  useEffect(() => {
    list.current?.querySelector(`[data-index="${active}"]`)?.scrollIntoView({ block: 'nearest' });
  }, [active, open]);

  const choose = (item: Item | undefined) => {
    if (!item) return;
    if (item.command) {
      if (!working) item.command();
      return;
    }
    close();
    if (item.run) return item.run();
    if (item.path) {
      if (!item.id.startsWith('new:') && item.id !== 'ask') {
        rememberRecent({ id: item.id.replace(/^recent:/, ''), title: item.title, hint: item.hint, icon: item.icon, path: item.path });
      }
      router.push(item.path);
    }
  };

  const onKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
    if (event.key === 'Escape') {
      event.preventDefault();
      event.stopPropagation();
      return close();
    }
    if (event.key === 'ArrowDown' || (event.key === 'n' && event.ctrlKey)) {
      event.preventDefault();
      setActive((n) => (items.length ? (n + 1) % items.length : 0));
    } else if (event.key === 'ArrowUp' || (event.key === 'p' && event.ctrlKey)) {
      event.preventDefault();
      setActive((n) => (items.length ? (n - 1 + items.length) % items.length : 0));
    } else if (event.key === 'Home' && event.ctrlKey) {
      event.preventDefault();
      setActive(0);
    } else if (event.key === 'End' && event.ctrlKey) {
      event.preventDefault();
      setActive(items.length - 1);
    } else if (event.key === 'Enter') {
      event.preventDefault();
      choose(items[active]);
    } else trapTab(event, box.current);
  };

  if (!open) return null;

  const groups: { name: string; rows: { item: Item; index: number }[] }[] = [];
  items.forEach((item, index) => {
    const last = groups[groups.length - 1];
    if (last && last.name === item.group) last.rows.push({ item, index });
    else groups.push({ name: item.group, rows: [{ item, index }] });
  });
  const showRecordsNote = query.trim().length >= 2 && (searching || !records.length);
  const activeId = items[active] ? `palette-${active}` : undefined;
  const mod = isMac() ? '⌘' : 'Ctrl';

  return createPortal(
    <div className="palette-layer" onMouseDown={(event) => { if (event.target === event.currentTarget) close(); }}>
      <div className="palette" role="dialog" aria-modal="true" aria-label="Search or jump to" ref={box} onKeyDown={onKeyDown}>
        <div className="palette-search">
          <Icon name="search" size={18} />
          <input
            ref={input}
            value={query}
            onChange={(event) => { setQuery(event.target.value); setActive(0); setAnswer(null); }}
            placeholder={canSpeak ? 'Search, jump to, or say what you need…' : 'Search, jump to, or type what you need…'}
            role="combobox"
            aria-expanded="true"
            aria-controls="palette-list"
            aria-activedescendant={activeId}
            aria-autocomplete="list"
            aria-label="Search or jump to"
            autoComplete="off"
            spellCheck={false}
          />
          {canSpeak && (
            <button type="button" className={`palette-mic ${listening ? 'is-on' : ''}`} onClick={listen}
              aria-label={listening ? 'Stop listening' : 'Speak a command'} aria-pressed={listening} title={listening ? 'Listening… click to stop' : 'Speak a command'}>
              <Icon name="mic" size={18} />
            </button>
          )}
          <kbd className="kbd">{mod} K</kbd>
        </div>
        {(working || answer) && (
          <div className="palette-answer" role="status" aria-live="polite">
            {working ? <span className="muted">{working}</span>
              : answer?.error ? <span>{answer.error}</span>
              : answer && (
                <>
                  <div>{answer.text}</div>
                  {answer.result?.rows?.length > 0 && (
                    <div className="table-wrap" style={{ marginTop: 8, maxHeight: 180, overflow: 'auto' }}>
                      <table>
                        <thead><tr>{answer.result.columns.slice(0, 4).map((c: any) => <th key={c.key}>{c.label}</th>)}</tr></thead>
                        <tbody>
                          {answer.result.rows.slice(0, 6).map((row: any, n: number) => (
                            <tr key={n}>{answer.result.columns.slice(0, 4).map((c: any) => <td key={c.key}>{cell(row[c.key], c.kind, answer.result.base)}</td>)}</tr>
                          ))}
                        </tbody>
                      </table>
                    </div>
                  )}
                  <div className="muted">
                    {answer.result?.source ? `From ${answer.result.source}. ` : ''}
                    {answer.link && <a href={answer.link} onClick={(event) => { event.preventDefault(); close(); router.push(answer.link!); }}>Open the full view</a>}
                  </div>
                </>
              )}
          </div>
        )}
        <div className="palette-list" id="palette-list" role="listbox" aria-label="Results" ref={list}>
          {groups.map((group) => (
            <div role="group" aria-labelledby={`palette-group-${group.name}`} key={group.name}>
              <div className="palette-group" id={`palette-group-${group.name}`} role="presentation">{group.name}</div>
              {group.rows.map(({ item, index }) => (
                <div
                  key={item.id}
                  id={`palette-${index}`}
                  data-index={index}
                  role="option"
                  aria-selected={index === active}
                  className={`palette-item ${index === active ? 'is-active' : ''}`}
                  onMouseMove={() => index !== active && setActive(index)}
                  onClick={() => choose(item)}
                >
                  <span className="palette-icon"><Icon name={item.icon} size={16} /></span>
                  <span className="palette-title">{item.title}</span>
                  {item.hint && <span className="palette-hint">{item.hint}</span>}
                  {item.keys && (
                    <span className="palette-keys" aria-label={`Shortcut ${item.keys.join(' then ')}`}>
                      {item.keys.map((key, n) => <Fragment key={n}><kbd className="kbd">{key.toUpperCase()}</kbd></Fragment>)}
                    </span>
                  )}
                </div>
              ))}
            </div>
          ))}
          {showRecordsNote && (
            <div className="palette-note" role="presentation">
              {searching ? 'Searching your records…' : 'No records match. Try a name, an invoice, bill or order number, a SKU or a file name.'}
            </div>
          )}
          {!items.length && !showRecordsNote && <div className="palette-note">Nothing matches “{query}”.</div>}
        </div>
        <div className="palette-foot" aria-hidden="true">
          <span><kbd className="kbd">↑</kbd><kbd className="kbd">↓</kbd> Navigate</span>
          <span><kbd className="kbd">↵</kbd> Open or run</span>
          <span><kbd className="kbd">Esc</kbd> Close</span>
        </div>
        <div className="sr-only" aria-live="polite">{items.length} {items.length === 1 ? 'result' : 'results'}</div>
      </div>
    </div>,
    document.body
  );
}
