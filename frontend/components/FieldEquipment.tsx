import Link from 'next/link';
import { useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';

// Customer equipment at site (migration 895). Photos live in the field-photos bucket at <tenant>/equipment/<unit>/<file>.

const BUCKET = 'field-photos';

export async function uploadEquipmentPhoto(unitId: string, file: File) {
  const tenant = await currentTenantId();
  const extension = (file.name.split('.').pop() || 'jpg').toLowerCase().replace(/[^a-z0-9]/g, '').slice(0, 5) || 'jpg';
  const path = `${tenant}/equipment/${unitId}/photo-${Date.now()}-${Math.random().toString(36).slice(2, 8)}.${extension}`;
  const { error } = await getSupabase().storage.from(BUCKET).upload(path, file, { contentType: file.type || undefined, upsert: false });
  if (error) throw new Error(error.message.includes('row-level') ? 'You can’t add pictures to this unit' : 'The picture didn’t upload. Please try again.');
  return path;
}

export async function removeEquipmentFiles(paths: string[]) {
  if (paths.length) await getSupabase().storage.from(BUCKET).remove(paths);
}

export const WARRANTY_LABEL: Record<string, [string, string]> = {
  covered: ['Under warranty', 'approved'], ending: ['Warranty ending', 'waiting'], ended: ['Warranty ended', 'declined']
};
export const SERVICE_LABEL: Record<string, [string, string]> = {
  planned: ['Service planned', 'pending'], due: ['Service due', 'waiting'], overdue: ['Service overdue', 'declined']
};

// Job page: which units this visit is for. Linking gives each unit its service history.
export function JobEquipmentPanel({ job, editable }: { job: any; editable: boolean }) {
  const [extras, setExtras] = useState<any>(null);
  const [pick, setPick] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    rpc('field', 'job_extras', { p_job: job.id }).then(setExtras).catch(() => setExtras({ equipment: [], candidates: [] }));
  }, [job.id, job.status]);

  const act = (task: () => Promise<any>, done: string) => run(async () => {
    try {
      setExtras(await task());
      setPick('');
      toast.success(done);
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  const units: any[] = extras?.equipment || [];
  const candidates: any[] = extras?.candidates || [];
  const newLink = `/dashboard/field/equipment?new=1&customer=${encodeURIComponent(job.customer_name || '')}${job.customer_id ? `&customer_id=${job.customer_id}` : ''}`;
  return (
    <section className={`card ${s.panel}`} aria-labelledby="equipment">
      <div className={s.panelHead}>
        <h2 id="equipment"><Icon name="settings" size={16} /> Equipment</h2>
        <Link href="/dashboard/field/equipment" className="muted" style={{ fontSize: 'var(--text-sm)' }}>All equipment</Link>
      </div>
      {units.length === 0 && <p className="muted" style={{ margin: 0 }}>{editable ? 'Link the units you work on, so each one keeps a service history.' : 'No equipment linked.'}</p>}
      {units.map((unit) => (
        <div key={unit.id} className={s.partRow}>
          <div style={{ minWidth: 0 }}>
            <Link href={`/dashboard/field/equipment?unit=${unit.id}`} style={{ fontWeight: 550 }}>{unit.label}</Link>
            <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>
              {[unit.serial_number ? `Serial ${unit.serial_number}` : '', unit.location_note, unit.warranty_ends ? `Warranty to ${formatDate(unit.warranty_ends)}` : ''].filter(Boolean).join(' · ')}
            </div>
          </div>
          <span>{unit.warranty_state && unit.warranty_state !== 'covered' && <span className={`badge ${WARRANTY_LABEL[unit.warranty_state][1]}`}>{WARRANTY_LABEL[unit.warranty_state][0]}</span>}</span>
          {editable ? <button className="small ghost" onClick={() => act(() => rpc('field', 'job_equipment_unlink', { p_job: job.id, p_equipment: unit.id }), 'Unit unlinked')}
            disabled={busy} aria-label={`Unlink ${unit.label}`}><Icon name="x" size={14} /></button> : <span />}
        </div>
      ))}
      {editable && job.status !== 'cancelled' && (
        <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', alignItems: 'end' }}>
          {candidates.length > 0 && (
            <>
              <label style={{ flex: '1 1 200px' }}>Link a unit at this customer
                <select value={pick} onChange={(e) => setPick(e.target.value)}>
                  <option value="">Choose a unit</option>
                  {candidates.map((c) => <option key={c.id} value={c.id}>{c.label}{c.serial_number ? ` (${c.serial_number})` : ''}{c.location_note ? `, ${c.location_note}` : ''}</option>)}
                </select>
              </label>
              <button className="small" disabled={!pick || busy} aria-busy={busy}
                onClick={() => act(() => rpc('field', 'job_equipment_link', { p_job: job.id, p_equipment: pick, p_note: null }), 'Unit linked')}>Link</button>
            </>
          )}
          <Link href={newLink} className="button small ghost"><Icon name="plus" size={14} /> Record a new unit</Link>
        </div>
      )}
    </section>
  );
}
