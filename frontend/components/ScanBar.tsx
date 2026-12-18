import dynamic from 'next/dynamic';
import { KeyboardEvent, useRef, useState } from 'react';
import { call } from '@/components/OpsKit';

// One scan box for warehouse screens: a handheld scanner types the code and presses Enter,
// or the phone camera reads it. The code is turned into an item (barcode, extra barcode or SKU)
// and handed to the screen, which says what it did with it.
const CountCamera = dynamic(() => import('@/components/CountCamera'), { ssr: false });

export type ScannedItem = { item_id: string; sku: string | null; name: string } | null;
type Props = {
  label?: string;
  // Return what happened, e.g. "Added 1 × Rice 5kg". Return '' to say the code isn't on this screen.
  onScan: (code: string, item: ScannedItem) => string | Promise<string>;
};

export default function ScanBar({ label = 'Scan an item', onScan }: Props) {
  const [code, setCode] = useState('');
  const [camera, setCamera] = useState(false);
  const [status, setStatus] = useState<{ text: string; bad: boolean } | null>(null);
  const known = useRef(new Map<string, ScannedItem>());
  const input = useRef<HTMLInputElement>(null);

  const handle = async (raw: string) => {
    const value = raw.trim();
    if (!value) return;
    let item = known.current.get(value);
    if (item === undefined) {
      try {
        item = (await call<ScannedItem>('scan_lookup', { p_code: value })) || null;
      } catch {
        item = null;
      }
      known.current.set(value, item);
    }
    const said = await onScan(value, item);
    setStatus(said ? { text: said, bad: false } : { text: item ? `${item.name} isn't on this screen` : `No item has the code ${value}`, bad: true });
    if (!said) try { navigator.vibrate?.([40, 60, 40]); } catch { /* no vibration */ }
  };

  // No <form> here: the bar often sits inside a screen's own form, and Enter from a scanner must not submit that
  const submit = () => {
    const value = code;
    setCode('');
    handle(value);
    input.current?.focus();
  };

  const onKey = (event: KeyboardEvent<HTMLInputElement>) => {
    if (event.key !== 'Enter') return;
    event.preventDefault();
    event.stopPropagation();
    submit();
  };

  return (
    <div style={{ display: 'grid', gap: 6 }}>
      <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
        <input ref={input} aria-label={label} placeholder={`${label}: scan or type the barcode or SKU`} autoComplete="off" enterKeyHint="go"
          value={code} onChange={(e) => setCode(e.target.value)} onKeyDown={onKey} style={{ flex: '1 1 220px', minWidth: 0 }} maxLength={120} />
        <button type="button" className="small" onClick={submit}>Add</button>
        <button type="button" className="small" aria-pressed={camera} onClick={() => setCamera(!camera)}>{camera ? 'Close camera' : 'Use camera'}</button>
      </div>
      {camera && <CountCamera onCode={handle} onClose={() => setCamera(false)} />}
      <p role="status" aria-live="polite" className={status?.bad ? 'error small' : 'muted small'} style={{ margin: 0, minHeight: '1.2em' }}>{status?.text || ''}</p>
    </div>
  );
}
