import Link from 'next/link';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import Icon from '@/components/Icon';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// The field price book (migration 895): flat-rate services and marked-up materials, picked into estimates and jobs.

export const TIER_LABELS: Record<string, string> = { good: 'Good', better: 'Better', best: 'Best' };
export const TIERS = ['good', 'better', 'best'] as const;

export type PickedLine = { description: string; quantity: string; unit_price: string; service_id?: string; item_id?: string };

// One load of the price book per page, shared by every picker on it
let cache: Promise<any> | null = null;
export function loadPriceBook(fresh = false) {
  if (!cache || fresh) cache = rpc('field', 'pb_overview').catch((err) => { cache = null; throw err; });
  return cache;
}

export const serviceLine = (sv: any): PickedLine => ({
  description: `${sv.name}${sv.customer_description ? `: ${sv.customer_description}` : ''}`.slice(0, 300),
  quantity: '1', unit_price: String(sv.price), service_id: sv.id
});
export const materialLine = (m: any): PickedLine => ({ description: m.name.slice(0, 300), quantity: '1', unit_price: String(m.sell), item_id: m.item_id });

// Search the price book and pick a service or a material. onTiers fills Good, Better and Best at once.
export function PriceBookPicker({ onPick, onTiers, materials = true, label = 'From price book' }: {
  onPick: (line: PickedLine, row: any, kind: 'service' | 'material') => void;
  onTiers?: (byTier: Record<string, any>) => void;
  materials?: boolean;
  label?: string;
}) {
  const [open, setOpen] = useState(false);
  const [book, setBook] = useState<any>(null);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');

  useEffect(() => {
    if (!open || book) return;
    loadPriceBook().then(setBook).catch((err) => setError(err.message));
  }, [open]);

  const q = search.trim().toLowerCase();
  const match = (...values: any[]) => !q || values.some((v) => String(v || '').toLowerCase().includes(q));
  const services: any[] = (book?.services || []).filter((sv: any) => sv.active && match(sv.code, sv.name, sv.category, sv.family));
  const mats: any[] = materials ? (book?.materials || []).filter((m: any) => m.active && match(m.name, m.sku)) : [];
  const families = useMemo(() => {
    const map: Record<string, Record<string, any>> = {};
    for (const sv of book?.services || []) if (sv.active && sv.family && sv.tier) (map[sv.family] ||= {})[sv.tier] = sv;
    return map;
  }, [book]);
  const currency = book?.currency;

  if (!open) {
    return <button type="button" className="small ghost" onClick={() => setOpen(true)}><Icon name="docs" size={14} /> {label}</button>;
  }
  return (
    <div className="card" style={{ display: 'grid', gap: 8, padding: 10, gridColumn: '1 / -1' }}>
      <div style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
        <input type="search" autoFocus aria-label="Search the price book" placeholder="Search by code, name or category" value={search} onChange={(e) => setSearch(e.target.value)} />
        <button type="button" className="small ghost" onClick={() => setOpen(false)} aria-label="Close the price book"><Icon name="x" size={14} /></button>
      </div>
      {error && <p className="muted" style={{ margin: 0 }}>The price book didn’t load: {error}</p>}
      {!book && !error && <p className="muted" style={{ margin: 0 }}>Loading…</p>}
      {book && !services.length && !mats.length && (
        <p className="muted" style={{ margin: 0 }}>
          {(book.services || []).length || (book.materials || []).length ? 'Nothing matches.' : <>The price book is empty. <Link href="/dashboard/field/price-book">Add services and materials</Link>.</>}
        </p>
      )}
      <div style={{ display: 'grid', gap: 4, maxHeight: 280, overflowY: 'auto' }} role="list" aria-label="Price book">
        {services.map((sv) => {
          const tiers = sv.family ? families[sv.family] : undefined;
          return (
            <div key={sv.id} role="listitem" style={{ display: 'flex', gap: 8, alignItems: 'center', justifyContent: 'space-between', padding: '4px 0', borderBottom: '1px solid var(--border)' }}>
              <div style={{ minWidth: 0 }}>
                <strong>{sv.code}</strong> {sv.name}
                {sv.tier && <span className="badge" style={{ marginLeft: 6 }}>{TIER_LABELS[sv.tier]}</span>}
                <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>
                  {[sv.category, sv.labour_hours > 0 ? `${sv.labour_hours} h labour` : '', sv.materials?.length ? `${sv.materials.length} material${sv.materials.length === 1 ? '' : 's'} included` : ''].filter(Boolean).join(' · ')}
                </div>
              </div>
              <span style={{ display: 'flex', gap: 6, alignItems: 'center', flexShrink: 0 }}>
                <span className={s.num}>{money(sv.price, currency)}</span>
                <button type="button" className="small" onClick={() => { onPick(serviceLine(sv), sv, 'service'); setOpen(false); }} aria-label={`Add ${sv.code}`}>Add</button>
                {onTiers && tiers && Object.keys(tiers).length > 1 && (
                  <button type="button" className="small ghost" onClick={() => { onTiers(tiers); setOpen(false); }} title="Put each tier into its own option">All tiers</button>
                )}
              </span>
            </div>
          );
        })}
        {mats.map((m) => (
          <div key={m.id} role="listitem" style={{ display: 'flex', gap: 8, alignItems: 'center', justifyContent: 'space-between', padding: '4px 0', borderBottom: '1px solid var(--border)' }}>
            <div style={{ minWidth: 0 }}>
              {m.name} <span className="badge">Material</span>
              <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>{[m.sku, m.no_cost ? 'list price' : `${m.markup_pct}% markup`].filter(Boolean).join(' · ')}</div>
            </div>
            <span style={{ display: 'flex', gap: 6, alignItems: 'center', flexShrink: 0 }}>
              <span className={s.num}>{money(m.sell, currency)}</span>
              <button type="button" className="small" onClick={() => { onPick(materialLine(m), m, 'material'); setOpen(false); }} aria-label={`Add ${m.name}`}>Add</button>
            </span>
          </div>
        ))}
      </div>
    </div>
  );
}

// Job page: flat-rate services, materials and lines typed by hand. These go on the invoice with labour and parts.
export function JobChargesPanel({ job, editable, onChanged }: { job: any; editable: boolean; onChanged: () => void }) {
  const [extras, setExtras] = useState<any>(null);
  const [typing, setTyping] = useState(false);
  const [line, setLine] = useState({ description: '', quantity: '1', unit_price: '' });
  const [takeStock, setTakeStock] = useState(true);
  const { busy, run } = useSubmit();

  const load = () => rpc('field', 'job_extras', { p_job: job.id }).then(setExtras).catch(() => setExtras({ lines: [] }));
  useEffect(() => { load(); }, [job.id, job.status, (job.parts || []).length]);

  const act = (task: () => Promise<any>, done: string, detail?: string) => run(async () => {
    try {
      setExtras(await task());
      toast.success(done, { detail });
      onChanged();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  const pick = (picked: PickedLine, row: any, kind: 'service' | 'material') => {
    if (kind === 'material') {
      return act(() => rpc('field', 'job_material_add', { p_job: job.id, p_item: row.item_id, p_quantity: 1, p_location: job.van?.id || null }),
        'Material added', `${row.name} is in Parts used at ${money(row.sell, extras?.currency)}`);
    }
    return act(() => rpc('field', 'job_line_add', { p_job: job.id, p_data: { service_id: row.id, take_stock: takeStock, location_id: job.van?.id || null } }),
      'Service added', row.materials?.length && takeStock ? 'Its materials came off stock at no extra charge' : picked.description);
  };

  const addTyped = (event: FormEvent) => {
    event.preventDefault();
    return act(() => rpc('field', 'job_line_add', { p_job: job.id, p_data: line }), 'Line added', line.description)
      .then(() => { setLine({ description: '', quantity: '1', unit_price: '' }); setTyping(false); });
  };

  const remove = async (row: any) => {
    if (row.included_parts > 0 && !(await confirmDialog(`Remove ${row.description}? Its materials go back into stock.`))) return;
    return act(() => rpc('field', 'job_line_remove', { p_line: row.id }), 'Line removed');
  };

  const lines: any[] = extras?.lines || [];
  const currency = extras?.currency;
  return (
    <section className={`card ${s.panel}`} aria-labelledby="charges">
      <div className={s.panelHead}>
        <h2 id="charges"><Icon name="invoice" size={16} /> Price book and other charges</h2>
        {lines.length > 0 && <strong className={s.num}>{money(extras.lines_total, currency)}</strong>}
      </div>
      {lines.length === 0 && <p className="muted" style={{ margin: 0 }}>{editable ? 'Add a flat-rate service from the price book, or type a charge. They go on the invoice with labour and parts.' : 'No extra charges.'}</p>}
      {lines.map((row) => (
        <div key={row.id} className={s.partRow}>
          <div style={{ minWidth: 0 }}>
            <div style={{ fontWeight: 550, overflowWrap: 'anywhere' }}>{row.code ? `${row.code} ` : ''}{row.description}</div>
            {row.included_parts > 0 && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>Materials included, shown in Parts used at no charge</div>}
          </div>
          <span className="num">{Number(row.quantity)} × {money(row.unit_price, currency)}</span>
          {editable ? <button className="small ghost" onClick={() => remove(row)} disabled={busy} aria-label={`Remove ${row.description}`}><Icon name="x" size={14} /></button> : <span />}
        </div>
      ))}
      {editable && (
        <div style={{ display: 'grid', gap: 8 }}>
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
            <PriceBookPicker onPick={pick} />
            {!typing && <button type="button" className="small ghost" onClick={() => setTyping(true)}><Icon name="plus" size={14} /> Type a line</button>}
            <label className={s.inlineCheck} style={{ fontSize: 'var(--text-sm)' }}>
              <input type="checkbox" checked={takeStock} onChange={(e) => setTakeStock(e.target.checked)} /> Take a service’s materials off stock
            </label>
          </div>
          {typing && (
            <form onSubmit={addTyped} style={{ display: 'grid', gridTemplateColumns: 'minmax(0, 3fr) minmax(56px, 1fr) minmax(80px, 1.3fr) auto', gap: 6, alignItems: 'end' }}>
              <label>Line<input required maxLength={500} value={line.description} onChange={(e) => setLine({ ...line, description: e.target.value })} placeholder="Call-out fee" /></label>
              <label>Qty<input type="number" min="0.01" step="any" required value={line.quantity} onChange={(e) => setLine({ ...line, quantity: e.target.value })} /></label>
              <label>Price<input type="number" min="0" step="0.01" required value={line.unit_price} onChange={(e) => setLine({ ...line, unit_price: e.target.value })} /></label>
              <span style={{ display: 'flex', gap: 4 }}>
                <button disabled={busy} aria-busy={busy}>Add</button>
                <button type="button" className="ghost" onClick={() => setTyping(false)}>Cancel</button>
              </span>
            </form>
          )}
        </div>
      )}
    </section>
  );
}
