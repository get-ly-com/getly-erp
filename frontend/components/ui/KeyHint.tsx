import { useEffect, useState } from 'react';
import { isMac } from '@/lib/ui';
import s from '@/styles/ui.module.css';

// Shows a keyboard shortcut as key chips. "mod" becomes the Command sign on a Mac and Ctrl elsewhere.
//   <KeyHint keys={['mod', 'K']} />        one chord, keys pressed together
//   <KeyHint keys={['G', 'A']} sequence />  press one key, then the next
export default function KeyHint({ keys, sequence, label }: { keys: string[]; sequence?: boolean; label?: string }) {
  // Decide Mac after mount so server and first client render match
  const [mac, setMac] = useState(false);
  useEffect(() => setMac(isMac()), []);
  const show = (k: string) => (k.toLowerCase() === 'mod' ? (mac ? '⌘' : 'Ctrl') : k);
  const spoken = label || keys.map(show).join(sequence ? ' then ' : ' + ');
  return (
    <span className={s.keys} role="img" aria-label={spoken}>
      {keys.map((k, n) => (
        <span key={n} style={{ display: 'contents' }} aria-hidden="true">
          {n > 0 && sequence ? <span className={s.then}>then</span> : null}
          <kbd className="kbd">{show(k)}</kbd>
        </span>
      ))}
    </span>
  );
}
