import { useRouter } from 'next/router';
import { useEffect, useRef } from 'react';

// Hands a prepared draft from the command palette to a page's own create form. The palette
// stores the fields and opens "<page>?prepared=<kind>"; the page's form opens filled in, with
// a note to check it. Nothing is saved: the person reviews and presses Save themselves.

export type PrepareKind = 'invoice' | 'quote' | 'purchase_order' | 'bill' | 'leave' | 'expense' | 'task' | 'deal';

const KEY = 'getly:prepared';
const TTL = 2 * 60_000;

type Stored = { kind: PrepareKind; fields: Record<string, any>; at: number };

export function setPrefill(kind: PrepareKind, fields: Record<string, any>) {
  try { window.sessionStorage.setItem(KEY, JSON.stringify({ kind, fields, at: Date.now() } satisfies Stored)); } catch { /* the form opens empty */ }
}

export function takePrefill(kind: PrepareKind): Record<string, any> | null {
  try {
    const raw = window.sessionStorage.getItem(KEY);
    if (!raw) return null;
    const saved = JSON.parse(raw) as Stored;
    if (saved.kind !== kind) return null;
    window.sessionStorage.removeItem(KEY);
    return Date.now() - saved.at < TTL ? saved.fields : null;
  } catch {
    return null;
  }
}

// Calls open(fields) once, when the page was opened with ?prepared=<kind> and is ready
// (ready = the lists the form needs have loaded), then tidies the address.
export function usePrefill(kind: PrepareKind, ready: boolean, open: (fields: Record<string, any>) => void) {
  const router = useRouter();
  const done = useRef(false);
  useEffect(() => {
    if (done.current || !ready || router.query.prepared !== kind) return;
    done.current = true;
    const fields = takePrefill(kind);
    if (fields) open(fields);
    const url = new URL(window.location.href);
    url.searchParams.delete('prepared');
    router.replace(`${url.pathname}${url.search}${url.hash}`, undefined, { shallow: true, scroll: false });
  }, [ready, router.query.prepared]);
}
