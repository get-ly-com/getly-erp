import { KeyboardEvent, useCallback, useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

type TagData = { tags: { id: string; name: string; items: number }[]; items: Record<string, string[]> };

// Every tag in the company and the tags on each item (inventory.tags, migration 8962)
export function useItemTags() {
  const [data, setData] = useState<TagData | null>(null);
  const reload = useCallback(async () => {
    try { setData(await rpc<TagData>('inventory', 'tags_overview')); } catch { /* the tags already shown stay; the tag box is off until they load */ }
  }, []);
  useEffect(() => { reload(); }, [reload]);
  return { tags: data?.tags || [], items: data?.items || {}, loaded: Boolean(data), reload };
}

const same = (a: string, b: string) => a.toLowerCase() === b.toLowerCase();

export function TagInput({ value, known, disabled, onChange }: { value: string[]; known: string[]; disabled?: boolean; onChange: (tags: string[]) => void }) {
  const [typed, setTyped] = useState('');
  const add = (text: string) => {
    const names = text.split(',').map((t) => t.trim().slice(0, 40)).filter(Boolean);
    const next = names.reduce((all, name) => (all.some((t) => same(t, name)) ? all : [...all, known.find((k) => same(k, name)) || name]), value);
    onChange(next.slice(0, 20));
    setTyped('');
  };
  const onKeyDown = (event: KeyboardEvent<HTMLInputElement>) => {
    if (event.key !== 'Enter' && event.key !== ',') return;
    if (!typed.trim()) return;
    event.preventDefault();
    add(typed);
  };
  return (
    <div>
      <label>Tags
        <input list="inventory-tags" maxLength={200} disabled={disabled} placeholder={disabled ? 'Tags not loaded' : 'Type a tag, then Enter'} value={typed} onChange={(e) => setTyped(e.target.value)} onKeyDown={onKeyDown} onBlur={() => typed.trim() && add(typed)} /></label>
      <datalist id="inventory-tags">{known.filter((k) => !value.some((v) => same(v, k))).map((name) => <option key={name} value={name} />)}</datalist>
      {value.length > 0 && (
        <span style={{ display: 'flex', flexWrap: 'wrap', gap: 6, marginTop: 6 }}>
          {value.map((tag) => (
            <button key={tag} type="button" className="small" aria-label={`Remove tag ${tag}`} onClick={() => onChange(value.filter((t) => t !== tag))}>{tag} ×</button>
          ))}
        </span>
      )}
    </div>
  );
}

export function TagList({ tags }: { tags?: string[] }) {
  if (!tags?.length) return null;
  return <span className="muted small"> · {tags.join(', ')}</span>;
}
