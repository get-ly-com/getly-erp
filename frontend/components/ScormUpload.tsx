import { FormEvent, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { currentTenantId } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';

// Upload a SCORM 1.2 package (the .zip exported from Articulate, iSpring, Captivate and the like).
// The zip goes to the company's private folder, then the server unzips it and creates the course.
export default function ScormUpload({ onClose, onDone }: { onClose: () => void; onDone: (course: { course_id: string; title: string }) => void }) {
  const [file, setFile] = useState<File | null>(null);
  const [title, setTitle] = useState('');
  const [step, setStep] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!file) { setError('Choose the course’s .zip file'); return; }
    if (file.size > 500 * 1024 * 1024) { setError('Packages can be up to 500 MB'); return; }
    return run(async () => {
      setError('');
      try {
        const tenant = await currentTenantId();
        setStep('Uploading the package…');
        const path = `${tenant}/uploads/${Date.now()}-${file.name.replace(/[^A-Za-z0-9._-]/g, '_').slice(-80)}`;
        const { error: upload } = await getSupabase().storage.from('scorm').upload(path, file, { contentType: 'application/zip' });
        if (upload) throw new Error(/row-level|policy|unauthor/i.test(upload.message) ? 'Only owners and admins can add courses' : upload.message);
        setStep('Unpacking the course…');
        const { data } = await getSupabase().auth.getSession();
        const response = await fetch('/api/scorm/import', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
          body: JSON.stringify({ tenant, path, title: title.trim() })
        });
        const json = await response.json().catch(() => null);
        if (!response.ok) throw new Error(json?.error || 'The package couldn’t be added. Please try again.');
        toast.success('Course added', { detail: `${json.title}: ${json.files} files. Assign it like any other course.` });
        onDone(json);
      } catch (err: any) { setError(err.message); }
      finally { setStep(''); }
    });
  };

  return (
    <Modal title="Upload a SCORM course" onClose={busy ? undefined : onClose}>
      <form className="stack" onSubmit={submit}>
        {error && <p className="error">{error}</p>}
        <p className="muted">Bring in a course made in Articulate, iSpring, Captivate or any other tool that exports SCORM 1.2. People&apos;s progress, scores and certificates are tracked like any other course, and it can go in learning paths.</p>
        <label htmlFor="scorm-file">Course package <span className="muted small">(.zip, up to 500 MB)</span></label>
        <input id="scorm-file" type="file" accept=".zip,application/zip,application/x-zip-compressed" disabled={busy} onChange={(e) => setFile(e.target.files?.[0] || null)} />
        <label htmlFor="scorm-title">Title <span className="muted small">(optional, taken from the package if blank)</span></label>
        <input id="scorm-title" maxLength={160} value={title} disabled={busy} onChange={(e) => setTitle(e.target.value)} />
        {step && <p className="muted small" role="status">{step}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy || !file}>Upload</button>
          <button type="button" disabled={busy} onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
