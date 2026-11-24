import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Drawer from '@/components/Drawer';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

export default function ShopDiscounts() {
  return <AppShell><DiscountsApp /></AppShell>;
}

const STATUS: Record<string, [string, string]> = {
  live: ['paid', 'Live'],
  scheduled: ['pending', 'Starts later'],
  expired: ['void', 'Ended'],
  used_up: ['due', 'Used up'],
  off: ['cancelled', 'Off']
};

const gives = (row: any, currency?: string) =>
  row.kind === 'percent' ? `${Number(row.value)}% off` : row.kind === 'fixed' ? `${amount(row.value, currency)} off` : 'Free shipping';

const when = (value?: string | null) => (value ? new Date(value).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' }) : '');

function DiscountsApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [rows, setRows] = useState<any[] | null>(null);
  const [products, setProducts] = useState<any[]>([]);
  const [currency, setCurrency] = useState<string | undefined>();
  const [error, setError] = useState('');
  const [view, setView] = useState('');
  const [find, setFindCode] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const [codes, items, config] = await Promise.all([
        rpc('commerce', 'list_discount_codes'), rpc('commerce', 'list_products'), rpc('commerce', 'get_settings')
      ]);
      setRows(codes);
      setProducts((items || []).filter((i: any) => !i.variant_of));
      setCurrency(config?.settings?.currency);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const toggle = (row: any) => run(async () => {
    try {
      await rpc('commerce', 'set_discount_active', { p_id: row.id, p_active: !row.active });
      toast.success(row.active ? 'Code turned off' : 'Code turned on', { detail: row.code });
      await load();
    } catch (err: any) {
      toast.error('Not saved', { detail: err.message });
    }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Discounts</h1>
        <p className="muted">Codes shoppers type at checkout in your online shop. One code per order.</p>
      </div>
      {canEdit && <button className="primary" onClick={() => setEditing({})}>New code</button>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Discounts didn’t load" message={error} onRetry={load} /></div>;
  if (!rows) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={5} columns={6} /></div>;

  const live = rows.filter((r) => r.status === 'live').length;
  const used = rows.reduce((n, r) => n + Number(r.used || 0), 0);
  const saved = rows.reduce((n, r) => n + Number(r.saved || 0), 0);

  const count = (k: string) => rows.filter((r) => !k || r.status === k).length;
  const list = rows.filter((r) => (!view || r.status === view) && (!find.trim() || `${r.code} ${r.note || ''}`.toLowerCase().includes(find.trim().toLowerCase())));
  const endingSoon = rows.filter((r) => r.status === 'live' && r.ends_at && new Date(r.ends_at).getTime() - Date.now() < 7 * 864e5);
  const nearlyUsed = rows.filter((r) => r.status === 'live' && Number(r.usage_limit) > 0 && Number(r.used) / Number(r.usage_limit) >= 0.8);
  return (
    <div className="stack">
      <ShopNav />
      {head}
      {rows.length > 0 && <Attention clear="No live code ends this week or is close to its limit." items={[
        endingSoon.length > 0 && { label: `${endingSoon.length} live ${endingSoon.length === 1 ? 'code ends' : 'codes end'} within 7 days: ${endingSoon.slice(0, 3).map((r) => r.code).join(', ')}`, tone: 'warn' },
        nearlyUsed.length > 0 && { label: `${nearlyUsed.length} ${nearlyUsed.length === 1 ? 'code is' : 'codes are'} at 80% or more of the usage limit`, tone: 'warn' },
        rows.length > 0 && count('live') === 0 && { label: 'No code is live right now', tone: 'warn', onClick: canEdit ? () => setEditing({}) : undefined, cta: canEdit ? 'New code' : undefined }
      ]} />}
      {rows.length === 0 ? (
        <div className="card">
          <EmptyState icon="paid" title="No discount codes yet" line="Make a code like SUMMER10 for 10% off, a fixed amount off, or free shipping."
            action={canEdit ? { label: 'New code', onClick: () => setEditing({}) } : undefined} />
        </div>
      ) : (
        <>
          <div className="stats">
            <Stat label="Live codes" value={live} />
            <Stat label="Times used" value={used} />
            <Stat label="Shoppers saved" value={amount(saved, currency)} />
          </div>
          <div className="card">
            <div className={s.filterBar}>
              <div className={s.segScroll}>
                <Segmented label="Status" value={view} onChange={setView}
                  options={[{ value: '', label: `All (${count('')})` }, ...Object.entries(STATUS).filter(([k]) => count(k) > 0).map(([value, [, label]]) => ({ value, label: `${label} (${count(value)})` }))]} />
              </div>
              <input type="search" value={find} onChange={(e) => setFindCode(e.target.value)} placeholder="Find a code" aria-label="Find a code" />
            </div>
            {list.length === 0 && <EmptyState compact icon="search" title="No codes match" action={{ label: 'Clear filters', onClick: () => { setView(''); setFindCode(''); } }} />}
            <div className={`table-wrap ${s.hide3} ${s.hide4} ${s.hide5}`} hidden={list.length === 0}>
              <table>
                <thead><tr><th>Code</th><th>Gives</th><th>Rules</th><th>Dates</th><th className="num">Used</th><th>Status</th>{canEdit && <th />}</tr></thead>
                <tbody>
                  {list.map((row) => {
                    const [tone, label] = STATUS[row.status] || ['', row.status];
                    const rules = [
                      row.min_subtotal ? `Orders of ${amount(row.min_subtotal, currency)} or more` : '',
                      row.applies_to === 'products' ? `Only ${(row.products || []).map((p: any) => p.name).join(', ')}` : '',
                      row.per_customer_limit ? `${row.per_customer_limit} per shopper` : ''
                    ].filter(Boolean);
                    return (
                      <tr key={row.id}>
                        <td className="wrap"><strong>{row.code}</strong>{row.note && <div className="muted small">{row.note}</div>}</td>
                        <td>{gives(row, currency)}</td>
                        <td className="wrap small">{rules.length ? rules.join(' · ') : <span className="muted">Any order</span>}</td>
                        <td className="small">{row.starts_at || row.ends_at ? `${when(row.starts_at) || 'Now'} to ${when(row.ends_at) || 'no end'}` : <span className="muted">Always</span>}</td>
                        <td className="num">{row.used}{row.usage_limit ? ` of ${row.usage_limit}` : ''}</td>
                        <td><span className={`badge ${tone}`}>{label}</span></td>
                        {canEdit && (
                          <td className="row-actions">
                            <button className="small" disabled={busy} onClick={() => toggle(row)}>{row.active ? 'Turn off' : 'Turn on'}</button>{' '}
                            <button className="small" onClick={() => setEditing(row)}>Edit</button>
                          </td>
                        )}
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          </div>
        </>
      )}
      {editing && <CodeForm code={editing} products={products} currency={currency} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}

const toLocal = (value?: string | null) => {
  if (!value) return '';
  const d = new Date(value);
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`;
};

const KINDS: { value: string; label: string; line: string }[] = [
  { value: 'percent', label: 'Percent off', line: 'e.g. 10% off the order' },
  { value: 'fixed', label: 'Amount off', line: 'e.g. 5.00 off the order' },
  { value: 'free_shipping', label: 'Free shipping', line: 'No delivery charge' }
];

// Easy to read aloud: no 0/O or 1/I
const randomCode = () => {
  const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  const pick = () => chars[Math.floor(Math.random() * chars.length)];
  return `SAVE-${Array.from({ length: 6 }, pick).join('')}`;
};

function CodeForm({ code, products, currency, onClose, onSaved }: { code: any; products: any[]; currency?: string; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    code: code.code || '', kind: code.kind || 'percent', value: code.value != null && code.kind !== 'free_shipping' ? String(Number(code.value)) : '',
    min_subtotal: code.min_subtotal != null ? String(Number(code.min_subtotal)) : '', starts_at: toLocal(code.starts_at), ends_at: toLocal(code.ends_at),
    usage_limit: code.usage_limit != null ? String(code.usage_limit) : '', per_customer_limit: code.per_customer_limit != null ? String(code.per_customer_limit) : '',
    applies_to: code.applies_to || 'all', item_ids: (code.item_ids || []) as string[], note: code.note || ''
  });
  const [find, setFind] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const listed = useMemo(() => products.filter((p) => !find.trim() || `${p.name} ${p.sku || ''}`.toLowerCase().includes(find.trim().toLowerCase())).slice(0, 50), [products, find]);

  // What the shopper is told, in plain words, as you type
  const value = Number(form.value) || 0;
  const offer = form.kind === 'free_shipping' ? 'Free shipping' : form.kind === 'percent' ? `${value || '…'}% off` : `${value ? amount(value, currency) : '…'} off`;
  const chosen = products.filter((p) => form.item_ids.includes(p.item_id));
  const lines = [
    form.applies_to === 'products' ? (chosen.length ? `On ${chosen.slice(0, 3).map((p) => p.name).join(', ')}${chosen.length > 3 ? ` and ${chosen.length - 3} more` : ''}` : 'On products you choose (none yet)') : 'On the whole order',
    Number(form.min_subtotal) > 0 ? `When the order is ${amount(form.min_subtotal, currency)} or more` : 'No minimum order',
    form.usage_limit ? `${form.usage_limit} uses in total` : 'No limit on uses',
    form.per_customer_limit ? `${form.per_customer_limit} per shopper` : 'Shoppers can use it again',
    form.starts_at && new Date(form.starts_at) > new Date() ? `Starts ${when(new Date(form.starts_at).toISOString())}` : 'Works from today',
    form.ends_at ? `Ends ${when(new Date(form.ends_at).toISOString())}` : 'Never ends'
  ];
  const warn = form.kind === 'percent' && value > 50 ? 'Over 50% off. Check this is what you mean.'
    : form.kind === 'fixed' && Number(form.min_subtotal) > 0 && value >= Number(form.min_subtotal) ? 'The amount off is as big as the minimum order, so some orders become free.'
    : form.ends_at && form.starts_at && new Date(form.ends_at) <= new Date(form.starts_at) ? 'The end is before the start.' : '';

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('commerce', 'save_discount_code', {
          p_id: code.id || null,
          p_data: {
            code: form.code, kind: form.kind, value: form.kind === 'free_shipping' ? 0 : form.value,
            min_subtotal: form.min_subtotal || null,
            starts_at: form.starts_at ? new Date(form.starts_at).toISOString() : null,
            ends_at: form.ends_at ? new Date(form.ends_at).toISOString() : null,
            usage_limit: form.usage_limit || null, per_customer_limit: form.per_customer_limit || null,
            applies_to: form.applies_to, item_ids: form.applies_to === 'products' ? form.item_ids : [], note: form.note
          }
        });
        toast.success(code.id ? 'Code saved' : 'Code made', { detail: form.code.toUpperCase() });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Drawer open onClose={onClose} width={780} title={code.id ? `Edit ${code.code}` : 'New discount code'}
      footer={<div style={{ display: 'flex', gap: 8 }}><button className="primary" form="code-form" disabled={busy}>{busy ? 'Saving…' : code.id ? 'Save' : 'Make code'}</button><button type="button" onClick={onClose}>Cancel</button></div>}>
      <div className={s.discountLayout}>
        <form id="code-form" onSubmit={submit} className="stack">
          <section className={s.editorSection} aria-labelledby="dc-code">
            <h3 id="dc-code">Code</h3>
            <div className={s.codeRow}>
              <input required maxLength={32} pattern="[A-Za-z0-9][A-Za-z0-9_\-]{1,31}" value={form.code} onChange={(e) => set('code', e.target.value.toUpperCase())} placeholder="SUMMER10" aria-labelledby="dc-code" />
              <button type="button" className="always" onClick={() => set('code', randomCode())}>Generate</button>
            </div>
            <span className="muted small">Shoppers type this at checkout. Letters, numbers and dashes.</span>
          </section>

          <section className={s.editorSection} aria-labelledby="dc-kind">
            <h3 id="dc-kind">What it gives</h3>
            <div className={s.kindCards} role="radiogroup" aria-labelledby="dc-kind">
              {KINDS.map((k) => (
                <label key={k.value} className={s.choiceCard}>
                  <input type="radio" name="kind" value={k.value} checked={form.kind === k.value} onChange={() => set('kind', k.value)} />
                  <strong>{k.label}</strong><small>{k.line}</small>
                </label>
              ))}
            </div>
            {form.kind !== 'free_shipping' && (
              <label>{form.kind === 'percent' ? 'Percent off' : `Amount off (${currency || 'USD'})`}
                <input required type="number" min={form.kind === 'percent' ? 1 : 0.01} max={form.kind === 'percent' ? 100 : undefined} step="0.01" value={form.value} onChange={(e) => set('value', e.target.value)} style={{ maxWidth: 200 }} />
              </label>
            )}
          </section>

          <section className={s.editorSection} aria-labelledby="dc-applies">
            <h3 id="dc-applies">Applies to</h3>
            <Segmented label="Applies to" value={form.applies_to} onChange={(v) => set('applies_to', v)}
              options={[{ value: 'all', label: 'Whole order' }, { value: 'products', label: 'Chosen products' }]} />
            {form.applies_to === 'products' && (
              <div className="stack" style={{ gap: 8 }}>
                <input type="search" placeholder="Find a product" value={find} onChange={(e) => setFind(e.target.value)} aria-label="Find a product" />
                <div style={{ maxHeight: 200, overflow: 'auto', display: 'grid', gap: 4 }}>
                  {listed.map((p) => (
                    <label key={p.item_id} className={s.inlineCheck}>
                      <input type="checkbox" checked={form.item_ids.includes(p.item_id)}
                        onChange={(e) => set('item_ids', e.target.checked ? [...form.item_ids, p.item_id] : form.item_ids.filter((id) => id !== p.item_id))} />
                      {p.name}{p.variant_count > 0 ? <span className="muted small"> (all {p.variant_count} variants)</span> : ''}
                    </label>
                  ))}
                  {listed.length === 0 && <p className="muted small">No products match.</p>}
                </div>
                <span className="muted small">{form.item_ids.length} chosen</span>
              </div>
            )}
            <label>Minimum order ({currency || 'USD'})<input type="number" min="0" step="0.01" value={form.min_subtotal} onChange={(e) => set('min_subtotal', e.target.value)} placeholder="None" style={{ maxWidth: 200 }} />
              <span className="muted small">Before the discount and tax</span>
            </label>
          </section>

          <section className={s.editorSection} aria-labelledby="dc-limits">
            <h3 id="dc-limits">Limits and dates</h3>
            <div className="form-grid">
              <label>Total uses<input type="number" min="1" step="1" value={form.usage_limit} onChange={(e) => set('usage_limit', e.target.value)} placeholder="No limit" /></label>
              <label>Uses per shopper<input type="number" min="1" step="1" value={form.per_customer_limit} onChange={(e) => set('per_customer_limit', e.target.value)} placeholder="No limit" />
                <span className="muted small">Counted by email address</span>
              </label>
              <label>Starts<input type="datetime-local" value={form.starts_at} onChange={(e) => set('starts_at', e.target.value)} /><span className="muted small">Empty starts now</span></label>
              <label>Ends<input type="datetime-local" value={form.ends_at} onChange={(e) => set('ends_at', e.target.value)} /><span className="muted small">Empty never ends</span></label>
              <label style={{ gridColumn: '1 / -1' }}>Note<input maxLength={200} value={form.note} onChange={(e) => set('note', e.target.value)} placeholder="Only you see this, e.g. Instagram launch" /></label>
            </div>
          </section>
          <ErrorNotice message={error} />
        </form>

        <aside className={s.summaryCard} aria-label="Summary" aria-live="polite">
          <h3>Summary</h3>
          <span className={s.codeChip}>{form.code || 'NO CODE YET'}</span>
          <strong>{offer}</strong>
          <ul>{lines.map((l) => <li key={l}>{l}</li>)}</ul>
          {warn && <p className="small" style={{ margin: 0, color: 'var(--warn)' }}>{warn}</p>}
          <p className="muted small" style={{ margin: 0 }}>One code per order. It works in your online shop checkout.</p>
        </aside>
      </div>
    </Drawer>
  );
}
