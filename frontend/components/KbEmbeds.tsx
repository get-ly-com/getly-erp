import { ReactNode, RefObject, useEffect, useMemo, useState } from 'react';
import { createPortal } from 'react-dom';
import { createRoot } from 'react-dom/client';
import Modal from '@/components/Modal';
import { formatDate, isUuid, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import d from '@/styles/docs.module.css';

// Live ERP data inside knowledge base pages.
// A page keeps only <div data-kb-embed="type" data-id="uuid" data-opts="key=value;..."> with a fixed label.
// Figures are read when the page is shown, through docs.kb_embeds_resolve, with the viewer's own rights
// (migration 8476). Someone without access sees "You don't have access to this".

export type EmbedType = 'customer' | 'supplier' | 'invoices' | 'stock' | 'project' | 'kpi' | 'chart' | 'employee' | 'team';
type SearchType = 'customer' | 'supplier' | 'item' | 'project' | 'employee' | 'department';
type Opts = Record<string, string>;
type Hit = { id: string; label: string; sub: string };
type Spec = { type: EmbedType; id: string; opts: Opts };

export const MAX_EMBEDS = 30;

const TYPES: Record<EmbedType, { label: string; search?: SearchType; needsRecord: boolean }> = {
  customer: { label: 'Customer card', search: 'customer', needsRecord: true },
  supplier: { label: 'Supplier card', search: 'supplier', needsRecord: true },
  invoices: { label: 'Invoice list', search: 'customer', needsRecord: false },
  stock: { label: 'Stock level', search: 'item', needsRecord: true },
  project: { label: 'Project status', search: 'project', needsRecord: true },
  kpi: { label: 'KPI number', needsRecord: false },
  chart: { label: 'Sales chart', needsRecord: false },
  employee: { label: 'Employee card', search: 'employee', needsRecord: true },
  team: { label: 'Team list', search: 'department', needsRecord: false }
};

const OPT_KEYS = new Set(['status', 'limit', 'customer', 'metric']);
const OPT_VALUE = /^[a-z0-9_-]{1,40}$/i;
const KPI_METRICS: { value: string; label: string }[] = [
  { value: 'sales_month', label: 'Sales this month' },
  { value: 'cash', label: 'Cash in bank' },
  { value: 'overdue', label: 'Overdue from customers' }
];

const isType = (value: string | null): value is EmbedType => !!value && Object.prototype.hasOwnProperty.call(TYPES, value);

export const parseOpts = (raw: string | null): Opts => {
  const out: Opts = {};
  (raw || '').split(';').forEach((pair) => {
    const [key, value] = pair.split('=');
    if (key && value && OPT_KEYS.has(key) && OPT_VALUE.test(value)) out[key] = value;
  });
  return out;
};

const stringifyOpts = (opts: Opts) => Object.entries(opts).filter(([k, v]) => OPT_KEYS.has(k) && OPT_VALUE.test(v)).map(([k, v]) => `${k}=${v}`).join(';');

const placeholderText = (type: EmbedType) => `ERP data: ${TYPES[type].label}`;

// The HTML a page stores for one embed. No record data, only the type, the id and the options.
export function embedHtml(type: EmbedType, id: string, opts: Opts): string {
  const safeId = isUuid(id) ? id : '';
  const optText = stringifyOpts(opts);
  return `<div data-kb-embed="${type}"${safeId ? ` data-id="${safeId}"` : ''}${optText ? ` data-opts="${optText}"` : ''} contenteditable="false">${placeholderText(type)}</div><p><br></p>`;
}

// Used by cleanHtml: keeps a well-formed embed div (checked attributes, fixed label) and says so.
// Anything else about the element is left for cleanHtml to strip.
export function cleanEmbedNode(el: Element): boolean {
  if (el.tagName !== 'DIV') return false;
  const type = el.getAttribute('data-kb-embed');
  if (!isType(type)) return false;
  const id = el.getAttribute('data-id') || '';
  const opts = stringifyOpts(parseOpts(el.getAttribute('data-opts')));
  Array.from(el.attributes).forEach((attr) => el.removeAttribute(attr.name));
  el.setAttribute('data-kb-embed', type);
  if (isUuid(id)) el.setAttribute('data-id', id);
  if (opts) el.setAttribute('data-opts', opts);
  el.setAttribute('contenteditable', 'false');
  el.textContent = placeholderText(type);
  return true;
}

const readSpec = (el: Element): Spec | null => {
  const type = el.getAttribute('data-kb-embed');
  if (!isType(type)) return null;
  return { type, id: el.getAttribute('data-id') || '', opts: parseOpts(el.getAttribute('data-opts')) };
};

const resolve = (specs: Spec[]) => rpc<any[]>('docs', 'kb_embeds_resolve', { p_embeds: specs.slice(0, MAX_EMBEDS) });

// ---------- live view ----------

// Finds the embed placeholders inside `root` and fills them with live data, all in one request.
export function KbEmbedLive({ root, html }: { root: RefObject<HTMLElement | null>; html: string | null }) {
  const [nodes, setNodes] = useState<Element[]>([]);
  const [results, setResults] = useState<any[] | null>(null);
  const [failed, setFailed] = useState(false);

  useEffect(() => {
    const box = root.current;
    if (!box) return;
    const found = Array.from(box.querySelectorAll('[data-kb-embed]'));
    found.forEach((node) => { node.textContent = ''; });
    setNodes(found);
    setResults(null);
    setFailed(false);
    const specs = found.slice(0, MAX_EMBEDS).map((node) => readSpec(node) || { type: 'none' as EmbedType, id: '', opts: {} });
    if (!specs.length) return;
    let live = true;
    resolve(specs).then((rows) => { if (live) setResults(Array.isArray(rows) ? rows : []); }).catch(() => { if (live) setFailed(true); });
    return () => { live = false; };
  }, [root, html]);

  return (
    <>
      {nodes.map((node, index) => {
        const spec = readSpec(node);
        const body = index >= MAX_EMBEDS
          ? <p className="muted">Only the first {MAX_EMBEDS} live items on a page are shown.</p>
          : !spec ? null
            : failed ? <p className="muted">Could not load this. Try again later.</p>
              : results === null ? <p className="muted">Loading…</p>
                : <EmbedView spec={spec} data={results[index]} />;
        return createPortal(<div className={d.embedCard}>{body}</div>, node, `embed-${index}`);
      })}
    </>
  );
}

const LINKS: Partial<Record<EmbedType, (id: string) => string>> = {
  customer: () => '/dashboard/accounting/customers',
  supplier: () => '/dashboard/accounting/vendors',
  stock: (id) => `/dashboard/inventory?open=${encodeURIComponent(id)}`,
  project: (id) => `/dashboard/projects/${encodeURIComponent(id)}`,
  employee: (id) => `/dashboard/hr/employee/${encodeURIComponent(id)}`,
  team: () => '/dashboard/hr/team',
  invoices: () => '/dashboard/accounting',
  kpi: () => '/dashboard/accounting',
  chart: () => '/dashboard/accounting'
};

function Head({ spec, title }: { spec: Spec; title: string }) {
  const link = LINKS[spec.type]?.(spec.id);
  return (
    <div className={d.embedHead}>
      <span className={d.embedKind}>{TYPES[spec.type].label}</span>
      <strong>{title}</strong>
      {link && <a href={link}>Open</a>}
    </div>
  );
}

const Row = ({ label, value }: { label: string; value: ReactNode }) => (
  <div className={d.embedRow}><span className="muted">{label}</span><span>{value ?? '—'}</span></div>
);

export function EmbedView({ spec, data }: { spec: Spec; data: any }) {
  if (!data) return <p className="muted">Nothing to show.</p>;
  if (data.denied) return <p className="muted">You don&apos;t have access to this.</p>;
  if (data.missing) return <p className="muted">This record no longer exists.</p>;
  if (data.error) return <p className="muted">{String(data.error)}</p>;
  switch (spec.type) {
    case 'customer':
    case 'supplier':
      return (
        <>
          <Head spec={spec} title={data.name} />
          <Row label="Contact" value={[data.email, data.phone].filter(Boolean).join(' · ') || '—'} />
          {data.money && <Row label={spec.type === 'customer' ? 'They owe' : 'We owe'} value={money(data.owed)} />}
          {spec.type === 'customer'
            ? <><Row label="Open invoices" value={data.open_invoices} /><Row label="Last invoice" value={formatDate(data.last_invoice)} /></>
            : <><Row label="Open bills" value={data.open_bills} /><Row label="Last bill" value={formatDate(data.last_bill)} /><Row label="Items supplied" value={data.items_supplied} /></>}
        </>
      );
    case 'invoices':
      return (
        <>
          <Head spec={spec} title={`${data.status === 'overdue' ? 'Overdue' : data.status === 'all' ? 'All' : 'Unpaid'} invoices${data.customer ? ` for ${data.customer}` : ''}`} />
          {(data.rows || []).length === 0 ? <p className="muted">No invoices.</p> : (
            <table className={d.embedTable}>
              <thead><tr><th>Invoice</th><th>Customer</th><th>Due</th>{data.money && <th>Balance</th>}</tr></thead>
              <tbody>
                {data.rows.map((row: any) => (
                  <tr key={row.id}>
                    <td><a href={`/dashboard/accounting/invoice/${encodeURIComponent(row.id)}`}>{row.number || 'Invoice'}</a></td>
                    <td>{row.customer || '—'}</td>
                    <td className={row.overdue ? d.embedBad : undefined}>{formatDate(row.due)}</td>
                    {data.money && <td>{money(row.balance, row.currency || undefined)}</td>}
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </>
      );
    case 'stock':
      return (
        <>
          <Head spec={spec} title={`${data.name}${data.sku ? ` (${data.sku})` : ''}`} />
          <Row label="On hand" value={`${data.on_hand ?? 0} ${data.unit || ''}`} />
          <Row label="Committed" value={data.committed} />
          <Row label="Available" value={<span className={Number(data.available) <= Number(data.reorder_level || 0) ? d.embedBad : undefined}>{data.available}</span>} />
          {(data.locations || []).map((loc: any) => <Row key={loc.name} label={`At ${loc.name}`} value={loc.qty} />)}
        </>
      );
    case 'project': {
      const pct = data.total ? Math.round((Number(data.done) / Number(data.total)) * 100) : 0;
      return (
        <>
          <Head spec={spec} title={data.name} />
          <Row label="Status" value={String(data.status || '').replace('_', ' ')} />
          <Row label="Progress" value={`${pct}% (${data.done} of ${data.total} tasks done)`} />
          <div className={d.embedBar}><span style={{ width: `${pct}%` }} /></div>
          <Row label="Overdue tasks" value={<span className={data.overdue ? d.embedBad : undefined}>{data.overdue}</span>} />
          {(data.open || []).length > 0 && (
            <ul className={d.embedList}>
              {data.open.map((t: any, i: number) => <li key={i}>{t.title}{t.due ? <span className={t.overdue ? d.embedBad : 'muted'}> · due {formatDate(t.due)}</span> : null}</li>)}
            </ul>
          )}
        </>
      );
    }
    case 'kpi': {
      const prev = data.previous === null || data.previous === undefined ? null : Number(data.previous);
      const diff = prev === null ? null : Number(data.value) - prev;
      const good = diff === null ? null : data.lower_is_better ? diff <= 0 : diff >= 0;
      return (
        <>
          <Head spec={spec} title={data.label} />
          <div className={d.embedBig}>{money(data.value)}</div>
          {diff !== null && (
            <p className={good ? d.embedGood : d.embedBad}>
              {diff >= 0 ? 'Up' : 'Down'} {money(Math.abs(diff))} on {data.previous_label} ({money(prev)})
            </p>
          )}
        </>
      );
    }
    case 'chart':
      return <><Head spec={spec} title={data.label} /><MiniBars points={data.points || []} /></>;
    case 'employee':
      return (
        <>
          <Head spec={spec} title={data.name} />
          <Row label="Job title" value={data.job_title} />
          <Row label="Department" value={data.department} />
          <Row label="Works at" value={data.work_location} />
          {data.left && <p className="muted">Has left the company.</p>}
        </>
      );
    case 'team':
      return (
        <>
          <Head spec={spec} title={data.department ? `Team: ${data.department}` : 'Everyone'} />
          {(data.rows || []).length === 0 ? <p className="muted">No one here yet.</p> : (
            <ul className={d.embedList}>
              {data.rows.map((p: any) => <li key={p.id}><a href={`/dashboard/hr/employee/${encodeURIComponent(p.id)}`}>{p.name}</a>{p.job_title ? <span className="muted"> · {p.job_title}</span> : null}</li>)}
            </ul>
          )}
        </>
      );
    default:
      return null;
  }
}

function MiniBars({ points }: { points: { month: string; value: number }[] }) {
  const max = Math.max(1, ...points.map((p) => Number(p.value) || 0));
  return (
    <div className={d.embedChart} role="img" aria-label={points.map((p) => `${p.month}: ${money(p.value)}`).join(', ')}>
      {points.map((p) => (
        <div key={p.month} className={d.embedCol} title={`${p.month}: ${money(p.value)}`}>
          <span style={{ height: `${Math.max(2, (Number(p.value) / max) * 100)}%` }} />
          <small>{p.month.split(' ')[0]}</small>
        </div>
      ))}
    </div>
  );
}

// ---------- picker ----------

function EmbedPicker({ onInsert, onClose }: { onInsert: (html: string) => void; onClose: () => void }) {
  const [type, setType] = useState<EmbedType>('customer');
  const [q, setQ] = useState('');
  const [hits, setHits] = useState<Hit[]>([]);
  const [picked, setPicked] = useState<Hit | null>(null);
  const [opts, setOpts] = useState<Opts>({});
  const [searchError, setSearchError] = useState('');
  const [preview, setPreview] = useState<any>(null);
  const meta = TYPES[type];

  useEffect(() => { setQ(''); setHits([]); setPicked(null); setPreview(null); setSearchError(''); setOpts(type === 'kpi' ? { metric: 'sales_month' } : type === 'invoices' ? { status: 'unpaid', limit: '10' } : {}); }, [type]);

  useEffect(() => {
    if (!meta.search) return;
    let live = true;
    const timer = window.setTimeout(() => {
      rpc<Hit[]>('docs', 'kb_embed_search', { p_type: meta.search, p_q: q })
        .then((rows) => { if (live) { setHits(Array.isArray(rows) ? rows : []); setSearchError(''); } })
        .catch((e) => { if (live) { setHits([]); setSearchError(e?.message || 'Could not search'); } });
    }, 250);
    return () => { live = false; window.clearTimeout(timer); };
  }, [q, type]);

  // For an invoice list the picked customer is a filter, for a team it is the department
  const spec = useMemo<Spec>(() => {
    if (type === 'invoices') return { type, id: '', opts: picked ? { ...opts, customer: picked.id } : opts };
    return { type, id: picked?.id || '', opts };
  }, [type, picked, opts]);
  const ready = !meta.needsRecord || !!picked;

  useEffect(() => {
    if (!ready) { setPreview(null); return; }
    let live = true;
    setPreview(undefined);
    resolve([spec]).then((rows) => { if (live) setPreview(rows?.[0] ?? null); }).catch(() => { if (live) setPreview({ error: 'Could not load a preview' }); });
    return () => { live = false; };
  }, [spec, ready]);

  return (
    <Modal title="Insert ERP data" onClose={onClose} wide>
      <div className={d.embedPicker}>
        <label>What to show
          <select value={type} onChange={(e) => setType(e.target.value as EmbedType)}>
            {(Object.keys(TYPES) as EmbedType[]).map((t) => <option key={t} value={t}>{TYPES[t].label}</option>)}
          </select>
        </label>

        {meta.search && (
          <div>
            <label>{type === 'invoices' ? 'Customer (optional)' : type === 'team' ? 'Department (optional, empty means everyone)' : 'Find the record'}
              <input type="search" value={q} placeholder="Type to search" onChange={(e) => setQ(e.target.value)} />
            </label>
            {searchError && <p className="muted">{searchError}</p>}
            {picked && <p>Chosen: <strong>{picked.label}</strong> <button type="button" className="small" onClick={() => setPicked(null)}>Clear</button></p>}
            {!picked && hits.length > 0 && (
              <ul className={d.embedHits}>
                {hits.map((h) => (
                  <li key={h.id}><button type="button" onClick={() => setPicked(h)}>{h.label}{h.sub ? <span className="muted"> · {h.sub}</span> : null}</button></li>
                ))}
              </ul>
            )}
          </div>
        )}

        {type === 'invoices' && (
          <div className={d.embedOpts}>
            <label>Which
              <select value={opts.status || 'unpaid'} onChange={(e) => setOpts({ ...opts, status: e.target.value })}>
                <option value="unpaid">Unpaid</option><option value="overdue">Overdue</option><option value="all">All</option>
              </select>
            </label>
            <label>How many
              <select value={opts.limit || '10'} onChange={(e) => setOpts({ ...opts, limit: e.target.value })}>
                {['5', '10', '20'].map((n) => <option key={n} value={n}>{n}</option>)}
              </select>
            </label>
          </div>
        )}
        {type === 'kpi' && (
          <label>Number
            <select value={opts.metric || 'sales_month'} onChange={(e) => setOpts({ metric: e.target.value })}>
              {KPI_METRICS.map((m) => <option key={m.value} value={m.value}>{m.label}</option>)}
            </select>
          </label>
        )}

        <div>
          <p className="muted">Preview (each reader sees this with their own access)</p>
          <div className={d.embedCard}>
            {!ready ? <p className="muted">Choose a record first.</p> : preview === undefined ? <p className="muted">Loading…</p> : <EmbedView spec={spec} data={preview} />}
          </div>
        </div>

        <div className={d.embedActions}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button type="button" className="primary" disabled={!ready} onClick={() => { onInsert(embedHtml(spec.type, spec.id, spec.opts)); onClose(); }}>Insert</button>
        </div>
      </div>
    </Modal>
  );
}

// Opens the picker on top of the page. onInsert gets the HTML to put into the editor.
// Kept as a plain function so a slash menu or toolbar can call it.
export function openEmbedPicker(onInsert: (html: string) => void): void {
  if (typeof document === 'undefined') return;
  const host = document.createElement('div');
  document.body.appendChild(host);
  const root = createRoot(host);
  const close = () => { root.unmount(); host.remove(); };
  root.render(<EmbedPicker onInsert={onInsert} onClose={close} />);
}
