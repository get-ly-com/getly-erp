import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import SchoolNav from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import st from '@/styles/school.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// School library: the catalogue, books out on loan, returns and overdue reminders to parents.
export default function Library() {
  return <AppShell><LibraryApp /></AppShell>;
}

type Book = { id: string; title: string; author: string | null; isbn: string | null; category: string | null; shelf: string | null; copies: number; notes: string | null;
  on_loan: number; available: number; loans_ever: number };
type Loan = { id: string; book_id: string; title: string; author: string | null; contact_id: string | null; user_id: string | null; kind: 'student' | 'staff'; borrower: string | null;
  class: string | null; issued_on: string; due_on: string; days_overdue: number; renewals: number; can_renew: boolean; reminded_at: string | null; reminders: number };
type Returned = { id: string; title: string; borrower: string | null; issued_on: string; due_on: string; returned_on: string; lost: boolean; late: boolean };
type Settings = { loan_days: number; max_loans: number; max_renewals: number };
type Data = { can_admin: boolean; today: string; settings: Settings; counts: { titles: number; copies: number; on_loan: number; overdue: number };
  books: Book[]; loans: Loan[]; returned: Returned[]; students: { contact_id: string; name: string; class: string; roll_no: string | null; on_loan: number }[];
  staff: { user_id: string; name: string }[]; categories: string[] };
type BookForm = { id?: string; title: string; author: string; isbn: string; category: string; shelf: string; copies: string; notes: string };
type IssueForm = { book_id: string; who: 'student' | 'staff'; contact_id: string; user_id: string; due_on: string };

const addDays = (iso: string, n: number) => { const d = new Date(`${iso}T00:00:00`); d.setDate(d.getDate() + n);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; };
const blankBook: BookForm = { title: '', author: '', isbn: '', category: '', shelf: '', copies: '1', notes: '' };

function LibraryApp() {
  const [q, setQ] = useState('');
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState<'loans' | 'books' | 'returned'>('loans');
  const [book, setBook] = useState<BookForm | null>(null);
  const [issue, setIssue] = useState<IssueForm | null>(null);
  const [settings, setSettings] = useState<Settings | null>(null);
  const [overdueOnly, setOverdueOnly] = useState(false);
  const { busy, run } = useSubmit();

  const load = (search = q) => rpc<Data>('learning', 'school_library', { p_search: search || null })
    .then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { const t = setTimeout(() => load(q), 250); return () => clearTimeout(t); }, [q]);

  const act = (task: () => Promise<any>, done: (r: any) => string, fail: string, after?: () => void) => run(async () => {
    try { const r = await task(); toast.success(done(r)); after?.(); await load(); } catch (err: any) { toast.error(fail, { detail: err.message }); }
  });

  const saveBook = (event: FormEvent) => {
    event.preventDefault();
    if (!book) return;
    act(() => rpc('learning', 'school_library_book_save', { p_data: { ...book, copies: Number(book.copies) } }), () => (book.id ? 'Book saved' : 'Book added'), 'Could not save the book', () => setBook(null));
  };
  const deleteBook = async () => book?.id && ((await confirmDialog(`Delete "${book.title}" and its loan history? This cannot be undone.`)))
    && act(() => rpc('learning', 'school_library_book_delete', { p_id: book.id }), () => 'Book deleted', 'Could not delete', () => setBook(null));

  const saveIssue = (event: FormEvent) => {
    event.preventDefault();
    if (!issue) return;
    const p_data = { book_id: issue.book_id, due_on: issue.due_on || null, ...(issue.who === 'student' ? { contact_id: issue.contact_id } : { user_id: issue.user_id }) };
    act(() => rpc<{ due_on: string }>('learning', 'school_library_issue', { p_data }), (r) => `Issued, due back ${formatDate(r.due_on)}`, 'Could not issue the book', () => setIssue(null));
  };
  const giveBack = async (l: Loan, lost = false) => {
    if (lost && !(await confirmDialog(`Mark "${l.title}" as lost? One copy comes off the catalogue.`))) return;
    act(() => rpc<{ late_days: number }>('learning', 'school_library_return', { p_loan: l.id, p_lost: lost }),
      (r) => (lost ? 'Marked as lost' : r.late_days > 0 ? `Returned, ${r.late_days} days late` : 'Returned'), 'Could not return the book');
  };
  const renew = (l: Loan) => act(() => rpc<{ due_on: string }>('learning', 'school_library_renew', { p_loan: l.id }), (r) => `Renewed, now due ${formatDate(r.due_on)}`, 'Could not renew');
  const removeLoan = async (l: Loan) => (await confirmDialog(`Delete this loan of "${l.title}" to ${l.borrower}? Use this only for a loan entered by mistake.`))
    && act(() => rpc('learning', 'school_library_loan_delete', { p_loan: l.id }), () => 'Loan deleted', 'Could not delete');
  const remind = async () => (await confirmDialog('Send overdue reminders to the parents of students with books past due? Students reminded in the last 3 days are skipped.'))
    && act(() => rpc<{ students: number; emails: number; texts: number; nobody_to_send_to: number }>('learning', 'school_library_remind'),
      (r) => (r.students === 0 ? 'Nobody to remind right now'
        : `${r.emails} emails and ${r.texts} texts sent${r.nobody_to_send_to ? `; ${r.nobody_to_send_to} students have no parent contact on file` : ''}`), 'Could not send reminders');
  const saveSettings = (event: FormEvent) => {
    event.preventDefault();
    if (!settings) return;
    act(() => rpc('learning', 'school_library_settings_save', { p_data: settings }), () => 'Library settings saved', 'Could not save settings', () => setSettings(null));
  };

  const loans = (data?.loans || []).filter((l) => !overdueOnly || l.days_overdue > 0);
  const startIssue = (bookId = '') => data && setIssue({ book_id: bookId, who: 'student', contact_id: '', user_id: '', due_on: addDays(data.today, data.settings.loan_days) });
  const free = (data?.books || []).filter((b) => b.available > 0);

  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div>
          <h1>Library</h1>
          <p className="muted">Keep the catalogue, issue books to students and staff, take them back and remind parents when books are overdue.</p>
        </div>
        <div className="actions">
          <button className="primary" disabled={!data?.books.length} onClick={() => startIssue()}>Issue a book</button>
          <button onClick={() => setBook({ ...blankBook })}>Add book</button>
          {data?.can_admin && <button className="ghost" onClick={() => setSettings({ ...data.settings })}>Settings</button>}
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      {!data ? (error ? null : <SkeletonTable rows={6} columns={5} />) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted small">Titles</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{data.counts.titles}</strong><span className="muted small">{data.counts.copies} copies</span></div>
            <div className="card"><span className="muted small">On loan</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{data.counts.on_loan}</strong></div>
            <div className="card"><span className="muted small">Overdue</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{data.counts.overdue}</strong>
              {data.counts.overdue > 0 && <button className="ghost small" disabled={busy} onClick={remind}>Remind parents</button>}</div>
          </div>

          <div className="actions" role="tablist" aria-label="View">
            <button role="tab" aria-selected={view === 'loans'} className={view === 'loans' ? 'primary' : 'ghost'} onClick={() => setView('loans')}>On loan</button>
            <button role="tab" aria-selected={view === 'books'} className={view === 'books' ? 'primary' : 'ghost'} onClick={() => setView('books')}>Catalogue</button>
            <button role="tab" aria-selected={view === 'returned'} className={view === 'returned' ? 'primary' : 'ghost'} onClick={() => setView('returned')}>Returned lately</button>
          </div>

          {view === 'loans' && (
            <>
              <label className="check"><input type="checkbox" checked={overdueOnly} onChange={(e) => setOverdueOnly(e.target.checked)} /> Overdue only</label>
              {loans.length === 0 ? (
                <div className="card"><EmptyState tone={overdueOnly ? 'done' : 'plain'} icon="docs" title={overdueOnly ? 'Nothing overdue' : 'No books out'} line={overdueOnly ? 'Every book on loan is within its due date.' : 'Issue a book to a student or a member of staff to see it here.'} /></div>
              ) : (
                <div className="card table-wrap">
                  <table>
                    <thead><tr><th>Book</th><th>Borrower</th><th>Issued</th><th>Due</th><th><span className="sr-only">Actions</span></th></tr></thead>
                    <tbody>{loans.map((l) => (
                      <tr key={l.id}>
                        <td><strong>{l.title}</strong>{l.author && <div className="muted small">{l.author}</div>}</td>
                        <td>{l.borrower}<div className="muted small">{l.kind === 'staff' ? 'Staff' : l.class || ''}</div></td>
                        <td className="small">{formatDate(l.issued_on)}</td>
                        <td className="small">{formatDate(l.due_on)}
                          {l.days_overdue > 0 && <div><span className="badge overdue">{l.days_overdue} days late</span></div>}
                          {l.renewals > 0 && <div className="muted">Renewed {l.renewals}x</div>}
                          {l.reminded_at && <div className="muted">Parents reminded {formatDate(l.reminded_at)}</div>}</td>
                        <td><div className="row-actions">
                          <button className="small" disabled={busy} onClick={() => giveBack(l)}>Return</button>
                          {l.can_renew && <button className="ghost small" disabled={busy} onClick={() => renew(l)}>Renew</button>}
                          <button className="ghost small" disabled={busy} onClick={() => giveBack(l, true)}>Lost</button>
                          {data.can_admin && <button className="ghost small" disabled={busy} aria-label={`Delete loan of ${l.title}`} onClick={() => removeLoan(l)}>Delete</button>}
                        </div></td>
                      </tr>
                    ))}</tbody>
                  </table>
                </div>
              )}
            </>
          )}

          {view === 'books' && (
            <>
              <div className="card form-grid">
                <label>Search<input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Title, author, ISBN or category" /></label>
              </div>
              {data.books.length === 0 ? (
                <div className="card"><EmptyState icon="docs" title={q ? 'No books match' : 'No books yet'} line="Add each title once with how many copies the library has." /></div>
              ) : (
                <div className="card table-wrap">
                  <table>
                    <thead><tr><th>Title</th><th className={st.wide}>Category and shelf</th><th className="num">Copies</th><th className="num">Free</th><th><span className="sr-only">Actions</span></th></tr></thead>
                    <tbody>{data.books.map((b) => (
                      <tr key={b.id}>
                        <td><strong>{b.title}</strong>{(b.author || b.isbn) && <div className="muted small">{[b.author, b.isbn && `ISBN ${b.isbn}`].filter(Boolean).join(' · ')}</div>}</td>
                        <td className={`small ${st.wide}`}>{[b.category, b.shelf && `Shelf ${b.shelf}`].filter(Boolean).join(' · ')}</td>
                        <td className="num">{b.copies}</td>
                        <td className="num">{b.available === 0 ? <span className="badge pending">0</span> : b.available}</td>
                        <td><div className="row-actions">
                          <button className="small" disabled={b.available === 0} onClick={() => startIssue(b.id)}>Issue</button>
                          <button className="ghost small" aria-label={`Edit ${b.title}`} onClick={() => setBook({ id: b.id, title: b.title, author: b.author || '', isbn: b.isbn || '', category: b.category || '',
                            shelf: b.shelf || '', copies: String(b.copies), notes: b.notes || '' })}>Edit</button>
                        </div></td>
                      </tr>
                    ))}</tbody>
                  </table>
                </div>
              )}
            </>
          )}

          {view === 'returned' && (
            data.returned.length === 0 ? <div className="card"><p className="muted">No books returned in the last 30 days.</p></div> : (
              <div className="card table-wrap">
                <table>
                  <thead><tr><th>Book</th><th>Borrower</th><th>Due</th><th>Returned</th></tr></thead>
                  <tbody>{data.returned.map((r) => (
                    <tr key={r.id}><td>{r.title}</td><td>{r.borrower}</td><td className="small">{formatDate(r.due_on)}</td>
                      <td className="small">{formatDate(r.returned_on)} {r.lost ? <span className="badge overdue">Lost</span> : r.late ? <span className="badge pending">Late</span> : null}</td></tr>
                  ))}</tbody>
                </table>
              </div>
            )
          )}
        </>
      )}

      {book && data && (
        <Modal title={book.id ? 'Edit book' : 'Add book'} onClose={() => setBook(null)}>
          <form className="stack" onSubmit={saveBook}>
            <label>Title<input required maxLength={300} value={book.title} onChange={(e) => setBook({ ...book, title: e.target.value })} /></label>
            <div className="form-grid">
              <label>Author<input maxLength={300} value={book.author} onChange={(e) => setBook({ ...book, author: e.target.value })} /></label>
              <label>ISBN<input inputMode="numeric" maxLength={20} value={book.isbn} onChange={(e) => setBook({ ...book, isbn: e.target.value })} placeholder="978 0 06 440055 8" /></label>
              <label>Category
                <input list="library-categories" maxLength={80} value={book.category} onChange={(e) => setBook({ ...book, category: e.target.value })} />
                <datalist id="library-categories">{Array.from(new Set(['Fiction', 'Non-fiction', 'Reference', 'Picture books', 'Textbooks', ...data.categories])).map((c) => <option key={c} value={c} />)}</datalist>
              </label>
              <label>Shelf<input maxLength={80} value={book.shelf} onChange={(e) => setBook({ ...book, shelf: e.target.value })} placeholder="B3" /></label>
              <label>Copies<input type="number" min="0" max="10000" required value={book.copies} onChange={(e) => setBook({ ...book, copies: e.target.value })} /></label>
            </div>
            <label>Notes<textarea rows={2} maxLength={2000} value={book.notes} onChange={(e) => setBook({ ...book, notes: e.target.value })} /></label>
            <div className="actions">
              {book.id && data.can_admin && <button type="button" className="danger" disabled={busy} onClick={deleteBook}>Delete</button>}
              <button type="button" onClick={() => setBook(null)}>Cancel</button>
              <button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
            </div>
          </form>
        </Modal>
      )}

      {issue && data && (
        <Modal title="Issue a book" onClose={() => setIssue(null)}>
          <form className="stack" onSubmit={saveIssue}>
            <label>Book
              <select required value={issue.book_id} onChange={(e) => setIssue({ ...issue, book_id: e.target.value })}>
                <option value="">Choose</option>
                {free.map((b) => <option key={b.id} value={b.id}>{b.title}{b.author ? `, ${b.author}` : ''} ({b.available} free)</option>)}
              </select>
            </label>
            <div className="actions" role="radiogroup" aria-label="Borrower">
              <label className="check"><input type="radio" checked={issue.who === 'student'} onChange={() => setIssue({ ...issue, who: 'student' })} /> Student</label>
              <label className="check"><input type="radio" checked={issue.who === 'staff'} onChange={() => setIssue({ ...issue, who: 'staff' })} /> Staff</label>
            </div>
            <div className="form-grid">
              {issue.who === 'student' ? (
                <label>Student
                  <select required value={issue.contact_id} onChange={(e) => setIssue({ ...issue, contact_id: e.target.value })}>
                    <option value="">Choose</option>
                    {data.students.map((s) => <option key={s.contact_id} value={s.contact_id} disabled={s.on_loan >= data.settings.max_loans}>
                      {s.name} ({s.class}{s.roll_no ? `, ${s.roll_no}` : ''}){s.on_loan ? `, ${s.on_loan} out` : ''}</option>)}
                  </select>
                </label>
              ) : (
                <label>Member of staff
                  <select required value={issue.user_id} onChange={(e) => setIssue({ ...issue, user_id: e.target.value })}>
                    <option value="">Choose</option>
                    {data.staff.map((s) => <option key={s.user_id} value={s.user_id}>{s.name}</option>)}
                  </select>
                </label>
              )}
              <label>Due back<input type="date" required min={data.today} value={issue.due_on} onChange={(e) => setIssue({ ...issue, due_on: e.target.value })} /></label>
            </div>
            <p className="muted small">Each borrower can have up to {data.settings.max_loans} books at a time.</p>
            <div className="actions">
              <button type="button" onClick={() => setIssue(null)}>Cancel</button>
              <button className="primary" disabled={busy}>{busy ? 'Issuing…' : 'Issue'}</button>
            </div>
          </form>
        </Modal>
      )}

      {settings && (
        <Modal title="Library settings" onClose={() => setSettings(null)}>
          <form className="stack" onSubmit={saveSettings}>
            <div className="form-grid">
              <label>Loan length (days)<input type="number" min="1" max="365" required value={settings.loan_days} onChange={(e) => setSettings({ ...settings, loan_days: Number(e.target.value) })} /></label>
              <label>Books per borrower<input type="number" min="1" max="50" required value={settings.max_loans} onChange={(e) => setSettings({ ...settings, max_loans: Number(e.target.value) })} /></label>
              <label>Renewals allowed<input type="number" min="0" max="20" required value={settings.max_renewals} onChange={(e) => setSettings({ ...settings, max_renewals: Number(e.target.value) })} /></label>
            </div>
            <div className="actions">
              <button type="button" onClick={() => setSettings(null)}>Cancel</button>
              <button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}
