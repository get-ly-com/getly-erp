import Link from 'next/link';
import { FormEvent, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { ItemSelect, Lookups, minutes, text } from '@/components/MfgKit';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/manufacturing.module.css';

type Line = { item_id: string; quantity: string; scrap_pct: string };
type Step = { name: string; work_centre_id: string; minutes_per_unit: string; setup_minutes: string };

const blankLine = (): Line => ({ item_id: '', quantity: '1', scrap_pct: '0' });
const blankStep = (centre = ''): Step => ({ name: '', work_centre_id: centre, minutes_per_unit: '1', setup_minutes: '0' });

// Plain numbers for the database: "1.5000" becomes "1.5"
const clean = (value: unknown) => {
  const n = Number(value);
  return Number.isFinite(n) ? String(n) : text(value);
};

export type BomMode = 'new' | 'edit' | 'version' | 'eco';

// One form for a new bill of materials, a change to one, a new version, or a proposed change (ECO).
// "source" holds the starting point: { item_id, kind, output_qty, note, lines, operations } and for ECOs { id, bom_id, title, reason }.
export function BomForm({ mode, lookups, source, onClose, onSaved }: {
  mode: BomMode;
  lookups: Lookups;
  source?: any;
  onClose: () => void;
  onSaved: (id: string) => void;
}) {
  const [itemId, setItemId] = useState(text(source?.item_id));
  const [kind, setKind] = useState<string>(source?.kind || 'normal');
  const [output, setOutput] = useState(text(source?.output_qty ?? 1));
  const [note, setNote] = useState(mode === 'eco' ? '' : text(source?.note));
  const [title, setTitle] = useState(text(source?.title));
  const [reason, setReason] = useState(text(source?.reason));
  const [activate, setActivate] = useState(true);
  const [lines, setLines] = useState<Line[]>(source?.lines?.length
    ? source.lines.map((l: any) => ({ item_id: l.item_id, quantity: clean(l.quantity), scrap_pct: clean(l.scrap_pct ?? 0) }))
    : [blankLine()]);
  const [steps, setSteps] = useState<Step[]>((source?.operations || []).map((o: any) => ({
    name: text(o.name), work_centre_id: text(o.work_centre_id), minutes_per_unit: clean(o.minutes_per_unit ?? 0), setup_minutes: clean(o.setup_minutes ?? 0)
  })));
  const [error, setError] = useState('');

  const setLine = (n: number, key: keyof Line, value: string) => setLines((all) => all.map((l, i) => (i === n ? { ...l, [key]: value } : l)));
  const setStep = (n: number, key: keyof Step, value: string) => setSteps((all) => all.map((st, i) => (i === n ? { ...st, [key]: value } : st)));
  const activeCentres = lookups.centres.filter((c) => c.active);

  // A live cost estimate from today's stock costs and the work centres' hourly rates
  const out = Math.max(1, Number(output) || 1);
  const material = lines.reduce((sum, l) => sum + (Number(l.quantity) || 0) * (1 + (Number(l.scrap_pct) || 0) / 100) * Number(lookups.item(l.item_id)?.avg_cost || 0), 0);
  const stepMinutes = steps.map((st) => {
    const centre = lookups.centres.find((c) => c.id === st.work_centre_id);
    const mins = (Number(st.minutes_per_unit) || 0) * out * 100 / Number(centre?.efficiency || 100) + (Number(st.setup_minutes) || 0);
    return { mins, cost: (mins / 60) * Number(centre?.hourly_cost || 0) };
  });
  const labour = kind === 'kit' ? 0 : stepMinutes.reduce((sum, st) => sum + st.cost, 0);
  const totalMinutes = kind === 'kit' ? 0 : stepMinutes.reduce((sum, st) => sum + st.mins, 0);

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const data = {
          kind,
          output_qty: output,
          note: note || null,
          lines: lines.filter((l) => l.item_id).map((l) => ({ item_id: l.item_id, quantity: clean(l.quantity), scrap_pct: clean(l.scrap_pct || 0) })),
          operations: kind === 'kit' ? [] : steps.map((st) => ({
            name: st.name, work_centre_id: st.work_centre_id, minutes_per_unit: clean(st.minutes_per_unit || 0), setup_minutes: clean(st.setup_minutes || 0)
          }))
        };
        let id: string;
        if (mode === 'eco') {
          id = await rpc<string>('mfg', 'save_eco', {
            p_id: source?.id || null,
            p_data: { bom_id: source?.bom_id, title, reason: reason || null, output_qty: output, lines: data.lines, operations: data.operations }
          });
          toast.success(source?.id ? 'Change saved' : 'Change proposed', { detail: 'An owner or admin can approve it under Changes' });
        } else if (mode === 'edit') {
          id = await rpc<string>('mfg', 'save_bom', { p_bom: source.id, p_data: data });
          toast.success('Bill of materials saved', { detail: `${lookups.itemName(itemId)} v${source.version}` });
        } else {
          id = await rpc<string>('mfg', 'save_bom', { p_bom: null, p_data: { ...data, item_id: itemId, active: activate } });
          toast.success(mode === 'version' ? 'New version saved' : 'Bill of materials created', { detail: lookups.itemName(itemId) });
        }
        await onSaved(id);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const titles: Record<BomMode, string> = {
    new: 'New bill of materials',
    edit: 'Edit bill of materials',
    version: 'New version',
    eco: source?.id ? 'Edit proposed change' : 'Propose a change'
  };
  const used = lines.map((l) => l.item_id).filter(Boolean);

  return (
    <Modal title={titles[mode]} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          {mode === 'eco' && (
            <>
              <label style={{ gridColumn: '1 / -1' }}>What changes<input required maxLength={200} placeholder="e.g. Use thicker boxes" value={title} onChange={(e) => setTitle(e.target.value)} /></label>
              <label style={{ gridColumn: '1 / -1' }}>Why<textarea rows={2} maxLength={4000} value={reason} onChange={(e) => setReason(e.target.value)} /></label>
            </>
          )}
          {mode === 'new' ? (
            <div style={{ gridColumn: '1 / -1' }}>
              <ItemSelect items={lookups.items} value={itemId} onChange={setItemId} required label="Product it makes" blank="Choose a stock item" />
              {lookups.ready && lookups.items.length === 0 && <p className="muted">Add the product to <Link href="/dashboard/inventory">Inventory</Link> first.</p>}
            </div>
          ) : (
            <p style={{ gridColumn: '1 / -1', margin: 0 }}><strong>{lookups.itemName(itemId)}</strong>{mode === 'edit' && source?.version ? ` · version ${source.version}` : ''}</p>
          )}
          {mode !== 'eco' && (
            <label>Type
              <select value={kind} onChange={(e) => setKind(e.target.value)}>
                <option value="normal">Made on the floor</option>
                <option value="kit">Kit (sold as its parts)</option>
              </select>
            </label>
          )}
          <label>One batch makes<input type="number" required min="1" max="1000000" step="1" inputMode="numeric" value={output} onChange={(e) => setOutput(e.target.value)} /></label>
          {mode !== 'eco' && <label>Note<input maxLength={1000} value={note} onChange={(e) => setNote(e.target.value)} /></label>}

          <fieldset className={s.fieldset}>
            <legend>Components for one batch</legend>
            <div className={s.lines}>
              {lines.map((line, n) => (
                <div key={n} className={`${s.line} ${s.lineBom}`}>
                  <ItemSelect items={lookups.items.filter((row) => row.id !== itemId)} exclude={used} value={line.item_id} label={`Component ${n + 1}`}
                    onChange={(id) => setLine(n, 'item_id', id)} required />
                  <label>Quantity<input type="number" required min="0.0001" step="0.0001" inputMode="decimal" value={line.quantity} onChange={(e) => setLine(n, 'quantity', e.target.value)} /></label>
                  <label>Scrap %<input type="number" min="0" max="90" step="0.01" inputMode="decimal" value={line.scrap_pct} onChange={(e) => setLine(n, 'scrap_pct', e.target.value)} /></label>
                  <button type="button" className={s.iconButton} aria-label={`Remove component ${n + 1}`} disabled={lines.length === 1}
                    onClick={() => setLines((all) => all.filter((_, i) => i !== n))}><Icon name="x" size={16} /></button>
                  {line.item_id && <p className={s.lineHint}>{lookups.item(line.item_id)?.quantity ?? 0} {lookups.item(line.item_id)?.unit || ''} in stock · {money(lookups.item(line.item_id)?.avg_cost)} each</p>}
                </div>
              ))}
              <button type="button" className={s.addLine} onClick={() => setLines((all) => [...all, blankLine()])}><Icon name="plus" size={14} /> Add component</button>
            </div>
          </fieldset>

          {kind !== 'kit' && (
            <fieldset className={s.fieldset}>
              <legend>Work steps</legend>
              {activeCentres.length === 0 ? (
                <p className="muted" style={{ margin: 0 }}>Steps happen at a work centre. <Link href="/dashboard/manufacturing/work-centres">Add a work centre</Link> to plan time and labour cost, or save without steps.</p>
              ) : (
                <div className={s.lines}>
                  {steps.map((st, n) => (
                    <div key={n} className={`${s.line} ${s.lineStep}`}>
                      <label>Step {n + 1}<input required maxLength={120} placeholder="e.g. Assemble" value={st.name} onChange={(e) => setStep(n, 'name', e.target.value)} /></label>
                      <label>Where
                        <select required value={st.work_centre_id} onChange={(e) => setStep(n, 'work_centre_id', e.target.value)}>
                          <option value="">Choose</option>
                          {activeCentres.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                        </select>
                      </label>
                      <label>Min each<input type="number" min="0" step="0.01" inputMode="decimal" value={st.minutes_per_unit} onChange={(e) => setStep(n, 'minutes_per_unit', e.target.value)} /></label>
                      <label>Setup min<input type="number" min="0" step="0.01" inputMode="decimal" value={st.setup_minutes} onChange={(e) => setStep(n, 'setup_minutes', e.target.value)} /></label>
                      <button type="button" className={s.iconButton} aria-label={`Remove step ${n + 1}`} onClick={() => setSteps((all) => all.filter((_, i) => i !== n))}><Icon name="x" size={16} /></button>
                    </div>
                  ))}
                  <button type="button" className={s.addLine} onClick={() => setSteps((all) => [...all, blankStep(activeCentres[0]?.id)])}><Icon name="plus" size={14} /> Add step</button>
                </div>
              )}
            </fieldset>
          )}

          <div className={s.estimate} aria-live="polite">
            <span>Parts <strong>{money(material)}</strong></span>
            {kind !== 'kit' && <span>Labour <strong>{money(labour)}</strong>{totalMinutes ? ` (${minutes(totalMinutes)})` : ''}</span>}
            <span>Each <strong>{money((material + labour) / out)}</strong></span>
          </div>

          {mode === 'version' && (
            <label className={s.check} style={{ gridColumn: '1 / -1' }}>
              <input type="checkbox" checked={activate} onChange={(e) => setActivate(e.target.checked)} /> Use this version for new orders from now on
            </label>
          )}
        </div>
        {mode === 'eco' && <p className="muted">Nothing changes until an owner or admin approves and applies it. Applying saves a new version and moves draft orders to it.</p>}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{mode === 'eco' ? (source?.id ? 'Save change' : 'Propose change') : mode === 'new' ? 'Create' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
