import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ShopNav from '@/components/ShopNav';
import { toast } from '@/components/Toast';
import { LoadState } from '@/components/SectorKit';
import { rpc } from '@/lib/db';
import { count } from '@/lib/format';
import { delayLabel } from '@/lib/msgClient';
import { FEATURE_INFO, PosIndustry, PosProfile, featureTitle, parseFeatures } from '@/lib/posIndustry';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

export default function ShopPosIndustry() {
  return <AppShell><PosIndustryApp /></AppShell>;
}

const SECTORS = ['Food and grocery', 'Food service', 'Health and beauty', 'Fashion', 'Home and garden', 'Electronics and tech', 'Auto and transport', 'Hobby and leisure', 'Services and specialty'];
const MAX_KEYS = 12;
const codeOf = (token: string) => String(token || '').split(':')[0];

type Draft = { off: string[]; keys: string[]; note: string; install: boolean };

function PosIndustryApp() {
  const [list, setList] = useState<PosIndustry[] | null>(null);
  const [profile, setProfile] = useState<PosProfile | null>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [sector, setSector] = useState('');
  const [picked, setPicked] = useState<string>('');
  const [savedAt, setSavedAt] = useState(0);
  const panel = useRef<HTMLElement>(null);

  const load = useCallback(async () => {
    try {
      const [industries, current] = await Promise.all([
        rpc<PosIndustry[]>('commerce', 'pos_industry_list', {}, false),
        rpc<PosProfile>('commerce', 'pos_profile_get')
      ]);
      setList(industries || []);
      setProfile(current);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const sectors = useMemo(() => {
    const found = Array.from(new Set((list || []).map((i) => i.sector)));
    return [...SECTORS.filter((x) => found.includes(x)), ...found.filter((x) => !SECTORS.includes(x))];
  }, [list]);

  const shown = useMemo(() => {
    const term = q.trim().toLowerCase();
    return (list || [])
      .filter((i) => !sector || i.sector === sector)
      .filter((i) => !term || i.name.toLowerCase().includes(term) || i.sector.toLowerCase().includes(term)
        || parseFeatures(i.features).some((f) => featureTitle(f).toLowerCase().includes(term)))
      .sort((a, b) => (a.sort ?? 0) - (b.sort ?? 0) || a.name.localeCompare(b.name));
  }, [list, q, sector]);

  const grouped = useMemo(() => {
    const order = sector ? [sector] : sectors;
    return order.map((name) => ({ name, items: shown.filter((i) => i.sector === name) })).filter((g) => g.items.length > 0);
  }, [shown, sectors, sector]);

  const current = profile?.industry || null;
  const selected = (list || []).find((i) => i.code === picked) || null;
  const canEdit = !!profile?.can_edit;

  const choose = (code: string) => {
    setPicked(code);
    setSavedAt(0);
    setTimeout(() => panel.current?.scrollIntoView({ behavior: 'smooth', block: 'start' }), 0);
  };

  const head = (
    <div className="page-head">
      <div>
        <h1>Till setup by industry</h1>
        <p className="muted">Pick the kind of business you run. The register then switches on the right tools, quick keys and follow-up messages for it. You can turn any of them off.</p>
      </div>
      <Link href="/dashboard/shop/register" className="button">Open the register</Link>
    </div>
  );

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <LoadState error={error} data={list && profile} reload={load} what="Industries">
        {list && profile && <>
          <section className="card">
            <h2 className={s.title}>Your till is set up for <span className="muted small">{canEdit ? '' : 'Only an owner or admin can change this'}</span></h2>
            {current ? (
              <div className="stack">
                <p style={{ margin: 0 }}><strong>{current.name}</strong> <span className="muted">· {current.sector}</span></p>
                <div className={s.quick}>
                  {parseFeatures(profile.features || current.features).map((f) => (
                    <span key={f.code} className="badge info">{featureTitle(f)}</span>
                  ))}
                </div>
                <p className="muted small" style={{ margin: 0 }}>
                  {count((profile.quick_keys || []).length)} quick {(profile.quick_keys || []).length === 1 ? 'key' : 'keys'}
                  {' · '}{count(profile.followups_installed)} follow-up {profile.followups_installed === 1 ? 'message' : 'messages'} set up
                  {(profile.features_off || []).length > 0 && <> · {count((profile.features_off || []).length)} turned off</>}
                  {Number(profile.open_tickets) > 0 && <> · <Link href="/dashboard/shop/tickets">{count(profile.open_tickets)} open {profile.open_tickets === 1 ? 'ticket' : 'tickets'}</Link></>}
                  {Number(profile.rentals_out) > 0 && <> · <Link href="/dashboard/shop/tickets">{count(profile.rentals_out)} {profile.rentals_out === 1 ? 'rental' : 'rentals'} out</Link></>}
                </p>
                <div><button type="button" className="small" onClick={() => choose(current.code)}>{canEdit ? 'Change settings' : 'See settings'}</button></div>
              </div>
            ) : (
              <EmptyState compact icon="inbox" title="No industry chosen yet"
                line={canEdit ? 'Pick your kind of business below. The register works the same until you do.' : 'An owner or admin can pick the kind of business below.'} />
            )}
          </section>

          {selected && (
            <section ref={panel} style={{ scrollMarginTop: 80 }}>
              <IndustryPanel
                key={selected.code + savedAt}
                industry={selected}
                profile={profile}
                canEdit={canEdit}
                justSaved={savedAt > 0}
                onClose={() => { setPicked(''); setSavedAt(0); }}
                onSaved={(p) => { setProfile(p); setSavedAt(Date.now()); }}
              />
            </section>
          )}

          <section className="card stack">
            <div className="form-grid">
              <label>Search<input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="e.g. bakery, phone repair, tailor" /></label>
              <label>Type of business
                <select value={sector} onChange={(e) => setSector(e.target.value)}>
                  <option value="">All {count(list.length)} industries</option>
                  {sectors.map((x) => <option key={x} value={x}>{x} ({count(list.filter((i) => i.sector === x).length)})</option>)}
                </select>
              </label>
            </div>
            {grouped.length === 0 ? (
              <EmptyState compact icon="search" title="No industry matches" line="Try a shorter word, or pick All industries."
                action={{ label: 'Clear search', onClick: () => { setQ(''); setSector(''); } }} />
            ) : grouped.map((g) => (
              <div key={g.name}>
                <h3 className={s.section}>{g.name} <span className="muted small">{count(g.items.length)}</span></h3>
                <div className={s.tiles} style={{ gridTemplateColumns: 'repeat(auto-fill, minmax(220px, 1fr))' }}>
                  {g.items.map((i) => {
                    const feats = parseFeatures(i.features);
                    const isCurrent = current?.code === i.code;
                    return (
                      <button key={i.code} type="button" className={`${s.tile} always`} onClick={() => choose(i.code)}
                        aria-pressed={picked === i.code}
                        style={picked === i.code ? { borderColor: 'var(--accent)', boxShadow: 'var(--shadow-md)' } : undefined}>
                        <strong>{i.name}{isCurrent && <> <span className="badge active">Current</span></>}</strong>
                        <small>
                          {feats.length === 0 ? 'Standard till' : feats.slice(0, 3).map((f) => FEATURE_INFO[f.code]?.label || f.code).join(' · ')}
                          {feats.length > 3 && ` · +${count(feats.length - 3)} more`}
                        </small>
                      </button>
                    );
                  })}
                </div>
              </div>
            ))}
          </section>
        </>}
      </LoadState>
    </div>
  );
}

function IndustryPanel({ industry, profile, canEdit, justSaved, onClose, onSaved }: {
  industry: PosIndustry; profile: PosProfile; canEdit: boolean; justSaved: boolean; onClose: () => void; onSaved: (p: PosProfile) => void;
}) {
  const isCurrent = profile.industry?.code === industry.code;
  const [draft, setDraft] = useState<Draft>(() => ({
    off: isCurrent ? (profile.features_off || []).map(codeOf) : [],
    keys: (isCurrent && profile.quick_keys ? profile.quick_keys : industry.quick_keys || []).slice(0, MAX_KEYS),
    note: (isCurrent ? profile.receipt_note : industry.receipt_note) || '',
    install: true
  }));
  const [newKey, setNewKey] = useState('');
  const [problem, setProblem] = useState('');
  const [saveFailed, setSaveFailed] = useState(false);
  const { busy, run } = useSubmit();
  const features = parseFeatures(industry.features);
  const followups = industry.followup_details || [];
  const switching = !!profile.industry && !isCurrent;

  const toggle = (code: string, on: boolean) => setDraft((d) => ({ ...d, off: on ? d.off.filter((c) => c !== code) : [...d.off.filter((c) => c !== code), code] }));
  const addKey = (e: FormEvent) => {
    e.preventDefault();
    const name = newKey.trim();
    if (!name) return;
    if (draft.keys.length >= MAX_KEYS) { setSaveFailed(false); setProblem(`You can have up to ${MAX_KEYS} quick keys. Remove one first.`); return; }
    if (draft.keys.some((k) => k.toLowerCase() === name.toLowerCase())) { setNewKey(''); return; }
    setDraft((d) => ({ ...d, keys: [...d.keys, name] }));
    setNewKey('');
    setProblem('');
  };
  const removeKey = (key: string) => setDraft((d) => ({ ...d, keys: d.keys.filter((k) => k !== key) }));

  const save = () => run(async () => {
    setProblem('');
    setSaveFailed(false);
    try {
      const result = await rpc<PosProfile>('commerce', 'pos_profile_set', {
        p_code: industry.code,
        p_features_off: draft.off,
        p_quick_keys: draft.keys.slice(0, MAX_KEYS),
        p_receipt_note: draft.note,
        p_install_followups: draft.install && followups.length > 0
      });
      onSaved(result);
      toast.success(`Till set up for ${industry.name}`, {
        detail: draft.install && followups.length > 0
          ? `${result?.followups_installed ?? followups.length} follow-up messages are ready`
          : 'The register now uses these settings'
      });
    } catch (err: any) {
      setProblem(err.message);
      setSaveFailed(true);
    }
  });

  return (
    <div className="card stack">
      <div className="page-head">
        <div>
          <h2 style={{ margin: 0 }}>{industry.name}</h2>
          <p className="muted small" style={{ margin: 0 }}>{industry.sector}{isCurrent ? ' · your current setup' : ''}</p>
        </div>
        <button type="button" className="small" onClick={onClose}>Close</button>
      </div>

      {justSaved && (
        <p className="notice" role="status" style={{ margin: 0 }}>
          Saved. <Link href="/dashboard/shop/register">Open the register</Link> to see the new quick keys and tools, or <Link href="/dashboard/setup/messages">check the messages in Setup → Messages</Link>.
        </p>
      )}
      {!canEdit && <p className="muted small" style={{ margin: 0 }}>You can look, but only an owner or admin can change the till setup.</p>}

      <fieldset disabled={!canEdit || busy} style={{ border: 0, padding: 0, margin: 0 }} className="stack">
        <div>
          <h3 className={s.title}>What the till does <span className="muted small">Untick anything you don&rsquo;t want</span></h3>
          {features.length === 0 ? <p className="muted small" style={{ margin: 0 }}>This industry uses the standard till with no extra tools.</p> : (
            <ul className={s.rows}>
              {features.map((f) => {
                const info = FEATURE_INFO[f.code];
                const on = !draft.off.includes(f.code);
                return (
                  <li key={f.code}>
                    <span>
                      <strong style={{ fontWeight: 600 }}>{featureTitle(f)}</strong>
                      {info?.hint && <span className="muted small" style={{ display: 'block' }}>{info.hint}</span>}
                      {info?.href && <Link href={info.href} className="small">Open {info.label.toLowerCase()} &rarr;</Link>}
                    </span>
                    <label className={s.inlineCheck} style={{ flex: 'none' }}>
                      <input type="checkbox" checked={on} onChange={(e) => toggle(f.code, e.target.checked)} aria-label={`${featureTitle(f)} on`} /> {on ? 'On' : 'Off'}
                    </label>
                  </li>
                );
              })}
            </ul>
          )}
        </div>

        <div>
          <h3 className={s.title}>Quick keys <span className="muted small">{count(draft.keys.length)} of {count(MAX_KEYS)}</span></h3>
          <p className="muted small" style={{ marginTop: 0 }}>Buttons at the top of the register for the things you sell most. They match products by name.</p>
          {draft.keys.length === 0 ? <p className="muted small">No quick keys yet.</p> : (
            <div className={s.quick}>
              {draft.keys.map((k) => (
                <button key={k} type="button" className="small always" onClick={() => removeKey(k)} aria-label={`Remove quick key ${k}`} disabled={!canEdit}>
                  {k} <span aria-hidden="true">&times;</span>
                </button>
              ))}
            </div>
          )}
          {canEdit && (
            <form onSubmit={addKey} className={s.searchRow} style={{ marginTop: 8, maxWidth: 420 }}>
              <input value={newKey} onChange={(e) => setNewKey(e.target.value)} maxLength={40} placeholder="Add a quick key" aria-label="New quick key" disabled={draft.keys.length >= MAX_KEYS || busy} />
              <button type="submit" disabled={!newKey.trim() || draft.keys.length >= MAX_KEYS || busy}>Add</button>
            </form>
          )}
        </div>

        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Note at the bottom of each receipt
            <textarea rows={2} maxLength={300} value={draft.note} onChange={(e) => setDraft({ ...draft, note: e.target.value })} placeholder="e.g. Thank you for shopping with us" />
          </label>
          <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>
            Usual return window for this industry: {industry.return_days ? `${count(industry.return_days)} ${industry.return_days === 1 ? 'day' : 'days'}` : 'no returns'}. Your own return rules are set under <Link href="/dashboard/shop/returns">Returns</Link>.
          </p>
        </div>

        <div>
          <h3 className={s.title}>Follow-up messages <span className="muted small">{count(followups.length)}</span></h3>
          {followups.length === 0 ? <p className="muted small" style={{ margin: 0 }}>This industry has no follow-up messages.</p> : (
            <>
              <ul className={s.rows}>
                {followups.map((m) => (
                  <li key={m.key} style={{ alignItems: 'flex-start' }}>
                    <span style={{ whiteSpace: 'normal' }}>
                      <strong style={{ fontWeight: 600 }}>{m.name}</strong>
                      <span className="muted small" style={{ display: 'block' }}>{m.sms_body}</span>
                    </span>
                    <span className="badge info" style={{ flex: 'none' }}>{delayLabel(m.delay_minutes)}</span>
                  </li>
                ))}
              </ul>
              <label className={s.inlineCheck} style={{ marginTop: 8 }}>
                <input type="checkbox" checked={draft.install} onChange={(e) => setDraft({ ...draft, install: e.target.checked })} />
                Set these up as SMS messages (you can add WhatsApp or email in Setup → Messages)
              </label>
            </>
          )}
          {switching && (
            <p className="muted small" style={{ marginBottom: 0 }}>
              Changing from {profile.industry?.name} replaces its follow-up messages with these, unless you edited them yourself. Edited messages are kept.
            </p>
          )}
        </div>
      </fieldset>

      <ErrorNotice title={saveFailed ? 'The till setup didn’t save' : undefined} message={problem} onRetry={saveFailed ? save : undefined} />
      {canEdit && (
        <div className="form-actions">
          <button type="button" className="primary" disabled={busy} onClick={save}>{isCurrent ? 'Save changes' : `Use ${industry.name}`}</button>
          <button type="button" onClick={onClose} disabled={busy}>Cancel</button>
        </div>
      )}
    </div>
  );
}
