import { FormEvent, useState } from 'react';
import { useMyRole } from '@/components/admin/RoleArea';
import { RuleTable } from '@/components/shield/ShieldRules';
import type { ShieldActions } from '@/components/shield/ShieldScreen';
import { COUNTRIES, Rule, Settings } from '@/lib/shieldScreen';

export default function ShieldCountries({ settings, rules, actions }: { settings: Settings; rules: Rule[]; actions: ShieldActions }) {
  const [picked, setPicked] = useState<string[]>([]);
  const [find, setFind] = useState('');
  const owner = useMyRole().role === 'owner';
  const only = settings.country_mode === 'allow';
  const listed = new Set(rules.map((r) => r.value));
  const shown = COUNTRIES.filter((c) => !listed.has(c.code) && c.name.toLowerCase().includes(find.trim().toLowerCase()));
  const flip = (code: string) => setPicked((list) => (list.includes(code) ? list.filter((c) => c !== code) : [...list, code]));
  const add = async (e: FormEvent) => {
    e.preventDefault();
    if (await actions.add({ kind: 'country', values: picked })) setPicked([]);
  };

  return (
    <div className="stack">
      <section className="card stack">
        <h2>How the list works</h2>
        <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0, gap: 8 }} disabled={actions.busy || !owner}>
          <legend className="muted small">Choose one</legend>
          <label className="row" style={{ gap: 8 }}><input type="radio" name="country-mode" checked={!only} onChange={() => actions.save({ country_mode: 'block' }, 'The list now blocks countries')} />Block the countries on the list (blacklist)</label>
          <label className="row" style={{ gap: 8 }}><input type="radio" name="country-mode" checked={only} onChange={() => actions.save({ country_mode: 'allow' }, 'Only listed countries get in now')} />Only let in the countries on the list (whitelist)</label>
        </fieldset>
        {only && rules.length === 0 && <p role="status" className="muted">The list is empty, so nobody is blocked by country yet.</p>}
        {(only ? !listed.has('US') : listed.has('US')) && (!only || rules.length > 0) && <p className="muted small">Google mostly checks websites from the United States. With it shut out, your pages can drop out of Google search.</p>}
      </section>
      <form className="card stack" onSubmit={add}>
        <h2>Add countries</h2>
        <label>Find a country<input type="search" value={find} onChange={(e) => setFind(e.target.value)} /></label>
        <div role="group" aria-label="Countries" style={{ maxHeight: 260, overflowY: 'auto', display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(200px, 1fr))', gap: 6 }}>
          {shown.map((c) => <label key={c.code} className="row" style={{ gap: 8 }}><input type="checkbox" checked={picked.includes(c.code)} onChange={() => flip(c.code)} />{c.name}</label>)}
          {shown.length === 0 && <p className="muted">No other country matches.</p>}
        </div>
        <div><button type="submit" className="button primary" disabled={actions.busy || picked.length === 0}>{picked.length ? `Add ${picked.length} to the list` : 'Add to the list'}</button></div>
      </form>
      <section className="card stack">
        <h2>{only ? 'Countries let in' : 'Countries blocked'}</h2>
        <RuleTable rules={rules} actions={actions} empty={{ title: 'No countries on the list', line: 'Pick countries above to add them.' }} />
      </section>
    </div>
  );
}
