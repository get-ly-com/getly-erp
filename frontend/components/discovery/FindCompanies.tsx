import { useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { wanted } from '@/lib/discoveryFinder';
import type { Segment } from './types';

// One box: say who you want, or paste a good customer's website to find companies like it
export default function FindCompanies({ segments, busy, searching, onFind }: {
  segments: Segment[]; busy: boolean; searching: boolean; onFind: (ask: string, segment: string | null) => void;
}) {
  const [text, setText] = useState('');
  const [segment, setSegment] = useState('');
  const similar = text.trim() !== '' && wanted(text).kind === 'similar';
  const usable = segments.filter((s) => s.id && s.active);
  return (
    <Card title="Find companies">
      <form className="stack" style={{ gap: 12 }} onSubmit={(e) => { e.preventDefault(); onFind(text, segment || null); }}>
        <label>Who are you looking for?
          <textarea rows={2} maxLength={500} value={text} onChange={(e) => setText(e.target.value)}
            placeholder={segment ? 'Leave empty for the whole segment, or narrow it down: only in Sharjah' : 'Dental clinics in Dubai with two or more branches. Or paste a good customer’s website, like acme.com'} />
        </label>
        <div className="form-actions" style={{ marginTop: 0 }}>
          {usable.length > 0 && (
            <select aria-label="Segment" value={segment} style={{ width: 'auto' }} onChange={(e) => setSegment(e.target.value)}>
              <option value="">No segment</option>
              {usable.map((s) => <option key={s.id} value={s.id || ''}>{s.name}</option>)}
            </select>
          )}
          <button className="primary" type="submit" disabled={busy || (!text.trim() && !segment)}>
            {searching ? 'Searching…' : similar ? 'Find similar companies' : 'Find companies'}
          </button>
          <span className="muted small">Up to 10 at a time, within your search and spend limits.</span>
        </div>
      </form>
    </Card>
  );
}
