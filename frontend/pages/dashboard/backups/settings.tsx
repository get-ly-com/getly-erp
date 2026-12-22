import Link from 'next/link';
import { useState } from 'react';
import AppShell from '@/components/AppShell';
import Frame from '@/components/backups/Frame';
import { call, when, type Overview, type Settings } from '@/components/backups/data';
import FieldError from '@/components/FieldError';
import { toast } from '@/components/Toast';
import { FREQUENCIES } from '@/lib/backups/types';
import useSubmit from '@/lib/useSubmit';
import Careful from '@/components/backups/Careful';

export default function BackupSettings() {
  return (
    <AppShell>
      <Frame title="Schedule and settings" line="How often to back up, what goes in, and how the file is named and protected.">
        {({ data, load, owner }) => <Form key={data.settings ? 'saved' : 'new'} data={data} load={load} owner={owner} />}
      </Frame>
    </AppShell>
  );
}

const DAYS = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const myZone = () => Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC';
const zones = (): string[] => { const all: string[] = (Intl as any).supportedValuesOf?.('timeZone') || []; return all.includes('UTC') ? all : ['UTC', ...all]; };
const START: Settings = { prefix: 'backup', include_data: true, include_files: true, frequency: 'daily', run_time: '02:00', weekday: 1, month_day: 1, timezone: 'UTC', keep_count: 7, next_run_at: null, has_password: false };

function Form({ data, load, owner }: { data: Overview; load: () => void; owner: boolean }) {
  const [s, setS] = useState<Settings>(() => data.settings || { ...START, timezone: myZone() });
  const [change, setChange] = useState<'keep' | 'set' | 'remove'>('keep');
  const [password, setPassword] = useState('');
  const [again, setAgain] = useState('');
  const { busy, run } = useSubmit();
  const set = <K extends keyof Settings>(key: K, value: Settings[K]) => setS((now) => ({ ...now, [key]: value }));
  const problem = change !== 'set' ? '' : password.length < 12 ? 'Use at least 12 characters' : password !== again ? 'The two passwords are different' : '';
  const hourly = ['2h', '4h', '8h', '12h'].includes(s.frequency);

  const save = () => run(async () => {
    try {
      const r = await call<{ next_run_at: string | null }>('settings_save', { p_prefix: s.prefix.trim(), p_include_data: s.include_data, p_include_files: s.include_files, p_frequency: s.frequency, p_run_time: s.run_time,
        p_weekday: s.weekday, p_month_day: s.month_day, p_timezone: s.timezone, p_keep_count: s.keep_count, p_password: change === 'keep' ? null : change === 'remove' ? '' : password });
      toast.success('Saved', { detail: r.next_run_at ? `The next backup is ${when(r.next_run_at)}.` : 'Backups run only when you ask.' });
      setChange('keep'); setPassword(''); setAgain(''); load();
      if (change !== 'keep') setS((now) => ({ ...now, has_password: change === 'set' }));
    } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });

  return (
    <form className="stack" onSubmit={(e) => { e.preventDefault(); if (!problem) save(); }}>
      {!owner && <Careful>Only the company owner can change these.</Careful>}
      <fieldset disabled={busy || !owner} className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
        <section className="card stack" aria-labelledby="b-when">
          <h2 id="b-when">When</h2>
          <div className="form-grid">
            <label>How often<select value={s.frequency} onChange={(e) => set('frequency', e.target.value)}>{FREQUENCIES.map((f) => <option key={f.value} value={f.value}>{f.label}</option>)}</select></label>
            {(s.frequency === 'weekly' || s.frequency === 'fortnightly') && <label>Day<select value={s.weekday} onChange={(e) => set('weekday', Number(e.target.value))}>{DAYS.map((d, i) => <option key={d} value={i + 1}>{d}</option>)}</select></label>}
            {s.frequency === 'monthly' && <label>Day of the month<input type="number" min={1} max={31} value={s.month_day} onChange={(e) => set('month_day', Number(e.target.value))} /></label>}
            {s.frequency !== 'off' && <label>{hourly ? 'Counting from' : 'Time'}<input type="time" required value={s.run_time} onChange={(e) => set('run_time', e.target.value)} /></label>}
            {s.frequency !== 'off' && <label>Time zone<select value={s.timezone} onChange={(e) => set('timezone', e.target.value)}>{[...new Set([s.timezone, ...zones()])].map((z) => <option key={z} value={z}>{z.replace(/_/g, ' ')}</option>)}</select></label>}
          </div>
          {s.frequency === 'monthly' && s.month_day > 28 && <p className="muted">In shorter months it runs on the last day.</p>}
        </section>

        <section className="card stack" aria-labelledby="b-what">
          <h2 id="b-what">What goes in</h2>
          <label className="check"><input type="checkbox" checked={s.include_data} onChange={(e) => set('include_data', e.target.checked)} /> Records: invoices, contacts, stock, people and everything else you have entered</label>
          <label className="check"><input type="checkbox" checked={s.include_files} onChange={(e) => set('include_files', e.target.checked)} /> Uploaded files: documents and pictures, up to 250 MB in one backup</label>
        </section>

        <section className="card stack" aria-labelledby="b-file">
          <h2 id="b-file">The file</h2>
          <div className="form-grid">
            <label>File name starts with<input value={s.prefix} maxLength={40} required pattern="[A-Za-z0-9][A-Za-z0-9_\-]*" title="Letters, numbers, - and _" onChange={(e) => set('prefix', e.target.value)} /></label>
            <label>Backups to keep in each storage<input type="number" min={1} max={60} value={s.keep_count} onChange={(e) => set('keep_count', Number(e.target.value))} /></label>
          </div>
          <p className="muted">Files are named like <code>{s.prefix || 'backup'}-2026-12-22-0200-1a2b3c.zip</code>. When there are more than you keep, the oldest is removed. ErpJoy storage keeps up to 5. Emails stay in your inbox.</p>
        </section>

        <section className="card stack" aria-labelledby="b-lock">
          <h2 id="b-lock">Password for the file</h2>
          <p className="muted">{s.has_password ? 'New backups are protected with a password.' : 'New backups have no password. Set one if they leave ErpJoy, above all by email or FTP.'}</p>
          <div className="form-actions" style={{ justifyContent: 'flex-start' }}>
            <button type="button" onClick={() => setChange(change === 'set' ? 'keep' : 'set')}>{change === 'set' ? 'Leave it as it is' : s.has_password ? 'Change password' : 'Set a password'}</button>
            {s.has_password && change !== 'set' && <button type="button" onClick={() => setChange(change === 'remove' ? 'keep' : 'remove')}>{change === 'remove' ? 'Keep the password' : 'Remove password'}</button>}
          </div>
          {change === 'remove' && <Careful>New backups won’t have a password once you save.</Careful>}
          {change === 'set' && (
            <>
              <div className="form-grid">
                <label>New password<input type="password" autoComplete="new-password" value={password} aria-describedby="b-pass" onChange={(e) => setPassword(e.target.value)} /></label>
                <label>Same password again<input type="password" autoComplete="new-password" value={again} aria-describedby="b-pass" onChange={(e) => setAgain(e.target.value)} /></label>
              </div>
              {password && problem && <FieldError id="b-pass" block>{problem}</FieldError>}
              <Careful>Write this password down somewhere outside ErpJoy. You need it to open a file you downloaded, and nobody can look it up for you. Older backups keep the password they were made with.</Careful>
            </>
          )}
        </section>
        <div className="form-actions"><button type="submit" className="primary" disabled={!!problem || !(s.include_data || s.include_files)}>Save</button></div>
      </fieldset>
      {data.destinations.length === 0 && <Careful>There is nowhere to keep backups yet. <Link href="/dashboard/backups/storage">Add a storage</Link>.</Careful>}
    </form>
  );
}
