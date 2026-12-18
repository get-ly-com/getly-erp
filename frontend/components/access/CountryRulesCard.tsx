import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { accessApi, CountryRules } from '@/lib/access';

// Owner-only card: "Only allow from these countries", whole company or finance areas.
// Audit mode logs who would be blocked; enforce mode blocks. The owner is never blocked.
export default function CountryRulesCard() {
  const [rules, setRules] = useState<CountryRules | null>(null);
  const [text, setText] = useState('');
  const [scope, setScope] = useState<'all' | 'finance'>('all');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  const load = async () => {
    try {
      const r = await accessApi.countryRules();
      setRules(r);
      setText((r.countries || []).join(', '));
      setScope(r.scope || 'all');
    } catch (e: any) {
      setError(e?.message || 'Could not load country rules');
    }
  };
  useEffect(() => { load(); }, []);

  const save = async (mode: 'audit' | 'enforce') => {
    setBusy(true);
    setError('');
    try {
      const list = text.split(/[\s,]+/).map((s) => s.trim().toUpperCase()).filter(Boolean);
      await accessApi.saveCountryRules(list, mode, scope);
      toast.success(mode === 'enforce' ? 'Country rules switched on' : 'Country rules saved in audit mode');
      await load();
    } catch (e: any) {
      setError(e?.message || 'Could not save');
    } finally {
      setBusy(false);
    }
  };

  if (!rules && !error) return null;
  const on = rules?.mode === 'enforce' && (rules?.countries.length || 0) > 0;

  return (
    <div className="card" style={{ marginTop: 16 }}>
      <h2>Country rules</h2>
      <p className="muted">
        Only allow access from the countries you list, for the whole company or just finance (accounting, banking,
        payroll, billing). Start in audit mode: nobody is blocked and you see who would have been. Owners are never blocked.
      </p>
      <p>
        Status: <strong>{(rules?.countries.length || 0) === 0 ? 'Off' : on ? 'Blocking' : 'Audit only (not blocking)'}</strong>
        {' · '}You are signing in from <strong>{rules?.my_country || 'unknown'}</strong>
      </p>
      <div className="form-grid">
        <label>Allowed countries (two-letter codes)
          <input placeholder="AE, GB" value={text} onChange={(e) => setText(e.target.value)} />
        </label>
        <label>Applies to
          <select value={scope} onChange={(e) => setScope(e.target.value as 'all' | 'finance')}>
            <option value="all">Whole company</option>
            <option value="finance">Finance areas only</option>
          </select>
        </label>
      </div>
      {error && <p className="error" role="alert">{error}</p>}
      <div className="form-actions">
        <button className="ghost" disabled={busy} onClick={() => save('audit')}>Save in audit mode</button>
        <button className="primary" disabled={busy || !text.trim()} onClick={() => save('enforce')}>Save and start blocking</button>
      </div>

      <h3 style={{ marginTop: 16 }}>Last 7 days</h3>
      {(rules?.events || []).length === 0 ? (
        <p className="muted">No one outside the list yet.</p>
      ) : (
        <table className="table">
          <thead><tr><th>Day</th><th>Person</th><th>Country</th><th>Result</th><th>Times</th></tr></thead>
          <tbody>
            {rules!.events!.map((e, i) => (
              <tr key={i}>
                <td>{formatDate(e.day)}</td>
                <td>{e.email || '—'}</td>
                <td>{e.country === '??' ? 'Unknown' : e.country}</td>
                <td>{e.outcome === 'blocked' ? 'Blocked' : 'Would be blocked'}</td>
                <td>{e.hits}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  );
}
