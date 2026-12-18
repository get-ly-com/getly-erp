// Guided buying for purchase requests (migration 8460):
// - NeedBox: one "I need..." search over blanket orders, catalogues, stock items and things asked for before
// - BuyingHints: advice while a request is written (cheaper catalogue price, contract, preferred supplier, quotes rule)
// - BuyingPolicyFields: the quotes rule and preferred suppliers, inside Approval rules
// Rules only, no AI. Everything renders nothing if the 8460 functions are not there yet.
import { useEffect, useRef, useState } from 'react';
import { money } from '@/lib/api';
import { call, ops } from '@/components/OpsKit';

export type RequestLine = { item_id: string; description: string; account_id: string; quantity: string; est_price: string; vendor_id: string };

type NeedHit = { source: 'blanket' | 'catalogue' | 'item' | 'before'; title: string; sub: string; price: number | null; line: Partial<Record<keyof RequestLine, string | number>> };
type Hint = { line: number | null; kind: string; tone: 'good' | 'info' | 'warn'; text: string; fix?: Partial<Record<keyof RequestLine, string | number>> };

const SEARCH_DELAY_MS = 250;
const HINT_DELAY_MS = 400;

const SOURCE_LABEL: Record<NeedHit['source'], string> = {
  blanket: 'Agreed',
  catalogue: 'Catalogue',
  item: 'Stock item',
  before: 'Asked before'
};

// Turns a search hit's partial line into a full form line
export function toRequestLine(partial: NeedHit['line']): RequestLine {
  const text = (v: unknown) => (v === undefined || v === null ? '' : String(v));
  return {
    item_id: text(partial.item_id),
    description: text(partial.description),
    account_id: text(partial.account_id),
    quantity: text(partial.quantity) || '1',
    est_price: text(partial.est_price),
    vendor_id: text(partial.vendor_id)
  };
}

export function NeedBox({ onPick }: { onPick: (title: string, line: RequestLine) => void }) {
  const [query, setQuery] = useState('');
  const [hits, setHits] = useState<NeedHit[] | null>(null);
  const [missing, setMissing] = useState(false);
  const latest = useRef('');

  useEffect(() => {
    const q = query.trim();
    latest.current = q;
    if (q.length < 2) { setHits(null); return undefined; }
    const timer = setTimeout(() => {
      call<NeedHit[]>('need_search', { p_query: q })
        .then((rows) => { if (latest.current === q) setHits(rows || []); })
        .catch(() => { setMissing(true); setHits(null); });
    }, SEARCH_DELAY_MS);
    return () => clearTimeout(timer);
  }, [query]);

  if (missing) return null;
  const pick = (title: string, line: RequestLine) => { setQuery(''); setHits(null); onPick(title, line); };

  return (
    <div className="card" style={{ padding: 'var(--s-4)' }}>
      <label style={{ fontWeight: 600 }}>I need…
        <input type="search" placeholder="e.g. printer paper, gloves, a laptop" value={query} maxLength={100}
          onChange={(e) => setQuery(e.target.value)} aria-describedby="need-help" />
      </label>
      <p id="need-help" className="muted small" style={{ margin: '6px 0 0' }}>
        Searches agreed prices, supplier catalogues, stock items and things asked for before. Pick one to start a request with it filled in.
      </p>
      {hits && (
        <div role="listbox" aria-label="Matches" className="stack" style={{ gap: 4, marginTop: 'var(--s-3)' }}>
          {hits.length === 0 ? (
            <div className={ops.spread}>
              <span className="muted">Nothing found for "{query.trim()}".</span>
              <button type="button" className="link" onClick={() => pick(query.trim(), toRequestLine({ description: query.trim() }))}>Ask for it anyway</button>
            </div>
          ) : hits.map((hit, i) => (
            <button key={`${hit.source}-${i}`} type="button" role="option" aria-selected={false} className="ghost"
              style={{ display: 'flex', justifyContent: 'space-between', gap: 12, textAlign: 'left', width: '100%' }}
              onClick={() => pick(hit.title, toRequestLine(hit.line))}>
              <span>
                <span className={ops.title}>{hit.title}</span>
                <span className={ops.sub}><span className="badge">{SOURCE_LABEL[hit.source]}</span> {hit.sub}</span>
              </span>
              {hit.price !== null && hit.price !== undefined && <strong>{money(hit.price)}</strong>}
            </button>
          ))}
        </div>
      )}
    </div>
  );
}

export function BuyingHints({ lines, onFix }: { lines: RequestLine[]; onFix: (index: number, fix: Partial<RequestLine>) => void }) {
  const [hints, setHints] = useState<Hint[]>([]);
  const signature = JSON.stringify(lines.map((l) => [l.item_id, l.description, l.account_id, l.quantity, l.est_price, l.vendor_id]));

  useEffect(() => {
    const timer = setTimeout(() => {
      call<Hint[]>('buying_hints', { p_lines: lines }).then((rows) => setHints(rows || [])).catch(() => setHints([]));
    }, HINT_DELAY_MS);
    return () => clearTimeout(timer);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [signature]);

  if (hints.length === 0) return null;
  const toneClass = (tone: Hint['tone']) => (tone === 'warn' ? ops.warn : tone === 'good' ? ops.good : '');
  const applyFix = (hint: Hint) => {
    if (hint.line === null || !hint.fix) return;
    const fix: Partial<RequestLine> = {};
    Object.entries(hint.fix).forEach(([key, value]) => { (fix as any)[key] = String(value); });
    onFix(hint.line, fix);
  };

  return (
    <div className="stack" style={{ gap: 6, margin: 'var(--s-3) 0' }} aria-live="polite">
      {hints.map((hint, i) => (
        <div key={`${hint.kind}-${hint.line}-${i}`} className={`${ops.callout} ${toneClass(hint.tone)}`}>
          <div className={ops.spread}>
            <span className="small">
              {hint.line !== null && lines.length > 1 && <strong>Line {hint.line + 1}: </strong>}
              {hint.text}
            </span>
            {hint.fix && hint.line !== null && <button type="button" className="small" onClick={() => applyFix(hint)}>Use this</button>}
          </div>
        </div>
      ))}
    </div>
  );
}

type PreferredRow = { vendor_id: string; scope: 'all' | 'account' | 'item'; account_id: string; item_id: string; note: string };
export type BuyingPolicyState = { quotes_over: string; quotes_needed: string; preferred: PreferredRow[] };

export function loadBuyingPolicy(): Promise<BuyingPolicyState | null> {
  return call<any>('buying_policy_overview').then((p) => ({
    quotes_over: p.quotes_over === null || p.quotes_over === undefined ? '' : String(Number(p.quotes_over)),
    quotes_needed: String(p.quotes_needed || 3),
    preferred: (p.preferred || []).map((r: any) => ({
      vendor_id: r.vendor_id, scope: r.item_id ? 'item' : r.account_id ? 'account' : 'all',
      account_id: r.account_id || '', item_id: r.item_id || '', note: r.note || ''
    }))
  })).catch(() => null);
}

export function saveBuyingPolicy(state: BuyingPolicyState) {
  const incomplete = state.preferred.find((r) => r.vendor_id && ((r.scope === 'account' && !r.account_id) || (r.scope === 'item' && !r.item_id)));
  if (incomplete) return Promise.reject(new Error(`Choose the ${incomplete.scope} for each preferred supplier, or set it to "for everything"`));
  return call('save_buying_policy', { p_data: {
    quotes_over: state.quotes_over,
    quotes_needed: state.quotes_needed,
    preferred: state.preferred.filter((r) => r.vendor_id).map((r) => ({
      vendor_id: r.vendor_id,
      account_id: r.scope === 'account' ? r.account_id : '',
      item_id: r.scope === 'item' ? r.item_id : '',
      note: r.note
    }))
  } });
}

export function BuyingPolicyFields({ value, onChange, vendors, accounts, items }: {
  value: BuyingPolicyState; onChange: (next: BuyingPolicyState) => void; vendors: any[]; accounts: any[]; items: any[];
}) {
  const setRow = (index: number, changes: Partial<PreferredRow>) =>
    onChange({ ...value, preferred: value.preferred.map((r, i) => (i === index ? { ...r, ...changes } : r)) });
  return (
    <>
      <h3 className="small" style={{ margin: 'var(--s-4) 0 8px' }}>Quotes</h3>
      <div className={ops.row} style={{ flexWrap: 'wrap' }}>
        <span>Over</span>
        <input aria-label="Quotes needed over this amount" type="number" min="0" step="0.01" style={{ width: 120 }} placeholder="No limit"
          value={value.quotes_over} onChange={(e) => onChange({ ...value, quotes_over: e.target.value })} />
        <span>ask at least</span>
        <select aria-label="Suppliers to ask" value={value.quotes_needed} onChange={(e) => onChange({ ...value, quotes_needed: e.target.value })}>
          {[2, 3, 4, 5].map((n) => <option key={n} value={n}>{n}</option>)}
        </select>
        <span>suppliers for quotes before ordering</span>
      </div>
      <p className="muted small">Leave it empty for no rule. Calling off a blanket order counts as already quoted.</p>

      <h3 className="small" style={{ margin: 'var(--s-4) 0 8px' }}>Preferred suppliers</h3>
      <div className="stack" style={{ gap: 8 }}>
        {value.preferred.map((row, index) => (
          <div key={index} className={ops.row} style={{ flexWrap: 'wrap' }}>
            <select aria-label="Supplier" value={row.vendor_id} onChange={(e) => setRow(index, { vendor_id: e.target.value })}>
              <option value="">Supplier…</option>
              {vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
            </select>
            <select aria-label="For" value={row.scope} onChange={(e) => setRow(index, { scope: e.target.value as PreferredRow['scope'] })}>
              <option value="all">for everything</option>
              <option value="account">for an account</option>
              <option value="item">for a stock item</option>
            </select>
            {row.scope === 'account' && (
              <select aria-label="Account" value={row.account_id} onChange={(e) => setRow(index, { account_id: e.target.value })}>
                <option value="">Account…</option>
                {accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
              </select>
            )}
            {row.scope === 'item' && (
              <select aria-label="Item" value={row.item_id} onChange={(e) => setRow(index, { item_id: e.target.value })}>
                <option value="">Item…</option>
                {items.map((it) => <option key={it.id} value={it.id}>{it.name}</option>)}
              </select>
            )}
            <input aria-label="Why" placeholder="Why (optional)" maxLength={200} style={{ width: 160 }} value={row.note}
              onChange={(e) => setRow(index, { note: e.target.value })} />
            <button type="button" className="icon-button" aria-label="Remove preferred supplier"
              onClick={() => onChange({ ...value, preferred: value.preferred.filter((_, i) => i !== index) })}>×</button>
          </div>
        ))}
        <div>
          <button type="button" className="link" onClick={() => onChange({ ...value, preferred: [...value.preferred, { vendor_id: '', scope: 'all', account_id: '', item_id: '', note: '' }] })}>
            + Add a preferred supplier
          </button>
        </div>
      </div>
      <p className="muted small">People asking see a hint when they pick someone else. It does not block them.</p>
    </>
  );
}
