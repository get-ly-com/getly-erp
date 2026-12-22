import { FormEvent, useState } from 'react';
import { toast } from '@/components/Toast';
import { patternToRegExp } from '@/lib/malware/paths';
import { DEFAULT_SETTINGS, type ScanSettings } from '@/lib/malware/types';
import s from '@/styles/fileScanner.module.css';

const FIELDS: { key: keyof ScanSettings; label: string; help: string; placeholder: string }[] = [
  { key: 'onlyFolders', label: 'Only scan these folders', help: 'One per line. Leave empty to scan every folder.', placeholder: 'wp-content/uploads/' },
  { key: 'extensions', label: 'Only scan these file types', help: 'One per line, such as php or js. Leave empty to scan every type.', placeholder: 'php' },
  { key: 'skipPaths', label: 'Trusted folders and files', help: 'One per line, never scanned. Use * for any name, such as *.min.js.', placeholder: 'vendor/' },
  { key: 'customStrings', label: 'Your own scan strings', help: 'One per line, 3 letters or more. Any file with this text is reported.', placeholder: 'bad-domain.example' },
  { key: 'trustedHashes', label: 'Trusted files', help: 'Added with "Trust this file". A file that changes is checked again.', placeholder: 'SHA-256' }
];
const MAX_LINES = 500;
const lines = (text: string) => [...new Set(text.split('\n').map((l) => l.trim()).filter(Boolean))];

function problem(key: keyof ScanSettings, list: string[]): string | null {
  if (list.length > MAX_LINES) return `up to ${MAX_LINES} lines are allowed`;
  if (key === 'customStrings') { const bad = list.find((l) => l.length < 3 || l.length > 200); return bad ? `"${bad.slice(0, 30)}" must be 3 to 200 letters` : null; }
  if (key === 'trustedHashes') { const bad = list.find((l) => !/^[0-9a-f]{64}$/i.test(l)); return bad ? `"${bad.slice(0, 30)}" is not a SHA-256 code` : null; }
  if (key === 'extensions') { const bad = list.find((l) => !/^\*?\.?[a-z0-9_-]{1,20}$/i.test(l)); return bad ? `"${bad.slice(0, 30)}" is not a file type` : null; }
  const bad = list.find((l) => !patternToRegExp(l));
  return bad ? `"${bad.slice(0, 30)}" can't be used as a path` : null;
}

export default function SettingsTab({ settings, onSave }: { settings: ScanSettings; onSave: (s: ScanSettings) => void }) {
  const toText = (v: ScanSettings) => Object.fromEntries(FIELDS.map((f) => [f.key, v[f.key].join('\n')])) as Record<keyof ScanSettings, string>;
  const [text, setText] = useState(() => toText(settings));

  const save = (e: FormEvent) => {
    e.preventDefault();
    const next = Object.fromEntries(FIELDS.map((f) => [f.key, lines(text[f.key]).map((l) => (f.key === 'trustedHashes' ? l.toLowerCase() : l))])) as ScanSettings;
    for (const f of FIELDS) {
      const wrong = problem(f.key, next[f.key]);
      if (wrong) { toast.error(`Check "${f.label}"`, { detail: wrong }); return; }
    }
    onSave(next);
    setText(toText(next));
    toast.success('Saved', { detail: 'The next scan uses these settings' });
  };

  return (
    <form className={`card stack ${s.panel}`} onSubmit={save}>
      <p className="muted">Saved in this browser only.</p>
      <div className={s.lists}>
        {FIELDS.map((f) => (
          <label key={f.key}>{f.label}
            <textarea rows={6} spellCheck={false} value={text[f.key]} placeholder={f.placeholder} aria-describedby={`scan-help-${f.key}`} onChange={(e) => setText({ ...text, [f.key]: e.target.value })} />
            <small id={`scan-help-${f.key}`}>{f.help}</small>
          </label>
        ))}
      </div>
      <div className="form-actions">
        <button type="submit" className="primary">Save settings</button>
        <button type="button" onClick={() => setText(toText(DEFAULT_SETTINGS))}>Reset to standard</button>
      </div>
    </form>
  );
}
