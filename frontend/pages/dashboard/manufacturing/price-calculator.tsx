import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import ManufacturingNav from '@/components/ManufacturingNav';
import { ItemSelect, text, useLookups } from '@/components/MfgKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, money } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/manufacturing.module.css';

export default function PriceCalculator() {
  return <AppShell><CalculatorApp /></AppShell>;
}

function CalculatorApp() {
  const canEdit = useAccount()?.canEdit;
  const lookups = useLookups();
  const [formulas, setFormulas] = useState<any[] | null>(null);
  const [editing, setEditing] = useState<any>(null);
  const [chosen, setChosen] = useState('');
  const [error, setError] = useState('');

  const load = async () => {
    try {
      const list = await rows('mfg', 'price_formulas', (q) => q.order('name'));
      setFormulas(list);
      setChosen((c) => c || list.find((f: any) => f.active)?.id || '');
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);
  const formula = (formulas || []).find((f) => f.id === chosen);

  return (
    <div className={`stack ${s.page}`}>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Price calculator</h1>
          <p className="muted">Price a print or packaging job by size, material, colours and quantity, then turn it into a quote in one click.</p>
        </div>
        {canEdit && <button type="button" onClick={() => setEditing({})}>New price formula</button>}
      </div>
      <ErrorNotice message={error} onRetry={() => load()} />
      {formulas === null ? <div className="card"><SkeletonTable rows={3} columns={3} /></div> : formulas.length === 0 ? (
        <div className="card"><EmptyState icon="manufacturing" title="No price formulas yet" line="Set your setup fee, price per square metre for each material, price per colour and quantity discounts once. Every quote after that takes seconds."
          action={canEdit ? { label: 'New price formula', onClick: () => setEditing({}) } : undefined} /></div>
      ) : (
        <>
          <div className={s.toolbar}>
            <label>Formula{' '}
              <select value={chosen} onChange={(e) => setChosen(e.target.value)}>
                {formulas.map((f) => <option key={f.id} value={f.id}>{f.name}{f.active ? '' : ' (paused)'}</option>)}
              </select>
            </label>
            {canEdit && formula && <button type="button" onClick={() => setEditing(formula)}>Edit formula</button>}
          </div>
          {formula && <Calculator key={formula.id} formula={formula} canEdit={!!canEdit} />}
        </>
      )}
      {editing && <FormulaForm formula={editing.id ? editing : undefined} lookups={lookups} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}

function Calculator({ formula, canEdit }: { formula: any; canEdit: boolean }) {
  const [input, setInput] = useState({ width: '', height: '', material: formula.materials?.[0]?.name || '', colours: '1', quantity: '1000' });
  const [result, setResult] = useState<any>(null);
  const [problem, setProblem] = useState('');
  const [contacts, setContacts] = useState<any[]>([]);
  const [contact, setContact] = useState('');
  const [made, setMade] = useState<any>(null);
  const { busy, run } = useSubmit();

  useEffect(() => { api.get('/api/crm/contacts').then((l) => setContacts(Array.isArray(l) ? l : l?.contacts || [])).catch(() => setContacts([])); }, []);
  useEffect(() => {
    if (!input.width || !input.height || !input.quantity) { setResult(null); return; }
    const timer = setTimeout(async () => {
      try {
        setResult(await rpc('mfg', 'calc_price', {
          p_formula: formula.id, p_width: Number(input.width), p_height: Number(input.height), p_material: input.material,
          p_colours: Number(input.colours || 0), p_quantity: Number(input.quantity)
        }));
        setProblem('');
      } catch (err: any) {
        setResult(null);
        setProblem(err.message);
      }
    }, 250);
    return () => clearTimeout(timer);
  }, [input, formula.id]);

  const quote = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        const q = await rpc<any>('mfg', 'price_to_quote', {
          p_formula: formula.id, p_width: Number(input.width), p_height: Number(input.height), p_material: input.material,
          p_colours: Number(input.colours || 0), p_quantity: Number(input.quantity), p_contact: contact, p_company: null, p_valid: null
        });
        setMade(q);
        toast.success(`Quote ${q.quote_number} drafted`, { detail: money(q.total) });
      } catch (err: any) {
        toast.error(err.message);
      }
    });
  };

  return (
    <div className="card stack">
      <div className="form-grid">
        <label>Width ({formula.size_unit})<input required inputMode="decimal" value={input.width} onChange={(e) => setInput({ ...input, width: e.target.value })} /></label>
        <label>Height ({formula.size_unit})<input required inputMode="decimal" value={input.height} onChange={(e) => setInput({ ...input, height: e.target.value })} /></label>
        <label>Material
          <select value={input.material} onChange={(e) => setInput({ ...input, material: e.target.value })}>
            {(formula.materials || []).map((m: any) => <option key={m.name} value={m.name}>{m.name}</option>)}
          </select>
        </label>
        <label>Colours<input type="number" min={0} max={formula.max_colours} value={input.colours} onChange={(e) => setInput({ ...input, colours: e.target.value })} /></label>
        <label>Quantity<input type="number" min={1} value={input.quantity} onChange={(e) => setInput({ ...input, quantity: e.target.value })} /></label>
      </div>
      <ErrorNotice message={problem} />
      {!result && !problem && <p className="muted" style={{ margin: 0 }}>Enter a width, height and quantity to see the price.</p>}
      {result && (() => {
        const next = (formula.qty_breaks || []).map((b: any) => ({ min: Number(b.min_qty), pct: Number(b.discount_pct) }))
          .filter((b: any) => b.min > Number(input.quantity) && b.pct > Number(result.discount_pct)).sort((a: any, b: any) => a.min - b.min)[0];
        return next ? (
          <div className={s.attention} role="note">
            <span className={s.attnHead}><span aria-hidden="true">!</span> Order {(next.min - Number(input.quantity)).toLocaleString()} more to reach {next.min.toLocaleString()} and get {next.pct}% off</span>
            <ul className={s.attnList}><li><button type="button" onClick={() => setInput({ ...input, quantity: String(next.min) })}>Price {next.min.toLocaleString()} instead</button></li></ul>
          </div>
        ) : null;
      })()}
      {result && (
        <div className={s.tiles} aria-live="polite">
          <div className={s.tile}><span className={s.tileLabel}>Total</span><span className={s.tileValue}>{money(result.total)}</span><span className={s.tileNote}>{result.min_charge_applied ? 'Minimum charge applies' : `${money(result.unit_price)} each`}</span></div>
          <div className={s.tile}><span className={s.tileLabel}>Per piece before discount</span><span className={s.tileValue}>{money(result.per_piece)}</span><span className={s.tileNote}>{Number(result.area).toFixed(4)} {result.area_unit} each</span></div>
          <div className={s.tile}><span className={s.tileLabel}>Quantity discount</span><span className={s.tileValue}>{Number(result.discount_pct)}%</span><span className={s.tileNote}>Setup {money(result.setup_fee)}</span></div>
        </div>
      )}
      {result && canEdit && (
        <form onSubmit={quote} className={s.toolbar}>
          <select required aria-label="Customer contact" value={contact} onChange={(e) => setContact(e.target.value)}>
            <option value="">Choose who the quote is for</option>
            {contacts.map((c) => <option key={c.id} value={c.id}>{c.name}{c.email ? ` · ${c.email}` : ''}</option>)}
          </select>
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Making quote…' : 'Make a quote'}</button>
          {made && <Link href={`/dashboard/crm/quote/${made.quote_id}`}>Open {made.quote_number}</Link>}
        </form>
      )}
    </div>
  );
}

function FormulaForm({ formula, lookups, onClose, onSaved }: { formula?: any; lookups: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    name: text(formula?.name), item_id: text(formula?.item_id), size_unit: formula?.size_unit || 'mm', setup_fee: text(formula?.setup_fee ?? '0'),
    colour_price: text(formula?.colour_price ?? '0'), max_colours: text(formula?.max_colours ?? '4'), min_charge: text(formula?.min_charge ?? '0'),
    active: formula ? formula.active : true
  });
  const [materials, setMaterials] = useState<any[]>((formula?.materials || [{ name: '', per_area: '' }]).map((m: any) => ({ name: text(m.name), per_area: text(m.per_area) })));
  const [breaks, setBreaks] = useState<any[]>((formula?.qty_breaks || []).map((b: any) => ({ min_qty: text(b.min_qty), discount_pct: text(b.discount_pct) })));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const area = form.size_unit === 'in' ? 'square foot' : 'square metre';
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        await rpc('mfg', 'save_price_formula', { p_id: formula?.id || null, p_data: { ...form, item_id: form.item_id || null, materials, qty_breaks: breaks } });
        toast.success('Price formula saved', { detail: form.name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={formula ? 'Edit price formula' : 'New price formula'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={120} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder="Stickers" /></label>
          <ItemSelect items={lookups.items} value={form.item_id} onChange={(id) => setForm({ ...form, item_id: id })} label="Product (optional)" blank="None" />
          <label>Sizes in
            <select value={form.size_unit} onChange={(e) => setForm({ ...form, size_unit: e.target.value })}>
              <option value="mm">Millimetres</option><option value="cm">Centimetres</option><option value="in">Inches</option>
            </select>
          </label>
          <label>Setup fee per job<input inputMode="decimal" value={form.setup_fee} onChange={(e) => setForm({ ...form, setup_fee: e.target.value })} /></label>
          <label>Price per colour, per piece<input inputMode="decimal" value={form.colour_price} onChange={(e) => setForm({ ...form, colour_price: e.target.value })} /></label>
          <label>Most colours<input type="number" min={0} max={12} value={form.max_colours} onChange={(e) => setForm({ ...form, max_colours: e.target.value })} /></label>
          <label>Minimum charge<input inputMode="decimal" value={form.min_charge} onChange={(e) => setForm({ ...form, min_charge: e.target.value })} /></label>
          {formula && <label><span><input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} /> In use</span></label>}
        </div>
        <h3>Materials, priced per {area}</h3>
        {materials.map((m, i) => (
          <div key={i} className="form-grid">
            <label>Material<input value={m.name} onChange={(e) => setMaterials(materials.map((x, j) => (j === i ? { ...x, name: e.target.value } : x)))} placeholder="Vinyl" /></label>
            <label>Price per {area}<input inputMode="decimal" value={m.per_area} onChange={(e) => setMaterials(materials.map((x, j) => (j === i ? { ...x, per_area: e.target.value } : x)))} /></label>
          </div>
        ))}
        <button type="button" onClick={() => setMaterials([...materials, { name: '', per_area: '' }])}>Add a material</button>
        <h3>Quantity discounts</h3>
        {breaks.map((b, i) => (
          <div key={i} className="form-grid">
            <label>From quantity<input type="number" min={1} value={b.min_qty} onChange={(e) => setBreaks(breaks.map((x, j) => (j === i ? { ...x, min_qty: e.target.value } : x)))} /></label>
            <label>Discount %<input inputMode="decimal" value={b.discount_pct} onChange={(e) => setBreaks(breaks.map((x, j) => (j === i ? { ...x, discount_pct: e.target.value } : x)))} /></label>
          </div>
        ))}
        <button type="button" onClick={() => setBreaks([...breaks, { min_qty: '', discount_pct: '' }])}>Add a price break</button>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy || undefined}>Save formula</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
