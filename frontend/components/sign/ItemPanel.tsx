import { type Align, FONT_SIZES, type ListKind, type PageFont, type PageText, type Person, type SignField, kindInfo } from '@/lib/signLayout';
import d from '@/styles/docs.module.css';
import s from '@/styles/sign.module.css';

// Settings for whatever is selected on the page

export function FieldPanel({ field, signers, onChange, onRemove }: { field: SignField; signers: Person[]; onChange: (f: SignField) => void; onRemove: () => void }) {
  return (
    <section className="card" aria-label="Selected field">
      <h2>{kindInfo(field.kind).label} on page {field.page}</h2>
      <label>Who fills it in
        <select value={field.signer || ''} onChange={(e) => onChange({ ...field, signer: e.target.value || null })}>
          <option value="">Choose a signer</option>
          {signers.map((p, n) => <option key={p.key} value={p.key}>{p.name.trim() || `Signer ${n + 1}`}</option>)}
        </select>
      </label>
      <label>Label<input maxLength={80} value={field.label} onChange={(e) => onChange({ ...field, label: e.target.value })} /></label>
      <label className={d.check}><input type="checkbox" checked={field.required} onChange={(e) => onChange({ ...field, required: e.target.checked })} /> Must be filled in</label>
      <button type="button" className="danger" onClick={onRemove}>Remove field</button>
    </section>
  );
}

export function TextPanel({ text, onChange, onRemove }: { text: PageText; onChange: (t: PageText) => void; onRemove: () => void }) {
  const toggle = (key: 'bold' | 'italic' | 'underline', label: string) => (
    <button type="button" className="small" aria-pressed={text[key]} onClick={() => onChange({ ...text, [key]: !text[key] })}>{label}</button>
  );
  return (
    <section className="card" aria-label="Selected text">
      <h2>Text on page {text.page}</h2>
      <label>Words<textarea rows={5} maxLength={5000} value={text.text} autoFocus onChange={(e) => onChange({ ...text, text: e.target.value })} /></label>
      <div className={s.tools} role="group" aria-label="Style">{toggle('bold', 'Bold')}{toggle('italic', 'Italic')}{toggle('underline', 'Underline')}</div>
      <div className="form-grid">
        <label>Font
          <select value={text.font} onChange={(e) => onChange({ ...text, font: e.target.value as PageFont })}>
            <option value="sans">Helvetica</option><option value="serif">Times</option><option value="mono">Courier</option>
          </select>
        </label>
        <label>Size<select value={text.size} onChange={(e) => onChange({ ...text, size: Number(e.target.value) })}>{FONT_SIZES.map((n) => <option key={n}>{n}</option>)}</select></label>
        <label>Line up
          <select value={text.align} onChange={(e) => onChange({ ...text, align: e.target.value as Align })}>
            <option value="left">Left</option><option value="center">Centre</option><option value="right">Right</option>
          </select>
        </label>
        <label>List
          <select value={text.list} onChange={(e) => onChange({ ...text, list: e.target.value as ListKind })}>
            <option value="none">No list</option><option value="bullet">Bullets</option><option value="number">Numbers</option>
          </select>
        </label>
      </div>
      <button type="button" className="danger" onClick={onRemove}>Remove text</button>
    </section>
  );
}
