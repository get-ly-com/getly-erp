import { useCallback, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Shown inside a funeral case: the registration and permit papers for the country, and the online memorial page.

const DOC_STATUS: Record<string, { label: string; badge: string }> = {
  needed: { label: 'Needed', badge: 'pending' }, applied: { label: 'Applied for', badge: 'pending' }, received: { label: 'Received', badge: 'paid' }, not_needed: { label: 'Not needed', badge: 'closed' }
};
const esc = (v: unknown) => String(v ?? '').replace(/[&<>"']/g, (ch) => `&#${ch.charCodeAt(0)};`);
const COUNTRY: Record<string, string> = { ANY: 'Any country (general list)', GB: 'United Kingdom', US: 'United States', CA: 'Canada', AU: 'Australia', PK: 'Pakistan', IN: 'India',
  AE: 'United Arab Emirates', SA: 'Saudi Arabia', NG: 'Nigeria', ZA: 'South Africa' };

export function CasePapers({ caseId }: { caseId: string }) {
  const [d, setD] = useState<any>(null);
  const [edit, setEdit] = useState<any>(null);
  const { busy, run } = useSubmit();
  const load = useCallback(() => rpc('scheduler', 'fn_docs', { p_case: caseId }).then(setD).catch(() => setD(null)), [caseId]);
  useEffect(() => { load(); }, [load]);
  const save = (data: any, ok: string) => run(async () => {
    try { setD(await rpc('scheduler', 'fn_doc_save', { p_case: caseId, p_data: data })); toast.success(ok); setEdit(null); } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });
  if (!d) return null;
  const printSheet = () => {
    const w = window.open('', '_blank'); if (!w) return;
    const rows = d.docs.map((x: any) => `<tr><td>${esc(x.name)}</td><td>${esc(x.authority)}</td><td>${DOC_STATUS[x.status].label}</td><td>${esc(x.reference)}</td><td>${esc(x.issued_on)}</td></tr>`).join('');
    w.document.write(`<html><head><title>Papers, case ${esc(d.case.number)}</title></head><body style="font-family:sans-serif"><h1>Papers for ${esc(d.case.deceased_name)}</h1><p>Case ${esc(d.case.number)}${d.case.date_of_death ? `, died ${esc(d.case.date_of_death)}` : ''}. ${esc(COUNTRY[d.country] || d.country)}.</p><table border="1" cellpadding="6" style="border-collapse:collapse"><tr><th>Paper</th><th>From</th><th>Status</th><th>Reference</th><th>Issued</th></tr>${rows}</table></body></html>`);
    w.document.close(); w.print();
  };
  return (
    <>
      <h3>Registration and permits</h3>
      <div className="form-grid">
        <label>Country<select value={d.country} disabled={busy} onChange={(e) => save({ country: e.target.value }, 'Country changed')}>
          {(d.countries || []).map((c: string) => <option key={c} value={c}>{COUNTRY[c] || c}</option>)}
        </select></label>
        <div className="form-actions"><button type="button" className="small" onClick={printSheet}>Print the list</button></div>
      </div>
      <p className="muted small">The papers usually needed in this country. Track each one here; you still apply to the registry or authority yourself.</p>
      <div className="table-wrap"><table>
        <thead><tr><th>Paper</th><th>Status</th><th /></tr></thead>
        <tbody>{d.docs.map((x: any) => (
          <tr key={x.doc_type_id}>
            <td>{x.name}<div className="muted small">{[x.authority, x.guidance].filter(Boolean).join('. ')}</div></td>
            <td><span className={`badge ${DOC_STATUS[x.status].badge}`}>{DOC_STATUS[x.status].label}</span>{x.reference && <div className="muted small">{x.reference}{x.issued_on ? `, ${formatDate(x.issued_on)}` : ''}</div>}</td>
            <td><button type="button" className="small" onClick={() => setEdit({ doc_type_id: x.doc_type_id, name: x.name, status: x.status, reference: x.reference || '', issued_by: x.issued_by || '', issued_on: x.issued_on || '', notes: x.notes || '' })}>Update</button></td>
          </tr>
        ))}</tbody>
      </table></div>
      {edit && (
        <form className="form-grid" onSubmit={(e) => { e.preventDefault(); save(edit, 'Saved'); }}>
          <p style={{ gridColumn: '1 / -1' }}><strong>{edit.name}</strong></p>
          <label>Status<select value={edit.status} onChange={(e) => setEdit({ ...edit, status: e.target.value })}>{Object.entries(DOC_STATUS).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}</select></label>
          <label>Reference or certificate number<input value={edit.reference} onChange={(e) => setEdit({ ...edit, reference: e.target.value })} /></label>
          <label>Issued by<input value={edit.issued_by} onChange={(e) => setEdit({ ...edit, issued_by: e.target.value })} /></label>
          <label>Issued on<input type="date" value={edit.issued_on} onChange={(e) => setEdit({ ...edit, issued_on: e.target.value })} /></label>
          <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={() => setEdit(null)}>Cancel</button></div>
        </form>
      )}
    </>
  );
}

export function CaseMemorial({ caseId }: { caseId: string }) {
  const [d, setD] = useState<any>(null);
  const [f, setF] = useState<any>(null);
  const { busy, run } = useSubmit();
  const load = useCallback(() => rpc('scheduler', 'fn_memorial', { p_case: caseId }).then(setD).catch(() => setD(null)), [caseId]);
  useEffect(() => { load(); }, [load]);
  const save = () => run(async () => {
    try { setD(await rpc('scheduler', 'fn_memorial_save', { p_case: caseId, p_data: f })); toast.success(f.published ? 'Memorial page saved and published' : 'Memorial page saved (not published)'); setF(null); }
    catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });
  const moderate = (id: string, approve: boolean) => run(async () => {
    try { await rpc('scheduler', 'fn_condolence_moderate', { p_id: id, p_approve: approve }); await load(); } catch (err: any) { toast.error('Could not update', { detail: err.message }); }
  });
  if (!d) return null;
  const m = d.memorial;
  const link = m && typeof window !== 'undefined' ? `${window.location.origin}/memorial/${m.slug}` : '';
  return (
    <>
      <h3>Online memorial page</h3>
      {m ? <p>{m.published ? <><span className="badge active">Published</span> <a href={link} target="_blank" rel="noreferrer">{link}</a></> : <span className="badge closed">Not published</span>}</p>
        : <p className="muted">A page the family can share, with the obituary, the service details and messages of condolence (you approve each message first).</p>}
      {!f && <div className="form-actions"><button type="button" className="small" onClick={() => setF({ published: m?.published ?? false, full_name: m?.full_name || '', born_on: m?.born_on || '', died_on: m?.died_on || '', photo_url: m?.photo_url || '', story: m?.story || '', service_details: m?.service_details || '', donations: m?.donations || '', allow_condolences: m?.allow_condolences ?? true })}>{m ? 'Edit the page' : 'Make a memorial page'}</button></div>}
      {f && (
        <form onSubmit={(e) => { e.preventDefault(); save(); }}>
          <div className="form-grid">
            <label>Full name<input value={f.full_name} onChange={(e) => setF({ ...f, full_name: e.target.value })} placeholder="As it should appear" /></label>
            <label>Born<input type="date" value={f.born_on} onChange={(e) => setF({ ...f, born_on: e.target.value })} /></label>
            <label>Died<input type="date" value={f.died_on} onChange={(e) => setF({ ...f, died_on: e.target.value })} /></label>
            <label>Photo link (https://)<input value={f.photo_url} onChange={(e) => setF({ ...f, photo_url: e.target.value })} /></label>
          </div>
          <label>Obituary<textarea rows={5} value={f.story} onChange={(e) => setF({ ...f, story: e.target.value })} /></label>
          <label>Service details<textarea rows={2} value={f.service_details} onChange={(e) => setF({ ...f, service_details: e.target.value })} /></label>
          <label>Donations instead of flowers<input value={f.donations} onChange={(e) => setF({ ...f, donations: e.target.value })} /></label>
          <label className="check"><input type="checkbox" checked={f.allow_condolences} onChange={(e) => setF({ ...f, allow_condolences: e.target.checked })} /> Let visitors leave messages</label>
          <label className="check"><input type="checkbox" checked={f.published} onChange={(e) => setF({ ...f, published: e.target.checked })} /> Publish the page (the family has agreed)</label>
          <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={() => setF(null)}>Cancel</button></div>
        </form>
      )}
      {d.condolences.length > 0 && (
        <ul className="stack">{d.condolences.map((x: any) => (
          <li key={x.id}><strong>{x.name}</strong>: {x.message} {x.approved ? <span className="badge active">Shown</span> : <button type="button" className="small" disabled={busy} onClick={() => moderate(x.id, true)}>Show</button>} <button type="button" className="small" disabled={busy} onClick={() => moderate(x.id, false)}>Delete</button></li>
        ))}</ul>
      )}
    </>
  );
}
