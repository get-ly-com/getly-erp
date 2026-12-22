import { useState } from 'react';
import { toast } from '@/components/Toast';
import { STORE_KINDS, kindLabel, type StoreConfig, type StoreKind } from '@/lib/backups/types';
import useSubmit from '@/lib/useSubmit';
import { call, type Place } from './data';
import Careful from './Careful';

type Field = { key: string; label: string; placeholder?: string; type?: string; optional?: boolean; wide?: boolean };
const FOLDER: Field = { key: 'folder', label: 'Folder (optional)', placeholder: 'backups/erpjoy', optional: true };
const FIELDS: Record<StoreKind, Field[]> = {
  erpjoy: [],
  ftp: [{ key: 'host', label: 'Server', placeholder: 'ftp.example.com' }, { key: 'port', label: 'Port', type: 'number' }, { key: 'user', label: 'User name' }, FOLDER],
  sftp: [{ key: 'host', label: 'Server', placeholder: 'backup.example.com' }, { key: 'port', label: 'Port', type: 'number' }, { key: 'user', label: 'User name' }, FOLDER],
  webdav: [{ key: 'url', label: 'Address', placeholder: 'https://cloud.example.com/remote.php/dav/files/me', wide: true }, { key: 'user', label: 'User name (optional)', optional: true }, FOLDER],
  s3: [{ key: 'bucket', label: 'Bucket' }, { key: 'region', label: 'Region', placeholder: 'eu-west-1' }, { key: 'access_key', label: 'Access key ID' },
    { key: 'endpoint', label: 'Address, if it isn’t Amazon (optional)', placeholder: 'https://s3.eu-central-1.wasabisys.com', optional: true, wide: true }, FOLDER],
  email: [{ key: 'to', label: 'Send to', type: 'email', placeholder: 'backups@example.com' }],
};
const START: Record<StoreKind, StoreConfig> = { erpjoy: {}, ftp: { port: 21, secure: true }, sftp: { port: 22, auth: 'password' }, webdav: {}, s3: {}, email: {} };

// Add or change one storage. Saved passwords are never sent back here.
export default function StorageForm({ place, taken, onDone }: { place: Place | null; taken: StoreKind[]; onDone: (id: string | null) => void }) {
  const kinds = STORE_KINDS.filter((k) => k.kind !== 'erpjoy' || !taken.includes('erpjoy'));
  const [kind, setKind] = useState<StoreKind>(place?.kind || 'sftp');
  const [name, setName] = useState(place?.name || '');
  const [config, setConfig] = useState<StoreConfig>(place?.config || START.sftp);
  const [secret, setSecret] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: string | number | boolean) => setConfig((now) => ({ ...now, [key]: value }));
  const byKey = kind === 'sftp' && config.auth === 'key';
  const secretLabel = kind === 's3' ? 'Secret access key' : byKey ? 'Private key' : 'Password';
  const hasSecret = kind === 'ftp' || kind === 'sftp' || kind === 's3' || (kind === 'webdav' && !!config.user);

  const save = () => run(async () => {
    try {
      const r = await call<{ id: string }>('destination_save', { p_id: place?.id || null, p_kind: kind, p_name: name.trim() || kindLabel(kind), p_config: config, p_secret: secret || null, p_enabled: place?.enabled ?? true });
      onDone(r.id);
    } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });

  return (
    <form className="stack" onSubmit={(e) => { e.preventDefault(); save(); }}>
      <fieldset disabled={busy} className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
        {!place && <label className="stack" style={{ gap: 4 }}><span>Kind of storage</span>
          <select value={kind} onChange={(e) => { const next = e.target.value as StoreKind; setKind(next); setConfig(START[next]); setSecret(''); }}>{kinds.map((k) => <option key={k.kind} value={k.kind}>{k.label}</option>)}</select></label>}
        <p className="muted">{STORE_KINDS.find((k) => k.kind === kind)?.hint}</p>
        <div className="form-grid">
          <label>Name<input value={name} maxLength={80} placeholder={kindLabel(kind)} onChange={(e) => setName(e.target.value)} /></label>
          {FIELDS[kind].map((f) => (
            <label key={f.key} style={f.wide ? { gridColumn: '1 / -1' } : undefined}>{f.label}
              <input type={f.type || 'text'} required={!f.optional} placeholder={f.placeholder} value={String(config[f.key] ?? '')} autoComplete="off" spellCheck={false}
                onChange={(e) => set(f.key, e.target.value)} /></label>
          ))}
          {kind === 'sftp' && <label>Sign in with<select value={String(config.auth || 'password')} onChange={(e) => { set('auth', e.target.value); setSecret(''); }}><option value="password">Password</option><option value="key">Private key</option></select></label>}
        </div>
        {kind === 'ftp' && <label className="check"><input type="checkbox" checked={config.secure === true} onChange={(e) => set('secure', e.target.checked)} /> Use a secure connection (FTPS)</label>}
        {kind === 'ftp' && config.secure !== true && <Careful>Without a secure connection, the password and the backup can be read on the way. Use SFTP if you can, and set a password for the file.</Careful>}
        {kind === 'email' && <Careful>A backup holds private records. Set a password for the file under Schedule and settings before you email it.</Careful>}
        {hasSecret && <label className="stack" style={{ gap: 4 }}><span>{secretLabel}{place ? ' (leave empty to keep the saved one)' : ''}</span>
          {byKey ? <textarea rows={6} value={secret} spellCheck={false} autoComplete="off" placeholder="-----BEGIN OPENSSH PRIVATE KEY-----" onChange={(e) => setSecret(e.target.value)} />
            : <input type="password" autoComplete="new-password" value={secret} onChange={(e) => setSecret(e.target.value)} />}
          <span className="muted small">Kept encrypted and never shown again.</span></label>}
        <div className="form-actions">
          <button type="button" onClick={() => onDone(null)}>Cancel</button>
          <button type="submit" className="primary">{kind === 'erpjoy' ? 'Add' : 'Save and test'}</button>
        </div>
      </fieldset>
    </form>
  );
}
