import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { Badge, Failed, Loading, PartnersPage, useData } from '@/components/PartnersKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/partners.module.css';

export default function Apps() {
  return <AppShell><AppsApp /></AppShell>;
}

const READY: Record<string, [string, string]> = {
  available: ['new', 'Available'],
  needs_setup: ['due', 'Needs setup'],
  coming_soon: ['scheduled', 'Coming soon']
};

type Filter = 'all' | 'on' | 'available' | 'needs_setup' | 'coming_soon';

function AppsApp() {
  const account = useAccount();
  const manager = !!account?.isManager;
  const canEdit = !!account?.canEdit;
  const { data, error, load } = useData<any[]>('market', 'app_catalogue');
  const [filter, setFilter] = useState<Filter>('all');
  const [noting, setNoting] = useState<any | null>(null);
  const { busy, run } = useSubmit();

  const shown = useMemo(() => (data || []).filter((a) => filter === 'all' || (filter === 'on' ? a.state === 'installed' : a.status === filter)), [data, filter]);
  const line = 'Add-ons and connections for your company. Switch on what you use, and see who set each one up.';
  if (error) return <PartnersPage title="Apps" line={line}><Failed what="Apps" error={error} retry={load} /></PartnersPage>;
  if (!data) return <PartnersPage title="Apps" line={line}><Loading stats={0} columns={3} /></PartnersPage>;

  const act = (fn: string, app: any, done: string, detail?: string) => run(async () => {
    try {
      await rpc('market', fn, { p_key: app.key });
      toast.success(done, { detail });
      await load();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  const counts = {
    all: data.length, on: data.filter((a) => a.state === 'installed').length,
    available: data.filter((a) => a.status === 'available').length, needs_setup: data.filter((a) => a.status === 'needs_setup').length,
    coming_soon: data.filter((a) => a.status === 'coming_soon').length
  };

  return (
    <PartnersPage title="Apps" line={line}>
      <div className={s.filters} role="group" aria-label="Show">
        {([['all', 'All'], ['on', 'Switched on'], ['available', 'Available'], ['needs_setup', 'Needs setup'], ['coming_soon', 'Coming soon']] as [Filter, string][]).map(([key, label]) => (
          <button key={key} type="button" className={`always ${filter === key ? s.on : ''}`} aria-pressed={filter === key} onClick={() => setFilter(key)}>
            {label} <span className="count-pill">{counts[key]}</span>
          </button>
        ))}
      </div>

      <p className="sr-only" role="status" aria-live="polite">{shown.length} apps shown</p>
      {shown.length === 0 ? (
        <div className="card"><EmptyState icon="integrations" title="Nothing switched on yet" line="Pick an app below to get started." action={{ label: 'Show all apps', onClick: () => setFilter('all') }} /></div>
      ) : (
        <div className={s.apps}>
          {shown.map((a) => {
            const on = a.state === 'installed';
            const [tone, label] = READY[a.status];
            return (
              <div key={a.key} className={`card ${s.app} ${on ? s.appOn : ''}`}>
                <div className={s.appHead}>
                  <span className={s.appLogo} aria-hidden>{a.name[0]}</span>
                  <div className={s.appName}>
                    <strong>{a.name}</strong>
                    <span className={s.appMeta}>{a.category}</span>
                  </div>
                  <span style={{ marginLeft: 'auto' }}>{on ? <Badge status="installed" /> : a.state === 'requested' ? <Badge status="requested" /> : <span className={`badge ${tone}`}>{label}</span>}</span>
                </div>
                <p>{a.summary}</p>
                {a.details && <p className="muted">{a.details}</p>}
                {a.needs && <p className={s.appMeta}>Needs: {a.needs}</p>}
                {on && <p className={s.appMeta}>Switched on by {a.installed_by || 'someone'} on {formatDate(a.installed_at)}</p>}
                {a.state === 'removed' && <p className={s.appMeta}>Switched off by {a.removed_by || 'someone'} on {formatDate(a.removed_at)}</p>}
                {a.state === 'requested' && <p className={s.appMeta}>Asked for by {a.requested_by || 'someone'} on {formatDate(a.requested_at)}. We’ll tell you when it’s ready.</p>}
                {a.note && <p className={s.callout}><span>{a.note}</span></p>}
                <div className={s.appFoot}>
                  {a.status !== 'coming_soon' && !on && manager && <button className="small primary" disabled={busy} onClick={() => act('install_app', a, `${a.name} is on`, a.setup_path ? 'Finish setting it up on the next screen' : undefined)}>Switch on</button>}
                  {a.setup_path && (on || a.status !== 'coming_soon') && <Link className="button small always" href={a.setup_path}>{a.setup_label || 'Open'}<Icon name="arrow-right" size={14} /></Link>}
                  {on && canEdit && <button className="small ghost" onClick={() => setNoting(a)}>{a.note ? 'Edit note' : 'Add setup note'}</button>}
                  {on && manager && <button className="small ghost" disabled={busy} onClick={() => act('uninstall_app', a, `${a.name} is off`, 'Anything already set up keeps working until you change it on its own screen')}>Switch off</button>}
                  {a.status === 'coming_soon' && !a.state && canEdit && <button className="small" disabled={busy} onClick={() => act('request_app', a, 'Thanks, noted', `We’ll let you know when ${a.name} is ready`)}>Ask for it</button>}
                </div>
              </div>
            );
          })}
        </div>
      )}
      {!manager && <p className="muted small">Owners and admins switch apps on and off.</p>}
      {noting && <NoteForm app={noting} onClose={() => setNoting(null)} onSaved={load} />}
    </PartnersPage>
  );
}

function NoteForm({ app, onClose, onSaved }: { app: any; onClose: () => void; onSaved: () => void }) {
  const [note, setNote] = useState(app.note || '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('market', 'save_app_note', { p_key: app.key, p_note: note });
        toast.success('Note saved');
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`${app.name} setup note`} onClose={onClose}>
      <form onSubmit={submit}>
        <label style={{ display: 'grid', gap: 6 }}>Note for your team<textarea rows={4} maxLength={1000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Who looks after it, which account it uses, anything to remember. No passwords or keys." /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save note</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
