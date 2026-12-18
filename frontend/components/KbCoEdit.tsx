import { CSSProperties, useEffect, useMemo, useRef, useState } from 'react';
import * as Y from 'yjs';
import type { RealtimeChannel } from '@supabase/supabase-js';
import { getSupabase } from '@/lib/supabase';
import { currentTenantId, rpc } from '@/lib/db';
import { cleanHtml } from '@/components/DocsUi';

// Live co-editing for knowledge base pages.
//
// How it works
// - The page is a list of top-level blocks (paragraph, heading, list, table...). Each block in the editor
//   carries a data-kb-id while editing (cleanHtml drops it again on save).
// - The shared state is a Yjs document: Y.Array "order" of block ids + Y.Map "blocks" id -> block HTML.
//   Two people typing in different blocks never overwrite each other. Two people typing in the SAME block
//   at the same moment: the last change of that block wins (the name tag shows who is in which block).
// - Local typing is read from the editor 150 ms after it stops and turned into Yjs changes; remote changes
//   patch only the blocks that changed, and the caret is put back where it was.
// - Transport: one PRIVATE Supabase Realtime channel per page, kb:<tenant>:<page>. Database policies
//   (migration 8473) only let people who can read the page join it. Yjs updates go as base64 broadcasts;
//   a new joiner asks for the full state and any peer answers. If nobody answers, every first joiner builds the
//   same starting document from the saved version (fixed Yjs client id), so two first joiners never double it.
// - Presence: who is viewing, who is editing, and which block each editor is in.
// - Saving: docs.kb_save_live only saves if nobody outside the live session changed the page meanwhile.

export type LivePerson = { key: string; user_id: string; name: string; color: string; editing: boolean; block: string | null };

const COLORS = ['#2563eb', '#db2777', '#059669', '#d97706', '#7c3aed', '#dc2626', '#0891b2', '#65a30d'];
const DEBOUNCE_MS = 150;
const SYNC_WAIT_MS = 700;
const ID_ATTR = 'data-kb-id';

const colorFor = (id: string) => {
  let h = 0;
  for (let i = 0; i < id.length; i += 1) h = (h * 31 + id.charCodeAt(i)) >>> 0;
  return COLORS[h % COLORS.length];
};
export const initials = (name: string) => name.split(/\s+/).filter(Boolean).slice(0, 2).map((w) => w[0]!.toUpperCase()).join('') || '?';

const toB64 = (u: Uint8Array) => {
  let s = '';
  for (let i = 0; i < u.length; i += 0x8000) s += String.fromCharCode(...Array.from(u.subarray(i, i + 0x8000)));
  return btoa(s);
};
const fromB64 = (s: string) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
const newId = () => (typeof crypto !== 'undefined' && 'randomUUID' in crypto ? crypto.randomUUID() : `${Date.now()}-${Math.random()}`).slice(0, 12);

let me: Promise<{ id: string; name: string } | null> | null = null;
const whoAmI = () => {
  if (!me) {
    me = getSupabase().auth.getUser().then(({ data }) => {
      const u = data.user;
      if (!u) return null;
      const meta: any = u.user_metadata || {};
      return { id: u.id, name: String(meta.full_name || meta.name || (u.email || 'Someone').split('@')[0]).slice(0, 60) };
    }).catch(() => null);
  }
  return me;
};

// ---------- block helpers ----------

type Block = { id: string; html: string };

// One clean block element from HTML, with its id set (wrapped in a paragraph if it is not one element)
const makeBlock = (html: string, id: string): Element => {
  const tpl = document.createElement('template');
  tpl.innerHTML = cleanHtml(html);
  let el = tpl.content.firstElementChild;
  if (!el || tpl.content.childElementCount !== 1) {
    el = document.createElement('p');
    el.innerHTML = cleanHtml(html) || '<br>';
  }
  el.setAttribute(ID_ATTR, id);
  return el;
};

// Clean HTML of one block, without the id, so the two sides compare like for like
const blockHtml = (el: Element) => {
  const copy = el.cloneNode(true) as Element;
  copy.removeAttribute(ID_ATTR);
  return copy.outerHTML;
};

// Read the editor into blocks, giving ids to new blocks (and to copies made when Enter splits a block)
const readBlocks = (root: HTMLElement): Block[] => {
  Array.from(root.childNodes).forEach((node) => {
    if (node.nodeType === Node.TEXT_NODE && (node.textContent || '').trim()) {
      const p = document.createElement('p');
      root.replaceChild(p, node);
      p.appendChild(node);
    } else if (node.nodeType !== Node.ELEMENT_NODE && node.nodeType !== Node.TEXT_NODE) {
      node.parentNode?.removeChild(node);
    }
  });
  const seen = new Set<string>();
  return Array.from(root.children).map((el) => {
    let id = el.getAttribute(ID_ATTR);
    if (!id || seen.has(id)) {
      id = newId();
      el.setAttribute(ID_ATTR, id);
    }
    seen.add(id);
    return { id, html: blockHtml(el) };
  });
};

const blockOf = (root: HTMLElement, node: Node | null): Element | null => {
  let n: Node | null = node;
  while (n && n.parentNode !== root) n = n.parentNode;
  return n && n.nodeType === Node.ELEMENT_NODE ? (n as Element) : null;
};

// Caret as (block id, character offset), so it survives a block being replaced
const saveCaret = (root: HTMLElement) => {
  const sel = window.getSelection();
  if (!sel || !sel.rangeCount || !root.contains(sel.anchorNode)) return null;
  const range = sel.getRangeAt(0);
  const block = blockOf(root, range.startContainer);
  if (!block) return null;
  const pre = document.createRange();
  pre.selectNodeContents(block);
  pre.setEnd(range.startContainer, range.startOffset);
  return { id: block.getAttribute(ID_ATTR), offset: pre.toString().length };
};

const restoreCaret = (root: HTMLElement, caret: { id: string | null; offset: number } | null) => {
  if (!caret || !caret.id) return;
  const block = root.querySelector(`[${ID_ATTR}="${CSS.escape(caret.id)}"]`);
  if (!block) return;
  const walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT);
  let left = caret.offset;
  let node = walker.nextNode();
  let last: Node | null = null;
  while (node) {
    const len = (node.textContent || '').length;
    if (left <= len) break;
    left -= len;
    last = node;
    node = walker.nextNode();
  }
  const range = document.createRange();
  if (node) range.setStart(node, left);
  else if (last) range.setStart(last, (last.textContent || '').length);
  else range.setStart(block, 0);
  range.collapse(true);
  const sel = window.getSelection();
  sel?.removeAllRanges();
  sel?.addRange(range);
};

// The starting document built from the saved page. Same input -> byte-identical Yjs update on every browser.
const seedUpdate = (html: string, version: number) => {
  const seed = new Y.Doc();
  seed.clientID = 1000 + (version % 1_000_000);
  const box = document.createElement('div');
  box.innerHTML = cleanHtml(html) || '<p><br></p>';
  const order = seed.getArray<string>('order');
  const blocks = seed.getMap<string>('blocks');
  seed.transact(() => {
    Array.from(box.childNodes).forEach((node, i) => {
      const id = `v${version}-${i}`;
      const el = node.nodeType === Node.ELEMENT_NODE ? (node as Element) : null;
      const text = el ? el.outerHTML : node.textContent || '';
      if (!el && !text.trim()) return;
      order.push([id]);
      blocks.set(id, blockHtml(makeBlock(el ? text : `<p>${text}</p>`, id)));
    });
  });
  return Y.encodeStateAsUpdate(seed);
};

// ---------- the hook ----------

type Options = { pageId: string; version: number; initialHtml?: string; editor?: () => HTMLElement | null };

export function useKbLive({ pageId, version, initialHtml, editor }: Options) {
  const [people, setPeople] = useState<LivePerson[]>([]);
  const [self, setSelf] = useState<{ id: string; name: string } | null>(null);
  const [connected, setConnected] = useState(false);
  const [baseVersion, setBaseVersion] = useState(version);
  const sessionUsers = useRef<Set<string>>(new Set());
  const channelRef = useRef<RealtimeChannel | null>(null);
  const editing = !!editor;

  useEffect(() => {
    if (!pageId) return undefined;   // a new page has no live session until it is published
    let stopped = false;
    let channel: RealtimeChannel | null = null;
    let timer: ReturnType<typeof setTimeout> | null = null;
    let syncTimer: ReturnType<typeof setTimeout> | null = null;
    let synced = !editing;
    let presence = { block: null as string | null };
    const doc = new Y.Doc();
    const order = doc.getArray<string>('order');
    const blocks = doc.getMap<string>('blocks');
    const cleanups: (() => void)[] = [];

    const root = () => (editor ? editor() : null);

    // DOM -> shared doc
    const capture = () => {
      if (timer) { clearTimeout(timer); timer = null; }
      const el = root();
      if (!el || !synced) return;
      const local = readBlocks(el);
      const ids = local.map((b) => b.id);
      doc.transact(() => {
        const keep = new Set(ids);
        for (let i = order.length - 1; i >= 0; i -= 1) {
          const id = order.get(i);
          if (!keep.has(id)) { order.delete(i, 1); blocks.delete(id); }
        }
        const present = order.toArray();
        let cursor = 0;
        local.forEach((b) => {
          const at = present.indexOf(b.id, cursor);
          if (at === -1) {
            order.insert(cursor, [b.id]);
            present.splice(cursor, 0, b.id);
            cursor += 1;
          } else {
            cursor = at + 1;
          }
          if (blocks.get(b.id) !== b.html) blocks.set(b.id, b.html);
        });
      }, 'local');
    };

    // shared doc -> DOM, touching only blocks that changed
    const render = () => {
      const el = root();
      if (!el) return;
      const caret = saveCaret(el);
      const existing = new Map<string, Element>();
      Array.from(el.children).forEach((c) => { const id = c.getAttribute(ID_ATTR); if (id) existing.set(id, c); });
      const wanted = order.toArray();
      const wantedSet = new Set(wanted);
      Array.from(el.childNodes).forEach((n) => {
        const id = n.nodeType === Node.ELEMENT_NODE ? (n as Element).getAttribute(ID_ATTR) : null;
        if (!id || !wantedSet.has(id)) el.removeChild(n);
      });
      let prev: Element | null = null;
      wanted.forEach((id) => {
        const html = blocks.get(id) ?? '<p><br></p>';
        let node = existing.get(id) || null;
        if (node && blockHtml(node) !== html) {
          const fresh = makeBlock(html, id);
          el.replaceChild(fresh, node);
          node = fresh;
        } else if (!node) {
          node = makeBlock(html, id);
        }
        const after: ChildNode | null = prev ? prev.nextSibling : el.firstChild;
        if (node !== after) el.insertBefore(node, after);
        prev = node;
      });
      if (!el.firstChild) el.appendChild(makeBlock('<p><br></p>', newId()));
      restoreCaret(el, caret);
    };

    const send = (event: string, payload: Record<string, unknown>) => {
      channel?.send({ type: 'broadcast', event, payload }).catch(() => undefined);
    };

    doc.on('update', (update: Uint8Array, origin: unknown) => {
      if (origin === 'remote' || origin === 'seed') return;
      send('y', { u: toB64(update) });
    });
    order.observeDeep((_e, tx) => { if (tx.origin === 'remote' || tx.origin === 'seed') render(); });
    blocks.observe((_e, tx) => { if (tx.origin === 'remote' || tx.origin === 'seed') render(); });

    const applyRemote = (b64: string) => {
      capture();   // keep what this person just typed before patching the page
      Y.applyUpdate(doc, fromB64(b64), 'remote');
    };

    // The editor stays locked until it has the shared document, so nothing typed is lost
    const unlock = () => { const el = root(); if (el) el.setAttribute('contenteditable', 'true'); };
    if (editing) root()?.setAttribute('contenteditable', 'false');

    const startFromSaved = () => {
      if (synced) return;
      synced = true;
      if (order.length === 0) Y.applyUpdate(doc, seedUpdate(initialHtml || '', version), 'seed');
      render();
      unlock();
    };

    const trackPresence = (user: { id: string; name: string }) =>
      channel?.track({ user_id: user.id, name: user.name, color: colorFor(user.id), editing, block: presence.block }).catch(() => undefined);

    (async () => {
      const [user, tenant] = await Promise.all([whoAmI(), currentTenantId().catch(() => '')]);
      if (stopped) return;
      if (!user || !tenant) { startFromSaved(); return; }
      setSelf(user);
      sessionUsers.current.add(user.id);
      const sb = getSupabase();
      try { await sb.realtime.setAuth(); } catch { /* uses the session token anyway */ }
      if (stopped) return;
      const key = `${user.id}:${newId()}`;
      channel = sb.channel(`kb:${tenant}:${pageId}`, { config: { private: true, broadcast: { self: false }, presence: { key } } });
      channelRef.current = channel;

      channel.on('broadcast', { event: 'y' }, ({ payload }) => { if (synced && payload?.u) applyRemote(payload.u); });
      channel.on('broadcast', { event: 'sync-req' }, ({ payload }) => {
        if (!synced || !editing || !payload?.from) return;
        const sv = payload.sv ? fromB64(payload.sv) : undefined;
        send('sync-res', { to: payload.from, u: toB64(Y.encodeStateAsUpdate(doc, sv)) });
      });
      channel.on('broadcast', { event: 'sync-res' }, ({ payload }) => {
        if (payload?.to !== key || !payload.u) return;
        Y.applyUpdate(doc, fromB64(payload.u), 'remote');
        if (!synced) { synced = true; if (syncTimer) clearTimeout(syncTimer); render(); unlock(); }
      });
      channel.on('broadcast', { event: 'saved' }, ({ payload }) => {
        const v = Number(payload?.version);
        if (v) setBaseVersion((cur) => Math.max(cur, v));
      });
      channel.on('presence', { event: 'sync' }, () => {
        const state = channel!.presenceState<any>();
        const list: LivePerson[] = [];
        Object.entries(state).forEach(([k, metas]) => {
          const m = (metas as any[])[0];
          if (!m?.user_id) return;
          list.push({ key: k, user_id: m.user_id, name: String(m.name || 'Someone'), color: m.color || colorFor(m.user_id), editing: !!m.editing, block: m.block || null });
          if (m.editing) sessionUsers.current.add(m.user_id);
        });
        setPeople(list);
      });

      channel.subscribe((status) => {
        if (status === 'SUBSCRIBED') {
          setConnected(true);
          trackPresence(user);
          if (editing && !synced) {
            send('sync-req', { from: key, sv: toB64(Y.encodeStateVector(doc)) });
            syncTimer = setTimeout(startFromSaved, SYNC_WAIT_MS);
          }
        } else if (status === 'CHANNEL_ERROR' || status === 'TIMED_OUT' || status === 'CLOSED') {
          setConnected(false);
          startFromSaved();   // keep editing alone; the versioned save still protects the page
        }
      });

      // Local typing and caret position
      const el = root();
      if (el) {
        const onInput = () => { if (timer) clearTimeout(timer); timer = setTimeout(capture, DEBOUNCE_MS); };
        const onSelect = () => {
          const sel = window.getSelection();
          const block = sel && sel.anchorNode && el.contains(sel.anchorNode) ? blockOf(el, sel.anchorNode) : null;
          const id = block?.getAttribute(ID_ATTR) || null;
          if (id !== presence.block) { presence = { block: id }; trackPresence(user); }
        };
        el.addEventListener('input', onInput);
        document.addEventListener('selectionchange', onSelect);
        cleanups.push(() => { el.removeEventListener('input', onInput); document.removeEventListener('selectionchange', onSelect); });
      }
    })();

    return () => {
      stopped = true;
      if (timer) { clearTimeout(timer); capture(); }
      if (syncTimer) clearTimeout(syncTimer);
      cleanups.forEach((f) => f());
      unlock();
      if (channel) getSupabase().removeChannel(channel).catch(() => undefined);
      channelRef.current = null;
      doc.destroy();
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pageId, editing]);

  const others = useMemo(() => people.filter((p) => p.user_id !== self?.id), [people, self]);

  return {
    connected,
    people,
    others,
    baseVersion,
    sessionUserIds: () => Array.from(sessionUsers.current),
    announceSaved: (v: number) => {
      setBaseVersion(v);
      channelRef.current?.send({ type: 'broadcast', event: 'saved', payload: { version: v } }).catch(() => undefined);
    }
  };
}

export type KbLive = ReturnType<typeof useKbLive>;

// ---------- versioned save ----------

export type LiveSaveResult =
  | { status: 'saved'; id: string; version: number }
  | { status: 'conflict'; version: number; changed_by: string; title: string; body_html: string; updated_at: string };

export const saveLive = (pageId: string, data: Record<string, unknown>, live: KbLive, force = false) =>
  rpc<LiveSaveResult>('docs', 'kb_save_live', {
    p_page: pageId, p_data: data, p_base_version: live.baseVersion, p_live: live.sessionUserIds(), p_force: force
  });

// ---------- UI ----------

const dot = (color: string, size = 26): CSSProperties => ({
  width: size, height: size, borderRadius: '50%', background: color, color: '#fff', fontSize: size * 0.42, fontWeight: 700,
  display: 'inline-flex', alignItems: 'center', justifyContent: 'center', border: '2px solid var(--surface, #fff)', marginLeft: -6
});

// Faces of everyone on the page, editors first
export function LiveAvatars({ live, label = true }: { live: KbLive; label?: boolean }) {
  const unique = new Map<string, LivePerson>();
  live.people.forEach((p) => { const cur = unique.get(p.user_id); if (!cur || (p.editing && !cur.editing)) unique.set(p.user_id, p); });
  const list = Array.from(unique.values()).sort((a, b) => Number(b.editing) - Number(a.editing));
  if (!list.length) return null;
  const editors = list.filter((p) => p.editing).length;
  return (
    <div style={{ display: 'inline-flex', alignItems: 'center', gap: 8 }} aria-label="People on this page">
      <span style={{ display: 'inline-flex', paddingLeft: 6 }}>
        {list.slice(0, 6).map((p) => (
          <span key={p.user_id} title={`${p.name} · ${p.editing ? 'editing' : 'viewing'}`} style={{ ...dot(p.color), opacity: p.editing ? 1 : 0.6 }}>{initials(p.name)}</span>
        ))}
        {list.length > 6 && <span style={dot('#64748b')}>+{list.length - 6}</span>}
      </span>
      {label && <span className="muted" style={{ fontSize: 13 }}>{list.length} here{editors ? ` · ${editors} editing` : ''}{!live.connected ? ' · reconnecting' : ''}</span>}
    </div>
  );
}

// Presence only (view mode): who is looking at this page right now
export function KbPresence({ pageId, version }: { pageId: string; version: number }) {
  const live = useKbLive({ pageId, version });
  return <LiveAvatars live={live} />;
}

// Coloured name tags beside the block each other editor is in. Put inside a position:relative wrapper
// that also contains the editor.
export function LiveTags({ live, editor }: { live: KbLive; editor: () => HTMLElement | null }) {
  const layer = useRef<HTMLDivElement>(null);
  const [, tick] = useState(0);
  useEffect(() => {
    const id = setInterval(() => tick((n) => n + 1), 500);
    return () => clearInterval(id);
  }, []);
  const el = editor();
  const hostTop = layer.current?.getBoundingClientRect().top ?? 0;
  return (
    <div ref={layer} aria-hidden="true" style={{ position: 'absolute', inset: 0, pointerEvents: 'none' }}>
      {el && layer.current && live.others.filter((p) => p.editing && p.block).map((p, i) => {
        const block = el.querySelector(`[${ID_ATTR}="${CSS.escape(p.block!)}"]`) as HTMLElement | null;
        if (!block) return null;
        const top = block.getBoundingClientRect().top - hostTop;
        return (
          <span key={p.key} style={{
            position: 'absolute', right: 4, top: top + i * 2, background: p.color, color: '#fff', fontSize: 11, fontWeight: 600,
            padding: '1px 6px', borderRadius: 4, zIndex: 2, whiteSpace: 'nowrap'
          }}>{p.name}</span>
        );
      })}
    </div>
  );
}
