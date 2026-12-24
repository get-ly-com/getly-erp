import { FormEvent, useCallback, useEffect, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import Skeleton from '@/components/Skeleton';
import TempAccessActivity from '@/components/TempAccessActivity';
import TempAccessForm from '@/components/TempAccessForm';
import TempAccessList from '@/components/TempAccessList';
import { toast } from '@/components/Toast';
import { platformApi } from '@/lib/platform';
import { PlatformOverview, Settings, TempLink, isOpen, platformTempApi } from '@/lib/tempAccess';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';
import s from '@/styles/tempAccess.module.css';

// Platform admin, "Temporary access": every company's links in one place, the limits, and asking a company for access.
// ErpJoy staff never let themselves in: a link they ask for stays off until that company approves it.
export default function PlatformTempAccess() {
  const [data, setData] = useState<PlatformOverview | null>(null);
  const [error, setError] = useState('');
  const [query, setQuery] = useState('');
  const [all, setAll] = useState(false);
  const [now, setNow] = useState(() => Date.now());
  const [logOf, setLogOf] = useState<TempLink | null>(null);
  const [asking, setAsking] = useState(false);
  const [limits, setLimits] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await platformTempApi.overview(query.trim(), all ? 'all' : 'open')); setNow(Date.now()); setError(''); } catch (err: any) { setError(err.message); }
  }, [query, all]);
  useEffect(() => { const t = setTimeout(load, 250); return () => clearTimeout(t); }, [load]);

  const end = async (l: TempLink) => {
    if (!(await confirmDialog(`End access for ${l.name} at ${l.company}? They are signed out straight away.`, { confirmLabel: 'End access' }))) return;
    run(async () => {
      try { await platformTempApi.revoke(l.id); toast.success('Access ended'); await load(); } catch (err: any) { toast.error('That did not work', { detail: err.message }); }
    });
  };

  if (error && !data) return <ErrorNotice title="Temporary access didn't load" message={error} onRetry={load} />;
  if (!data) return <Skeleton width="100%" height={200} />;
  const { counts } = data;

  return (
    <div className="stack">
      <div className={a.kpis}>
        <div className={a.kpi}><strong>{counts.active}</strong><span>Active links</span></div>
        <div className={a.kpi}><strong>{counts.pending}</strong><span>Waiting for a company</span></div>
        <div className={a.kpi}><strong>{counts.opened_7d}</strong><span>Used in 7 days</span></div>
        <div className={a.kpi}><strong>{counts.no_pin}</strong><span>Active without a PIN</span></div>
      </div>
      {!data.settings.enabled && <p className={s.warn} role="status">Temporary access is switched off for every company. No link works.</p>}
      <div className={s.row}>
        <input type="search" aria-label="Search links" placeholder="Search company or name" value={query} onChange={(e) => setQuery(e.target.value)} style={{ flex: '1 1 220px', width: 'auto' }} />
        <label className={s.row}><input type="checkbox" checked={all} onChange={(e) => setAll(e.target.checked)} /> Include ended</label>
        <button onClick={() => setLimits(true)}>Rules and limits</button>
        <button className="primary" disabled={!data.settings.enabled} onClick={() => setAsking(true)}>Ask a company for access</button>
      </div>
      {error && <p className="error" role="alert">{error}</p>}
      {data.links.length ? (
        <TempAccessList links={data.links} areas={data.areas} now={now} actions={(l) => (
          <>
            <button className="small look" onClick={() => setLogOf(l)}>Activity</button>
            {isOpen(l) && <button className="small danger" disabled={busy} onClick={() => end(l)}>End access</button>}
          </>
        )} />
      ) : <EmptyState icon="partners" title={query ? 'Nothing matches' : 'No temporary links'} line="Links that companies make show up here." compact />}

      {logOf && <TempAccessActivity link={logOf} areas={data.areas} load={platformTempApi.activity} onClose={() => setLogOf(null)} />}
      {asking && <AskCompany data={data} onClose={() => { setAsking(false); load(); }} />}
      {limits && <RulesForm settings={data.settings} onClose={() => { setLimits(false); load(); }} />}
    </div>
  );
}

function AskCompany({ data, onClose }: { data: PlatformOverview; onClose: () => void }) {
  const [query, setQuery] = useState('');
  const [found, setFound] = useState<{ id: string; name: string }[]>([]);
  const [company, setCompany] = useState<{ id: string; name: string } | null>(null);
  useEffect(() => {
    if (query.trim().length < 2) { setFound([]); return; }
    let live = true;
    const t = setTimeout(() => {
      platformApi.companies(query.trim()).then((r) => { if (live) setFound((r || []).slice(0, 8)); }, (err) => toast.error(err.message));
    }, 250);
    return () => { live = false; clearTimeout(t); };
  }, [query]);

  if (company) {
    return <TempAccessForm title={`Ask ${company.name} for access`} areas={data.areas} limits={data.settings} forCompany={company.name}
      onSave={(v) => platformTempApi.request(company.id, v)} onClose={onClose} />;
  }
  return (
    <Modal title="Which company?" onClose={onClose}>
      <div className={s.form}>
        <label><span>Company name</span><input autoFocus type="search" value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Type at least 2 letters" /></label>
        {found.length > 0 && <div className={a.roleList}>{found.map((c) => <button key={c.id} type="button" className={a.roleItem} onClick={() => setCompany({ id: c.id, name: c.name })}>{c.name}</button>)}</div>}
      </div>
    </Modal>
  );
}

const NUMBERS: [keyof Settings, string, number, number][] = [
  ['max_days', 'Longest link, in days', 1, 365], ['max_links', 'Links at a time', 1, 500],
  ['free_max_days', 'Free plan: longest link, in days', 1, 365], ['free_max_links', 'Free plan: links at a time', 0, 500]
];
const SWITCHES: [keyof Settings, string, string][] = [
  ['enabled', 'Temporary access is on', 'Switching this off pauses every link at every company at once.'],
  ['allow_edit', 'Allow links that can edit', 'Off means new links are look only.'],
  ['pin_required', 'Every new link needs a PIN', 'Links already made keep working.']
];

function RulesForm({ settings, onClose }: { settings: Settings; onClose: () => void }) {
  const [v, setV] = useState(settings);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await platformTempApi.settings(v); toast.success('Rules saved'); onClose(); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Rules and limits for every company" onClose={onClose}>
      <form className={s.form} onSubmit={save}>
        {SWITCHES.map(([key, label, line]) => (
          <div key={key}>
            <label className={s.row}><input type="checkbox" checked={v[key] as boolean} onChange={(e) => setV({ ...v, [key]: e.target.checked })} /> {label}</label>
            <span className="muted small">{line}</span>
          </div>
        ))}
        {NUMBERS.map(([key, label, min, max]) => (
          <label key={key}><span>{label}</span><input type="number" required min={min} max={max} value={v[key] as number} onChange={(e) => setV({ ...v, [key]: Number(e.target.value) })} /></label>
        ))}
        {error && <p className="error" role="alert">{error}</p>}
        <div className="form-actions" style={{ marginTop: 0 }}><button type="submit" className="primary" disabled={busy}>Save</button><button type="button" className="ghost" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
