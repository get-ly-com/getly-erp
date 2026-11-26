import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import Icon from '@/components/Icon';
import { toast } from '@/components/Toast';
import { today } from '@/lib/api';
import { MAX_RECEIPT, queueStaff, shrinkPhoto } from '@/lib/offlineStaff';
import s from '@/styles/mobile.module.css';

// Expense claim and leave request forms that work with no signal. Both keep the request on the
// phone first (lib/offlineStaff) and send it straight away when there is a connection, or later.
//
// Receipt photo: a normal file input with capture="environment", which opens the camera on Android
// and iPhone, inside the installed app too. (The native shell's camera helper, lib/native.ts, did not
// exist when this was built; the file input works inside the native web view as well.)

type Done = (queued: boolean) => void;

const fullName = (person: any) => (person ? `${person.first_name} ${person.last_name || ''}`.trim() : '');

export function MobileExpenseForm({ employee, categories, onClose, onDone }: {
  employee: any; categories: any[]; onClose: () => void; onDone: Done;
}) {
  const active = categories.filter((row) => row.is_active !== false);
  const [form, setForm] = useState({ expense_date: today(), category_id: active[0]?.id || '', description: '', amount: '' });
  const [photo, setPhoto] = useState<{ blob: Blob; type: string; ext: string } | null>(null);
  const [preview, setPreview] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const set = (field: string, value: string) => setForm((current) => ({ ...current, [field]: value }));

  useEffect(() => () => { if (preview) URL.revokeObjectURL(preview); }, [preview]);

  const choose = async (file: File | null | undefined) => {
    setError('');
    if (!file) return;
    if (file.size === 0) return setError('That file is empty.');
    try {
      const small = await shrinkPhoto(file);
      if (small.blob.size > MAX_RECEIPT) return setError('Receipts can be up to 5 MB.');
      setPhoto(small);
      setPreview(small.type.startsWith('image/') ? URL.createObjectURL(small.blob) : '');
    } catch (err: any) {
      setError(err.message);
    }
  };

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    if (busy) return;
    const amount = Number(form.amount);
    if (!Number.isFinite(amount) || amount <= 0) return setError('Enter an amount more than zero');
    if (!form.description.trim()) return setError('Say what it was for');
    if (!form.category_id) return setError('Choose a category');
    setBusy(true);
    setError('');
    try {
      const category = active.find((row) => row.id === form.category_id);
      const label = `Expense: ${form.description.trim().slice(0, 40)}${category ? ` (${category.name})` : ''}`;
      const sent = await queueStaff('expense', {
        employee_id: employee.id, expense_date: form.expense_date, category_id: form.category_id,
        description: form.description.trim().slice(0, 300), amount
      }, label, photo);
      if (sent.queued) toast.info('Expense saved on this phone', { detail: 'It sends with the receipt when you’re back online.' });
      else toast.success('Claim sent', { detail: 'Your manager will get a note to approve it.' });
      onDone(sent.queued);
      onClose();
    } catch (err: any) {
      setError(err.message);
    } finally {
      setBusy(false);
    }
  };

  return (
    <Modal title="New expense" onClose={onClose}>
      <form className={s.form} onSubmit={submit}>
        <div>
          <span className="small muted">Receipt</span>
          <div className={s.photoRow}>
            <label className={s.photoButton}>
              <Icon name="invoice" size={18} /> Take photo
              <input type="file" accept="image/*" capture="environment" aria-label="Take a photo of the receipt" onChange={(e) => choose(e.target.files?.[0])} />
            </label>
            <label className={s.photoButton}>
              Choose file
              <input type="file" accept="image/jpeg,image/png,image/webp,application/pdf" aria-label="Choose a receipt file" onChange={(e) => choose(e.target.files?.[0])} />
            </label>
          </div>
          {photo && (
            <div className={s.preview}>
              {preview ? <img src={preview} alt="Receipt to send" /> : <Icon name="invoice" size={28} />}
              <span className="small muted">{photo.type === 'application/pdf' ? 'PDF' : 'Photo'}, {Math.max(1, Math.round(photo.blob.size / 1024))} KB</span>
              <button type="button" className="ghost small" onClick={() => { setPhoto(null); setPreview(''); }}>Remove</button>
            </div>
          )}
        </div>
        <label>Amount<input inputMode="decimal" type="number" min="0.01" step="0.01" required value={form.amount} onChange={(e) => set('amount', e.target.value)} /></label>
        <label>What was it for<input required maxLength={300} value={form.description} onChange={(e) => set('description', e.target.value)} placeholder="Taxi to the client" /></label>
        <label>Category
          <select required value={form.category_id} onChange={(e) => set('category_id', e.target.value)}>
            {active.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
          </select>
        </label>
        <label>Date spent<input type="date" required max={today()} value={form.expense_date} onChange={(e) => set('expense_date', e.target.value)} /></label>
        {!active.length && <p className="error">No expense categories are kept on this phone yet. Open this screen once with signal.</p>}
        {error && <p className="error" role="alert">{error}</p>}
        <div className={s.formActions}>
          <button className="primary" disabled={busy || !active.length}>{busy ? 'Saving…' : 'Send claim'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
        <p className="muted small">Claiming for {fullName(employee) || 'yourself'}. With no signal it is kept on this phone and sent once, with the receipt, when you’re back online.</p>
      </form>
    </Modal>
  );
}

export function MobileLeaveForm({ employee, types, balances, onClose, onDone }: {
  employee: any; types: any[]; balances?: any[] | null; onClose: () => void; onDone: Done;
}) {
  const active = types.filter((row) => row.is_active !== false);
  const [form, setForm] = useState({ leave_type_id: active[0]?.id || '', start_date: '', end_date: '', half_day: false, reason: '' });
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const set = (field: string, value: any) => setForm((current) => ({ ...current, [field]: value }));
  const balance = balances?.find((row) => row.leave_type_id === form.leave_type_id);

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    if (busy) return;
    const end = form.half_day ? form.start_date : form.end_date || form.start_date;
    if (!form.start_date) return setError('Choose a start date');
    if (end < form.start_date) return setError('The end date is before the start date');
    setBusy(true);
    setError('');
    try {
      const type = active.find((row) => row.id === form.leave_type_id);
      const show = (iso: string) => new Date(`${iso}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
      const label = `${type?.name || 'Leave'}: ${show(form.start_date)}${end !== form.start_date ? ` to ${show(end)}` : form.half_day ? ', half day' : ''}`;
      const sent = await queueStaff('leave', {
        employee_id: employee.id, leave_type_id: form.leave_type_id, start_date: form.start_date, end_date: end,
        half_day: form.half_day, reason: form.reason.trim().slice(0, 1000)
      }, label);
      if (sent.queued) toast.info('Leave request saved on this phone', { detail: 'It sends when you’re back online.' });
      else toast.success('Leave requested', { detail: 'Your manager will get a note to decide it.' });
      onDone(sent.queued);
      onClose();
    } catch (err: any) {
      setError(err.message);
    } finally {
      setBusy(false);
    }
  };

  return (
    <Modal title="Request leave" onClose={onClose}>
      <form className={s.form} onSubmit={submit}>
        <label>Type
          <select required value={form.leave_type_id} onChange={(e) => set('leave_type_id', e.target.value)}>
            {active.map((row) => <option key={row.id} value={row.id}>{row.name}{row.paid === false ? ' (unpaid)' : ''}</option>)}
          </select>
        </label>
        <label>From<input type="date" required value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
        {!form.half_day && <label>To<input type="date" min={form.start_date} value={form.end_date} onChange={(e) => set('end_date', e.target.value)} /></label>}
        <label className="check" style={{ flexDirection: 'row', alignItems: 'center' }}>
          <input type="checkbox" checked={form.half_day} onChange={(e) => set('half_day', e.target.checked)} style={{ minHeight: 0 }} /> Half a day
        </label>
        <label>Reason (optional)<textarea rows={2} maxLength={1000} value={form.reason} onChange={(e) => set('reason', e.target.value)} /></label>
        {balance && (
          <p className="muted small">
            {balance.limited ? `${balance.left} of ${balance.allowance} days left this year` : `${balance.taken} days taken this year`}
            {Number(balance.pending) > 0 ? `, ${balance.pending} waiting for approval` : ''}. Last checked when you had signal.
          </p>
        )}
        {!active.length && <p className="error">No leave types are kept on this phone yet. Open this screen once with signal.</p>}
        {error && <p className="error" role="alert">{error}</p>}
        <div className={s.formActions}>
          <button className="primary" disabled={busy || !active.length}>{busy ? 'Saving…' : 'Send request'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
        <p className="muted small">Weekends and company holidays aren’t counted. With no signal it is kept on this phone and sent once when you’re back online.</p>
      </form>
    </Modal>
  );
}
