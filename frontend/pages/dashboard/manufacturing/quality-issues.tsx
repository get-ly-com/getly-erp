import { FormEvent, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ManufacturingNav from '@/components/ManufacturingNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { CAPA_STATUS, DISPOSITION, NCR_STATUS, Options, SEVERITY, SOURCE, money, removeRecord, txt, useQualityOverview } from '@/components/QualityKit';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function QualityIssuesPage() {
  return <AppShell><QualityIssues /></AppShell>;
}

function QualityIssues() {
  const canEdit = useAccount()?.canEdit;
  const { data, error, setError, load } = useQualityOverview();
  const [tab, setTab] = useState<'ncr' | 'capa'>('ncr');
  const [ncr, setNcr] = useState<any>(null);
  const [capa, setCapa] = useState<any>(null);
  const { run } = useSubmit();

  const del = (kind: string, id: string, label: string) => run(async () => {
    try { await removeRecord(kind, id, label, load); } catch (err: any) { setError(err.message); }
  });

  const openNcrs = (data?.ncrs || []).filter((n) => n.status !== 'closed').length;
  const openCapas = (data?.capas || []).filter((c) => c.status === 'open').length;
  const late = (data?.capas || []).filter((c) => c.overdue).length;

  return (
    <>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Problems and fixes</h1>
          <p className="muted">Write down each quality problem (a non-conformance report), decide what happens to the goods, and track the fix until someone checks it worked.</p>
        </div>
        {canEdit && (
          <div style={{ display: 'flex', gap: 8 }}>
            <button className="primary" onClick={() => setNcr({})}>Report a problem</button>
            <button onClick={() => setCapa({})}>Add a fix</button>
          </div>
        )}
      </div>
      <ErrorNotice message={error} onRetry={() => load()} />

      <div className="tabs" role="tablist">
        <button role="tab" aria-selected={tab === 'ncr'} className={tab === 'ncr' ? 'active' : ''} onClick={() => setTab('ncr')}>
          Problems {openNcrs > 0 && <span className="count-pill">{openNcrs}</span>}
        </button>
        <button role="tab" aria-selected={tab === 'capa'} className={tab === 'capa' ? 'active' : ''} onClick={() => setTab('capa')}>
          Fixes {openCapas > 0 && <span className="count-pill">{openCapas}</span>}
        </button>
      </div>
      {late > 0 && <p className="muted" role="status">{late} fix{late === 1 ? ' is' : 'es are'} past the due date.</p>}

      {!data ? (error ? null : <SkeletonTable rows={4} columns={6} />) : tab === 'ncr' ? (
        data.ncrs.length === 0 ? (
          <div className="card"><EmptyState icon="check" title="No problems reported" line="When goods fail a check, a supplier sends bad stock or a customer complains, report it here so it gets a fix." /></div>
        ) : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Ref</th><th>Problem</th><th>Found by</th><th>How bad</th><th>Goods</th><th>Status</th><th>Cost</th><th /></tr></thead>
              <tbody>
                {data.ncrs.map((n) => (
                  <tr key={n.id}>
                    <td>{n.ref}</td>
                    <td><strong>{n.title}</strong><div className="muted">{formatDate(n.found_on)}{n.item ? ` · ${n.item}` : ''}</div></td>
                    <td>{SOURCE[n.source]}{n.supplier_name ? <div className="muted">{n.supplier_name}</div> : null}</td>
                    <td>{SEVERITY[n.severity]}</td>
                    <td>{DISPOSITION[n.disposition]}</td>
                    <td>{NCR_STATUS[n.status]}</td>
                    <td>{money(Number(n.cost_scrap) + Number(n.cost_rework) + Number(n.cost_other))}</td>
                    <td style={{ whiteSpace: 'nowrap' }}>
                      {canEdit && <button onClick={() => setNcr(n)}>Open</button>}
                      {canEdit && <button onClick={() => setCapa({ ncr_id: n.id, title: `Fix for ${n.ref}` })}>Add fix</button>}
                      {canEdit && <button onClick={() => del('ncr', n.id, n.ref)}>Delete</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )
      ) : data.capas.length === 0 ? (
        <div className="card"><EmptyState icon="check" title="No fixes yet" line="A fix says what caused a problem, what will change, who does it and by when." /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Fix</th><th>Type</th><th>For problem</th><th>Who</th><th>Due</th><th>Status</th><th /></tr></thead>
            <tbody>
              {data.capas.map((c) => (
                <tr key={c.id}>
                  <td><strong>{c.title}</strong>{c.root_cause ? <div className="muted">Cause: {c.root_cause}</div> : null}</td>
                  <td>{c.kind === 'preventive' ? 'Preventive' : 'Corrective'}</td>
                  <td>{c.ncr_ref || '—'}</td>
                  <td>{c.owner_name || '—'}</td>
                  <td style={c.overdue ? { color: 'var(--danger)' } : undefined}>{c.due_on ? formatDate(c.due_on) : '—'}{c.overdue ? ' (late)' : ''}</td>
                  <td>{CAPA_STATUS[c.status]}{c.status === 'verified' ? (c.effective ? ', it worked' : ', it did not work') : ''}</td>
                  <td style={{ whiteSpace: 'nowrap' }}>
                    {canEdit && <button onClick={() => setCapa(c)}>Open</button>}
                    {canEdit && <button onClick={() => del('capa', c.id, 'this fix')}>Delete</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {ncr && <NcrForm ncr={ncr} onClose={() => setNcr(null)} onSaved={load} />}
      {capa && <CapaForm capa={capa} ncrs={data?.ncrs || []} onClose={() => setCapa(null)} onSaved={load} />}
    </>
  );
}

function NcrForm({ ncr, onClose, onSaved }: { ncr: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({
    title: txt(ncr.title), source: ncr.source || 'production', supplier_name: txt(ncr.supplier_name), item: txt(ncr.item),
    qty_affected: txt(ncr.qty_affected ?? ''), severity: ncr.severity || 'minor', disposition: ncr.disposition || 'pending',
    status: ncr.status || 'open', found_on: txt(ncr.found_on) || new Date().toISOString().slice(0, 10), description: txt(ncr.description),
    cost_scrap: txt(ncr.cost_scrap ?? ''), cost_rework: txt(ncr.cost_rework ?? ''), cost_other: txt(ncr.cost_other ?? '')
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm((f) => ({ ...f, [k]: v }));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        await rpc('mfg', 'qm_save_ncr', { p_id: ncr.id || null, p_data: form });
        toast.success(ncr.id ? 'Problem saved' : 'Problem reported', { detail: form.title });
        await onSaved();
        onClose();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={ncr.id ? `${ncr.ref} problem report` : 'Report a problem'} onClose={onClose} wide>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>What is wrong<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
          <label>Found by<select value={form.source} onChange={(e) => set('source', e.target.value)}><Options map={SOURCE} /></select></label>
          {form.source === 'supplier' && <label>Supplier name<input required maxLength={200} value={form.supplier_name} onChange={(e) => set('supplier_name', e.target.value)} /></label>}
          <label>Product or part<input maxLength={200} value={form.item} onChange={(e) => set('item', e.target.value)} /></label>
          <label>How many affected<input type="number" min={0} step="any" value={form.qty_affected} onChange={(e) => set('qty_affected', e.target.value)} /></label>
          <label>How bad<select value={form.severity} onChange={(e) => set('severity', e.target.value)}><Options map={SEVERITY} /></select></label>
          <label>What to do with the goods<select value={form.disposition} onChange={(e) => set('disposition', e.target.value)}><Options map={DISPOSITION} /></select></label>
          <label>Found on<input type="date" required value={form.found_on} onChange={(e) => set('found_on', e.target.value)} /></label>
          <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}><Options map={NCR_STATUS} /></select></label>
          <label style={{ gridColumn: '1 / -1' }}>Details<textarea rows={3} maxLength={4000} value={form.description} onChange={(e) => set('description', e.target.value)} /></label>
          <label>Scrap cost<input type="number" min={0} step="any" value={form.cost_scrap} onChange={(e) => set('cost_scrap', e.target.value)} /></label>
          <label>Rework cost<input type="number" min={0} step="any" value={form.cost_rework} onChange={(e) => set('cost_rework', e.target.value)} /></label>
          <label>Other cost<input type="number" min={0} step="any" value={form.cost_other} onChange={(e) => set('cost_other', e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function CapaForm({ capa, ncrs, onClose, onSaved }: { capa: any; ncrs: any[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({
    title: txt(capa.title), kind: capa.kind || 'corrective', ncr_id: txt(capa.ncr_id), root_cause: txt(capa.root_cause),
    action: txt(capa.action), owner_name: txt(capa.owner_name), due_on: txt(capa.due_on), status: capa.status || 'open',
    effective: capa.effective == null ? '' : String(capa.effective)
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm((f) => ({ ...f, [k]: v }));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        const effective = form.effective === '' ? null : form.effective === 'true';
        await rpc('mfg', 'qm_save_capa', { p_id: capa.id || null, p_data: { ...form, ncr_id: form.ncr_id || null, effective } });
        toast.success('Fix saved', { detail: form.title });
        await onSaved();
        onClose();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={capa.id ? 'Fix' : 'Add a fix'} onClose={onClose} wide>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Fix<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
          <label>Type
            <select value={form.kind} onChange={(e) => set('kind', e.target.value)}>
              <option value="corrective">Corrective: stop it happening again</option>
              <option value="preventive">Preventive: stop it happening at all</option>
            </select>
          </label>
          <label>For problem
            <select value={form.ncr_id} onChange={(e) => set('ncr_id', e.target.value)}>
              <option value="">Not linked to a problem</option>
              {ncrs.map((n) => <option key={n.id} value={n.id}>{n.ref} · {n.title}</option>)}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Why it happened (root cause)<textarea rows={2} maxLength={4000} value={form.root_cause} onChange={(e) => set('root_cause', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>What will change<textarea rows={2} maxLength={4000} value={form.action} onChange={(e) => set('action', e.target.value)} /></label>
          <label>Who does it<input maxLength={200} value={form.owner_name} onChange={(e) => set('owner_name', e.target.value)} /></label>
          <label>Due by<input type="date" value={form.due_on} onChange={(e) => set('due_on', e.target.value)} /></label>
          <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}><Options map={CAPA_STATUS} /></select></label>
          {form.status === 'verified' && (
            <label>Did it work?
              <select required value={form.effective} onChange={(e) => set('effective', e.target.value)}>
                <option value="">Choose</option><option value="true">Yes, the problem has not come back</option><option value="false">No, it needs another fix</option>
              </select>
            </label>
          )}
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
