import Link from 'next/link';
import st from '@/styles/school.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import SchoolNav, { className } from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money, queryId } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function SchoolClass() {
  return <AppShell><ClassApp /></AppShell>;
}

type Student = { contact_id: string; name: string; email: string | null; phone: string | null; roll_no: string | null; customer_id: string | null; customer: string | null;
  has_allergy?: boolean; allergy?: string | null };
type Klass = { id: string; name: string; section: string | null; year_label: string | null; teacher: string | null; is_active: boolean; can_admin: boolean; students: Student[] };

function ClassApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const [klass, setKlass] = useState<Klass | null>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [form, setForm] = useState({ name: '', email: '', phone: '', roll_no: '' });
  const [feeFor, setFeeFor] = useState<Student | null>(null);
  const [customers, setCustomers] = useState<{ id: string; name: string }[]>([]);
  const [customer, setCustomer] = useState('');
  const [fees, setFees] = useState<Record<string, any>>({});
  const { busy, run } = useSubmit();

  const load = async () => {
    if (!id) return;
    try {
      const data = await rpc<Klass>('learning', 'school_class', { p_class: id });
      setKlass(data);
      setError('');
      if (data.can_admin) {
        const linked = data.students.filter((s) => s.customer_id);
        const rows = await Promise.all(linked.map((s) => rpc('learning', 'school_student_fees', { p_contact: s.contact_id }).catch(() => null)));
        setFees(Object.fromEntries(linked.map((s, i) => [s.contact_id, rows[i]])));
      }
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, [id]);

  const enrol = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('learning', 'school_enrol', { p_class: id, p_data: form });
        toast.success('Student added', { detail: `${form.name} is now in ${className(klass!)}.` });
        setForm({ name: '', email: '', phone: '', roll_no: '' });
        setAdding(false);
        await load();
      } catch (err: any) {
        toast.error('Could not add the student', { detail: err.message });
      }
    });
  };

  const remove = (s: Student) => run(async () => {
    if (!(await confirmDialog(`Take ${s.name} out of ${className(klass!)}? Their attendance and marks are kept.`))) return;
    try {
      await rpc('learning', 'school_unenrol', { p_class: id, p_contact: s.contact_id });
      toast.success('Student taken out of the class', { detail: s.name });
      await load();
    } catch (err: any) {
      toast.error('Could not change the class', { detail: err.message });
    }
  });

  const openFees = async (s: Student) => {
    setFeeFor(s);
    setCustomer(s.customer_id || '');
    if (!customers.length) {
      try { setCustomers(await rpc('learning', 'school_customers')); } catch (err: any) { toast.error('Could not load customers', { detail: err.message }); }
    }
  };

  const saveFees = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('learning', 'school_set_fee_account', { p_contact: feeFor!.contact_id, p_customer: customer || null });
        toast.success('Fee account saved', { detail: `${feeFor!.name}'s fees now show on the parent link.` });
        setFeeFor(null);
        await load();
      } catch (err: any) {
        toast.error('Could not save the fee account', { detail: err.message });
      }
    });
  };

  return (
    <div className="stack">
      <SchoolNav />
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!klass ? (error ? null : <SkeletonTable rows={6} columns={4} />) : (
        <>
          <div className="page-head">
            <div>
              <p className="muted small"><Link href="/dashboard/school">Classes</Link></p>
              <h1>{className(klass)}</h1>
              <p className="muted">{[klass.year_label, klass.teacher && `Class teacher ${klass.teacher}`, `${klass.students.length} students`].filter(Boolean).join(' · ')}</p>
            </div>
            <div className="actions">
              <Link className="button" href={`/dashboard/school/attendance?class=${klass.id}`}>Take register</Link>
              <Link className="button" href={`/dashboard/school/homework?class=${klass.id}`}>Homework and grades</Link>
              {klass.can_admin && <button className="primary" onClick={() => setAdding(true)}>Add student</button>}
            </div>
          </div>

          {klass.students.length === 0 ? (
            <div className="card"><EmptyState icon="contact" title="No students yet" line="Add the students in this class. Each one becomes a contact you can bill and message."
              action={klass.can_admin ? { label: 'Add student', onClick: () => setAdding(true) } : undefined} /></div>
          ) : (
            <>
            {klass.can_admin && (() => {
              const owing = klass.students.filter((s) => Number(fees[s.contact_id]?.balance || 0) > 0);
              const unlinked = klass.students.filter((s) => !s.customer);
              const parts = [owing.length > 0 && `${owing.length} ${owing.length === 1 ? 'student owes' : 'students owe'} fees`, unlinked.length > 0 && `${unlinked.length} ${unlinked.length === 1 ? 'has' : 'have'} no fee account linked`].filter(Boolean);
              return parts.length > 0 && <p className="notice" role="status"><strong>Needs attention:</strong> {parts.join('; ')}.</p>;
            })()}
            <div className="card table-wrap">
              <table>
                <thead><tr><th className={st.wide}>Roll</th><th>Student</th><th className={st.wide}>Contact</th>{klass.can_admin && <><th>Fees paid by</th><th>Balance</th><th><span className="sr-only">Actions</span></th></>}</tr></thead>
                <tbody>
                  {klass.students.map((s) => (
                    <tr key={s.contact_id}>
                      <td className={st.wide}>{s.roll_no || '—'}</td>
                      <td><Link href={`/dashboard/crm/contact/${s.contact_id}`}><strong>{s.name}</strong></Link>
                        {s.has_allergy && <div><span className="badge overdue" title={s.allergy || undefined}>{s.allergy ? `Allergy: ${s.allergy}` : 'Has allergy: see nurse'}</span></div>}</td>
                      <td className={`muted small ${st.wide}`}>{[s.email, s.phone].filter(Boolean).join(' · ') || '—'}</td>
                      {klass.can_admin && (
                        <>
                          <td><button className="ghost" aria-label={`Fee account for ${s.name}: ${s.customer || 'not linked'}`} onClick={() => openFees(s)}>{s.customer || 'Link a fee account'}</button></td>
                          <td className="num">{fees[s.contact_id] ? (Number(fees[s.contact_id].balance) > 0 ? <span className="badge overdue">{money(fees[s.contact_id].balance, fees[s.contact_id].currency || undefined)} owed</span> : money(fees[s.contact_id].balance, fees[s.contact_id].currency || undefined)) : '—'}</td>
                          <td><button className="ghost" aria-label={`Take ${s.name} out of the class`} disabled={busy} onClick={() => remove(s)}>Take out</button></td>
                        </>
                      )}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            </>
          )}
        </>
      )}

      {adding && (
        <Modal title="Add student" onClose={() => setAdding(false)}>
          <form className="stack" onSubmit={enrol}>
            <label>Name<input required autoFocus value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <div className="form-grid">
              <label>Roll number<input value={form.roll_no} onChange={(e) => setForm({ ...form, roll_no: e.target.value })} /></label>
              <label>Email<input type="email" value={form.email} onChange={(e) => setForm({ ...form, email: e.target.value })} /></label>
              <label>Phone<input value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} /></label>
            </div>
            <div className="actions"><button type="button" onClick={() => setAdding(false)}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Adding…' : 'Add student'}</button></div>
          </form>
        </Modal>
      )}

      {feeFor && (
        <Modal title={`Fees for ${feeFor.name}`} onClose={() => setFeeFor(null)}>
          <form className="stack" onSubmit={saveFees}>
            <p className="muted">Pick the customer who is billed for this student. Their open invoices and subscriptions make up the fee balance parents see.</p>
            <label>Billed to
              <select value={customer} onChange={(e) => setCustomer(e.target.value)}>
                <option value="">Nobody yet</option>
                {customers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
              </select>
            </label>
            <p className="muted small">Set up the fee plan in <Link href="/dashboard/subscriptions/list">Subscriptions</Link>.</p>
            <div className="actions"><button type="button" onClick={() => setFeeFor(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
