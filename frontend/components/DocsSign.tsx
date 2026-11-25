import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { DOC_COLUMNS, select } from '@/components/DocsUi';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';

// The e-sign forms: start or change a request, use a template, save one.
// Fields are placed from a few simple spots on a page, so no PDF drawing is needed.

export const SPOTS: Record<string, { label: string; x: number; y: number }> = {
  'bottom-left': { label: 'Bottom left', x: 0.08, y: 0.8 },
  'bottom-centre': { label: 'Bottom centre', x: 0.36, y: 0.8 },
  'bottom-right': { label: 'Bottom right', x: 0.62, y: 0.8 },
  'middle-left': { label: 'Middle left', x: 0.08, y: 0.45 },
  'middle-right': { label: 'Middle right', x: 0.62, y: 0.45 },
  'top-right': { label: 'Top right', x: 0.62, y: 0.08 }
};
const SIG = { w: 0.3, h: 0.06 };
const DATE = { w: 0.18, h: 0.035, gap: 0.075 };

type Signer = { name: string; email: string; phone: string; page: string; spot: string; date: boolean };
const blankSigner = (n: number): Signer => ({ name: '', email: '', phone: '', page: '1', spot: n % 2 ? 'bottom-right' : 'bottom-left', date: true });

const nearestSpot = (x: number, y: number) =>
  Object.entries(SPOTS).sort(([, a], [, b]) => Math.hypot(a.x - x, a.y - y) - Math.hypot(b.x - x, b.y - y))[0][0];

// Turns the simple choices into the fields the database stores
function buildFields(signers: Signer[], extra: any[]) {
  const fields: any[] = [];
  signers.forEach((s, n) => {
    const spot = SPOTS[s.spot] || SPOTS['bottom-right'];
    const page = Math.max(1, Math.min(500, Number(s.page) || 1));
    fields.push({ signer: n + 1, kind: 'signature', page, x: spot.x, y: spot.y, w: SIG.w, h: SIG.h, required: true, label: 'Signature' });
    if (s.date) fields.push({ signer: n + 1, kind: 'date', page, x: spot.x, y: Math.min(0.95, spot.y + DATE.gap), w: DATE.w, h: DATE.h, required: true, label: 'Date' });
  });
  return [...fields, ...extra.filter((f) => f.signer <= signers.length)];
}

function SignerRows({ signers, setSigners, ordered }: { signers: Signer[]; setSigners: (list: Signer[]) => void; ordered: boolean }) {
  const change = (n: number, key: keyof Signer, value: any) => setSigners(signers.map((s, i) => (i === n ? { ...s, [key]: value } : s)));
  const move = (n: number, by: number) => {
    const list = signers.slice();
    const [item] = list.splice(n, 1);
    list.splice(n + by, 0, item);
    setSigners(list);
  };
  return (
    <div className={d.signerEdit}>
      {signers.map((s, n) => (
        <fieldset key={n} className={d.signerBox}>
          <legend>{ordered ? `Signs ${n === 0 ? 'first' : n === 1 ? 'second' : n === 2 ? 'third' : `${n + 1}th`}` : `Signer ${n + 1}`}</legend>
          <div className="form-grid">
            <label>Name<input required maxLength={120} value={s.name} onChange={(e) => change(n, 'name', e.target.value)} placeholder="Jordan Lee" /></label>
            <label>Email<input type="email" maxLength={200} value={s.email} onChange={(e) => change(n, 'email', e.target.value)} placeholder="jordan@supplier.com" /></label>
            <label>Phone (optional)<input type="tel" maxLength={40} value={s.phone} onChange={(e) => change(n, 'phone', e.target.value)} /></label>
            <label>Signs on page<input type="number" min={1} max={500} required value={s.page} onChange={(e) => change(n, 'page', e.target.value)} /></label>
            <label>Where on the page
              <select value={s.spot} onChange={(e) => change(n, 'spot', e.target.value)}>
                {Object.entries(SPOTS).map(([key, spot]) => <option key={key} value={key}>{spot.label}</option>)}
              </select>
            </label>
            <label className={d.check} style={{ alignSelf: 'end' }}>
              <input type="checkbox" checked={s.date} onChange={(e) => change(n, 'date', e.target.checked)} /> Add the date under the signature
            </label>
          </div>
          <div className={d.inlineActions}>
            {n > 0 && <button type="button" aria-label={`Move signer ${n + 1} up`} onClick={() => move(n, -1)}>Move up</button>}
            {n < signers.length - 1 && <button type="button" aria-label={`Move signer ${n + 1} down`} onClick={() => move(n, 1)}>Move down</button>}
            {signers.length > 1 && <button type="button" className="danger" aria-label={`Remove signer ${n + 1}`} onClick={() => setSigners(signers.filter((_, i) => i !== n))}>Remove</button>}
          </div>
        </fieldset>
      ))}
      {signers.length < 10 && <button type="button" onClick={() => setSigners([...signers, blankSigner(signers.length)])}>Add another signer</button>}
    </div>
  );
}

// New request (no "request"), or changes to a draft (request is the sign_get result)
export function SignForm({ request, onClose, onSaved }: { request?: any; onClose: () => void; onSaved: (id: string) => void }) {
  const [pdfs, setPdfs] = useState<any[] | null>(null);
  const [documentId, setDocumentId] = useState(request?.document_id || '');
  const [title, setTitle] = useState(request?.title || '');
  const [message, setMessage] = useState(request?.message || '');
  const [sequential, setSequential] = useState<boolean>(request ? !!request.sequential : true);
  const [extra, setExtra] = useState<any[]>([]);
  const [signers, setSigners] = useState<Signer[]>(() => {
    if (!request?.signers?.length) return [blankSigner(0)];
    return request.signers.map((s: any) => {
      const sig = (request.fields || []).find((f: any) => f.signer === s.position && f.kind === 'signature');
      const date = (request.fields || []).some((f: any) => f.signer === s.position && f.kind === 'date');
      return { name: s.name, email: s.email || '', phone: s.phone || '', page: String(sig?.page || 1), spot: sig ? nearestSpot(Number(sig.x), Number(sig.y)) : 'bottom-right', date };
    });
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (request) {
      // Keep any fields other than the first signature and date of each signer
      const seen = new Set<string>();
      setExtra((request.fields || []).filter((f: any) => {
        const key = `${f.signer}-${f.kind}`;
        if ((f.kind === 'signature' || f.kind === 'date') && !seen.has(key)) {
          seen.add(key);
          return false;
        }
        return true;
      }).map((f: any) => ({ signer: f.signer, kind: f.kind, page: f.page, x: Number(f.x), y: Number(f.y), w: Number(f.w), h: Number(f.h), required: f.required, label: f.label })));
      return;
    }
    select('documents', DOC_COLUMNS, (q) => q.eq('mime_type', 'application/pdf').is('deleted_at', null).order('updated_at', { ascending: false }).limit(200))
      .then(setPdfs).catch(() => setPdfs([]));
  }, []);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const payload = {
          title: title.trim(), message, sequential,
          signers: signers.map((s) => ({ name: s.name.trim(), email: s.email.trim(), phone: s.phone.trim() })),
          fields: buildFields(signers, extra)
        };
        if (request) {
          await rpc('docs', 'sign_update', { p_request: request.id, p_data: payload });
          toast.success('Draft saved', { detail: payload.title || request.title });
          onSaved(request.id);
        } else {
          const id = await rpc<string>('docs', 'sign_create', { p_data: { ...payload, document_id: documentId } });
          toast.success('Signing request drafted', { detail: 'Check it over, then send it when ready.' });
          onSaved(id);
        }
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={request ? 'Edit draft' : 'New signing request'} onClose={onClose}>
      <form onSubmit={submit} className="stack">
        {!request && (
          pdfs && pdfs.length === 0 ? (
            <p className={d.notice}>Upload the contract as a PDF in Documents first. Only PDFs can be signed.</p>
          ) : (
            <label>Document to sign
              <select required value={documentId} onChange={(e) => { setDocumentId(e.target.value); if (!title) setTitle((pdfs || []).find((p) => p.id === e.target.value)?.name.replace(/\.pdf$/i, '') || ''); }}>
                <option value="">{pdfs ? 'Choose a PDF' : 'Loading PDFs…'}</option>
                {(pdfs || []).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select>
            </label>
          )
        )}
        <label>Title<input maxLength={200} value={title} onChange={(e) => setTitle(e.target.value)} placeholder="Supply agreement 2027" required={!!request} /></label>
        <label>Message to signers (optional)<textarea rows={2} maxLength={2000} value={message} onChange={(e) => setMessage(e.target.value)} placeholder="Please sign by Friday. Call me with any questions." /></label>
        <label className={d.check}><input type="checkbox" checked={sequential} onChange={(e) => setSequential(e.target.checked)} /> Sign one after another, in this order</label>
        <SignerRows signers={signers} setSigners={setSigners} ordered={sequential} />
        {extra.length > 0 && <p className="muted">{extra.length} more field{extra.length === 1 ? '' : 's'} from the template are kept as they are.</p>}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy || (!request && !documentId)} aria-busy={busy} className="primary">{busy ? 'Saving…' : request ? 'Save draft' : 'Create draft'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// Start a request from a saved template
export function UseTemplate({ template, onClose, onSaved }: { template: any; onClose: () => void; onSaved: (id: string) => void }) {
  const roles: string[] = Array.isArray(template.roles) && template.roles.length ? template.roles : ['Signer 1'];
  const [title, setTitle] = useState(template.name);
  const [people, setPeople] = useState(roles.map(() => ({ name: '', email: '' })));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const id = await rpc<string>('docs', 'sign_create', { p_data: { template_id: template.id, title, signers: people.map((p) => ({ name: p.name.trim(), email: p.email.trim() })) } });
        toast.success('Signing request drafted', { detail: `From the ${template.name} template` });
        onSaved(id);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Use “${template.name}”`} onClose={onClose}>
      <form onSubmit={submit} className="stack">
        <label>Title<input required maxLength={200} value={title} onChange={(e) => setTitle(e.target.value)} /></label>
        {roles.map((role, n) => (
          <fieldset key={n} className={d.signerBox}>
            <legend>{role}</legend>
            <div className="form-grid">
              <label>Name<input required maxLength={120} value={people[n].name} onChange={(e) => setPeople(people.map((p, i) => (i === n ? { ...p, name: e.target.value } : p)))} /></label>
              <label>Email<input type="email" maxLength={200} value={people[n].email} onChange={(e) => setPeople(people.map((p, i) => (i === n ? { ...p, email: e.target.value } : p)))} /></label>
            </div>
          </fieldset>
        ))}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy} className="primary">{busy ? 'Saving…' : 'Create draft'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

export function SaveTemplate({ request, onClose, onSaved }: { request: any; onClose: () => void; onSaved: () => void }) {
  const [name, setName] = useState(request.title);
  const [roles, setRoles] = useState<string[]>(request.signers.map((s: any, n: number) => (n === 0 ? 'Customer' : n === 1 ? 'Our signer' : `Signer ${n + 1}`)));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('docs', 'sign_template_save', { p_request: request.id, p_data: { name, roles } });
        toast.success('Template saved', { detail: `${name} is ready to reuse` });
        onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Save as a template" onClose={onClose}>
      <form onSubmit={submit} className="stack">
        <p className="muted">Keeps the document, the signing order and where each person signs. Names are filled in each time.</p>
        <label>Template name<input required maxLength={120} value={name} onChange={(e) => setName(e.target.value)} /></label>
        {roles.map((role, n) => (
          <label key={n}>Role of signer {n + 1}<input maxLength={60} value={role} onChange={(e) => setRoles(roles.map((r, i) => (i === n ? e.target.value : r)))} /></label>
        ))}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy} className="primary">{busy ? 'Saving…' : 'Save template'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
