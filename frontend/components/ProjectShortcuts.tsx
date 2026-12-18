import { useEffect, useState } from 'react';

const KEYS: [string, string][] = [['/', 'Search tasks'], ['1 to 5', 'Switch between Board, List, Calendar, Table and Timeline'], ['?', 'Show or hide this help'], ['Esc', 'Close this help']];
const VIEW_KEYS = ['board', 'list', 'calendar', 'table', 'timeline'];

// Keyboard shortcuts for the project page. They never fire while typing in a field.
export default function ProjectShortcuts({ onView }: { onView: (view: string) => void }) {
  const [help, setHelp] = useState(false);
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const el = e.target as HTMLElement | null;
      if (e.key === 'Escape') { setHelp(false); return; }
      if (e.metaKey || e.ctrlKey || e.altKey) return;
      if (el && (el.isContentEditable || ['INPUT', 'TEXTAREA', 'SELECT'].includes(el.tagName))) return;
      if (e.key === '/') {
        const box = document.querySelector<HTMLInputElement>('input[aria-label="Search tasks"]');
        if (box) { e.preventDefault(); box.focus(); }
      } else if (e.key === '?') setHelp((on) => !on);
      else if (/^[1-5]$/.test(e.key)) onView(VIEW_KEYS[Number(e.key) - 1]);
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [onView]);
  if (!help) return <small className="muted">Press ? for keyboard shortcuts</small>;
  return (
    <div className="card" role="dialog" aria-label="Keyboard shortcuts">
      <strong>Keyboard shortcuts</strong>
      <ul style={{ margin: '6px 0 0', paddingLeft: 18 }}>
        {KEYS.map(([k, text]) => <li key={k}><kbd>{k}</kbd> {text}</li>)}
      </ul>
      <button type="button" className="small ghost always" onClick={() => setHelp(false)}>Close</button>
    </div>
  );
}
