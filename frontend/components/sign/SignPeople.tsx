import { CSSProperties, useState } from 'react';
import { MAX_PEOPLE, type Person, movePerson } from '@/lib/signLayout';
import { colourOf } from '@/components/sign/SignPages';
import d from '@/styles/docs.module.css';
import s from '@/styles/sign.module.css';

export const newPerson = (role: Person['role'] = 'signer', extra: Partial<Person> = {}): Person =>
  ({ key: crypto.randomUUID(), name: '', email: '', phone: '', role, verify: false, ...extra });

export default function SignPeople({ people, ordered, onChange, onRemove }: {
  people: Person[]; ordered: boolean; onChange: (people: Person[]) => void; onRemove: (key: string) => void;
}) {
  const [dragging, setDragging] = useState(-1);
  const [over, setOver] = useState(-1);
  const signers = people.filter((p) => p.role === 'signer');
  const edit = (key: string, change: Partial<Person>) => onChange(people.map((p) => (p.key === key ? { ...p, ...change } : p)));

  return (
    <>
      <ol className={s.people}>
        {people.map((p, n) => {
          const place = signers.indexOf(p);
          const who = p.name.trim() || `person ${n + 1}`;
          return (
            <li key={p.key} className={`${s.person} ${over === n && dragging !== n ? s.personOver : ''}`} style={{ '--who': place < 0 ? 'var(--border-strong)' : colourOf(place) } as CSSProperties}
              onDragOver={(e) => { if (dragging >= 0) { e.preventDefault(); setOver(n); } }}
              onDrop={(e) => { if (dragging < 0) return; e.preventDefault(); onChange(movePerson(people, dragging, n)); setDragging(-1); setOver(-1); }}>
              <div className={s.personHead}>
                <span className={s.grip} draggable title="Drag to change the order" onDragStart={(e) => { e.dataTransfer.setData('text/plain', who); setDragging(n); }} onDragEnd={() => { setDragging(-1); setOver(-1); }}>
                  {place < 0 ? 'Gets a copy' : ordered ? `Signs ${place + 1} of ${signers.length}` : 'Signs at any time'}
                </span>
                <span className={d.inlineActions}>
                  {n > 0 && <button type="button" className="ghost small" aria-label={`Move ${who} up`} onClick={() => onChange(movePerson(people, n, n - 1))}>↑</button>}
                  {n < people.length - 1 && <button type="button" className="ghost small" aria-label={`Move ${who} down`} onClick={() => onChange(movePerson(people, n, n + 1))}>↓</button>}
                  {people.length > 1 && <button type="button" className="ghost small" aria-label={`Remove ${who}`} onClick={() => onRemove(p.key)}>Remove</button>}
                </span>
              </div>
              <label>Name<input maxLength={120} value={p.name} onChange={(e) => edit(p.key, { name: e.target.value })} /></label>
              <label>Email<input type="email" maxLength={200} value={p.email} onChange={(e) => edit(p.key, { email: e.target.value })} /></label>
              <label>What they do
                <select value={p.role} onChange={(e) => edit(p.key, { role: e.target.value as Person['role'] })}>
                  <option value="signer">Signs</option>
                  <option value="copy">Gets a copy at the end</option>
                </select>
              </label>
              {p.role === 'signer' && <label className={d.check}><input type="checkbox" checked={p.verify} onChange={(e) => edit(p.key, { verify: e.target.checked })} /> Ask for a code sent to their email</label>}
            </li>
          );
        })}
      </ol>
      {people.length < MAX_PEOPLE && <button type="button" onClick={() => onChange([...people, newPerson()])}>Add a person</button>}
    </>
  );
}
