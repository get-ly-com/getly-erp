import { FormEvent, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';

// Signing templates: use one, save one. New requests are prepared at /dashboard/docs/sign-builder.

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
        const id = await rpc<string>('docs', 'sign_start', { p_data: { template_id: template.id, title, signers: people.map((p) => ({ name: p.name.trim(), email: p.email.trim() })) } });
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
