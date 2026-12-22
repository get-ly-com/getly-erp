import { useState } from 'react';
import AppShell from '@/components/AppShell';
import Frame from '@/components/backups/Frame';
import StorageForm from '@/components/backups/StorageForm';
import { askServer, call, when, type Overview, type Place } from '@/components/backups/data';
import { confirmDialog } from '@/components/ConfirmDialog';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { toast } from '@/components/Toast';
import { kindLabel } from '@/lib/backups/types';
import useSubmit from '@/lib/useSubmit';

export default function BackupStorage() {
  const [form, setForm] = useState<{ place: Place | null } | null>(null);
  return (
    <AppShell>
      <Frame title="Storage" line="Where backups are kept. Every backup goes to each storage that is switched on."
        action={({ owner }) => owner && <button type="button" className="primary" onClick={() => setForm({ place: null })}>Add storage</button>}>
        {({ data, load, owner }) => <Places data={data} load={load} owner={owner} form={form} setForm={setForm} />}
      </Frame>
    </AppShell>
  );
}

const where = (p: Place) => { const c = p.config; const folder = c.folder ? `/${String(c.folder).replace(/^\/+/, '')}` : ''; return p.kind === 'email' ? String(c.to) : p.kind === 'webdav' ? `${c.url}${folder}` : p.kind === 's3' ? `${c.bucket}${folder}` : p.kind === 'erpjoy' ? '' : `${c.host}${folder}`; };

function Places({ data, load, owner, form, setForm }: { data: Overview; load: () => void; owner: boolean; form: { place: Place | null } | null; setForm: (f: { place: Place | null } | null) => void }) {
  const { busy, run } = useSubmit();
  const [testing, setTesting] = useState('');

  const test = (id: string) => run(async () => {
    setTesting(id);
    try {
      const r = await askServer<{ ok: boolean; error: string | null }>('test', 'test', id);
      if (r.ok) toast.success('It works', { detail: 'A small test was sent there and came through.' }); else toast.error('That storage didn’t work', { detail: r.error || undefined });
    } catch (err: any) { toast.error('Could not test it', { detail: err.message }); }
    setTesting('');
    load();
  });
  const act = (name: string, args: Record<string, unknown>, done: string) => run(async () => {
    try { await call(name, args); toast.success(done); load(); } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  const remove = async (p: Place) => {
    if (await confirmDialog(`Remove "${p.name}"? Backups already there stay there, but ErpJoy can no longer open or tidy them.`)) act('destination_delete', { p_id: p.id }, 'Removed');
  };
  const flip = (p: Place) => act('destination_save', { p_id: p.id, p_kind: p.kind, p_name: p.name, p_config: p.config, p_secret: null, p_enabled: !p.enabled }, p.enabled ? 'Switched off' : 'Switched on');

  return (
    <>
      {data.destinations.length === 0 ? <EmptyState icon="copy" title="No storage yet" line="Add ErpJoy storage, your own server, a cloud folder or an email address." action={owner ? { label: 'Add storage', onClick: () => setForm({ place: null }) } : undefined} /> : (
        <div className="card table-wrap"><table>
          <thead><tr><th>Storage</th><th>State</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>{data.destinations.map((p) => (
            <tr key={p.id}>
              <td className="wrap">{p.name}<div className="muted small" style={{ minWidth: 150, overflowWrap: 'anywhere' }}>{[kindLabel(p.kind) === p.name ? '' : kindLabel(p.kind), where(p)].filter(Boolean).join(', ')}</div></td>
              <td className="wrap"><span className={`badge ${!p.enabled ? 'inactive' : p.last_ok === false ? 'overdue' : p.last_ok ? 'paid' : 'new'}`}>{!p.enabled ? 'Off' : p.last_ok === false ? 'Not working' : p.last_ok ? 'Working' : 'Not tried yet'}</span>
                {p.enabled && p.last_error && <div className="muted small">{p.last_error}</div>}
                {p.last_used_at && <div className="muted small">Last used {when(p.last_used_at)}</div>}</td>
              <td className="wrap">{owner && <div className="row-actions" style={{ display: 'flex', flexWrap: 'wrap', gap: 'var(--s-1)', justifyContent: 'flex-end' }}>
                <button type="button" className="small" disabled={busy} onClick={() => test(p.id)}>{testing === p.id ? 'Testing' : 'Test'}</button>
                {p.last_error?.includes('identity has changed') && <button type="button" className="small" disabled={busy}
                  onClick={async () => { if (await confirmDialog('Trust the new server? Only do this if you know why its identity changed. Your password will be sent to it.', { confirmLabel: 'Trust the new server', danger: true })) act('destination_forget_key', { p_id: p.id }, 'The next connection will be trusted'); }}>Trust the new server</button>}
                {p.kind !== 'erpjoy' && <button type="button" className="small" disabled={busy} onClick={() => setForm({ place: p })}>Change</button>}
                <button type="button" className="small" disabled={busy} onClick={() => flip(p)}>{p.enabled ? 'Switch off' : 'Switch on'}</button>
                <button type="button" className="small danger" disabled={busy} onClick={() => remove(p)}>Remove</button>
              </div>}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
      <Drawer open={!!form} title={form?.place ? 'Change storage' : 'Add storage'} onClose={() => setForm(null)}>
        {form && <StorageForm place={form.place} taken={data.destinations.map((d) => d.kind)} onDone={(id) => { setForm(null); load(); if (id) test(id); }} />}
      </Drawer>
    </>
  );
}
