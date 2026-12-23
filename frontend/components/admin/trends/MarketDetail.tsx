import { FormEvent, useState } from 'react';
import Modal from '@/components/Modal';
import { errorText } from '@/components/admin/AdminKit';
import { CHOICE, type Choice, type Market, PART, PART_KEYS, SIGNAL, day, partText, trendsApi } from '@/lib/platformTrends';
import useSubmit from '@/lib/useSubmit';

const NOTE_MAX = 500;

// Why a country has its score, and what the admins decided about it
export default function MarketDetail({ market: m, onClose, onSaved }: { market: Market; onClose: () => void; onSaved: () => void }) {
  const [choice, setChoice] = useState<Choice | ''>(m.choice || '');
  const [note, setNote] = useState(m.note || '');
  const [failed, setFailed] = useState('');
  const { busy, run } = useSubmit();
  const later = m.parts.law.dates.slice(1, 5);

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      setFailed('');
      try { await trendsApi.choose(m.country, choice, choice ? note : ''); onSaved(); } catch (err) { setFailed(errorText(err)); }
    });
  };

  return (
    <Modal title={m.name} onClose={onClose}>
      <form onSubmit={save}>
        <div className="stack">
          <div>
            <span className={`badge ${SIGNAL[m.signal].badge}`}>{SIGNAL[m.signal].text}</span>{m.score != null && <strong> {m.score} of 100</strong>}
            <p className="muted small" style={{ margin: '4px 0 0' }}>{SIGNAL[m.signal].means}</p>
          </div>
          <div className="table-wrap">
            <table className="table">
              <thead><tr><th scope="col">What we look at</th><th scope="col">What we found</th><th scope="col">Points</th></tr></thead>
              <tbody>
                {PART_KEYS.map((k) => (
                  <tr key={k}>
                    <td style={{ fontWeight: 600 }}>{PART[k]}</td>
                    <td style={{ whiteSpace: 'normal' }}>
                      {partText(m, k)}
                      {k === 'law' && later.map((d) => <span key={d.date + d.who} className="muted small" style={{ display: 'block' }}>Then {day(d.date)}{d.who ? `: ${d.who}` : ''}</span>)}
                    </td>
                    <td>{m.parts[k].points == null ? 'Left out' : `${Math.round(m.parts[k].points as number)} of ${m.parts[k].max}`}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <p className="muted small" style={{ margin: 0 }}>
            Laws come from our {m.checked ? 'checked' : 'unchecked'} country setup. Growth, new companies and size come from the World Bank.
            {m.known < 100 && ' Parts without a full figure are left out, and the score is worked out from the rest.'}
          </p>
          <label>Your decision
            <select value={choice} onChange={(e) => setChoice(e.target.value as Choice | '')}>
              <option value="">None yet</option>
              {(Object.keys(CHOICE) as Choice[]).map((c) => <option key={c} value={c}>{CHOICE[c]}</option>)}
            </select>
          </label>
          {choice && <label>Note
            <textarea rows={2} maxLength={NOTE_MAX} value={note} onChange={(e) => setNote(e.target.value)} />
          </label>}
        </div>
        {failed && <p className="error" role="alert">{failed}</p>}
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Saving' : 'Save decision'}</button>
        </div>
      </form>
    </Modal>
  );
}
