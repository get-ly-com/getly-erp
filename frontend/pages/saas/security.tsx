import Link from 'next/link';
import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/settings.module.css';

// Team and settings > Security: your own two-factor sign-in, the company rule that everyone uses it,
// and (for owners and admins) who has it on, with a reset for someone who lost their phone.

export default function Security() {
  return <AppShell><SecurityApp /></AppShell>;
}

type Status = { role: string; required: boolean; enrolled: boolean; aal: string };
type Member = { user_id: string; email: string; role: string; is_me: boolean; enrolled: boolean; factors: number; since: string | null; last_sign_in: string | null };
type Factor = { id: string; friendly_name?: string; created_at: string };

function SecurityApp() {
  const account = useAccount();
  const manager = !!account?.isManager;
  const [status, setStatus] = useState<Status | null>(null);
  const [factors, setFactors] = useState<Factor[]>([]);
  const [members, setMembers] = useState<Member[] | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const auth = getSupabase().auth;
      const [st, list] = await Promise.all([rpc<Status>('public', 'security_status'), auth.mfa.listFactors()]);
      setStatus(st);
      setFactors(((list.data?.totp || []) as any[]).filter((f) => f.status === 'verified'));
      if (manager) setMembers(await rpc<Member[]>('public', 'security_members'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { load(); }, [manager]);

  const act = (action: () => Promise<unknown>) => run(async () => {
    try {
      await action();
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const removeFactor = (factor: Factor) => {
    const last = factors.length === 1;
    const warn = last && status?.required ? ' Your company asks everyone to use two-factor, so you will be asked to set it up again straight away.' : '';
    if (!window.confirm(`Remove this authenticator?${warn}`)) return;
    act(async () => {
      const { error: e } = await getSupabase().auth.mfa.unenroll({ factorId: factor.id });
      if (e) throw new Error(/aal2/i.test(e.message) ? 'Sign out and back in with your code first, then remove it.' : e.message);
      toast.success('Authenticator removed');
    });
  };

  const setRule = (on: boolean) => act(async () => {
    await rpc('public', 'security_set_mfa_everyone', { p_on: on });
    toast.success(on ? 'Everyone must now use two-factor' : 'Two-factor is now optional', {
      detail: on ? 'People without it are asked to set it up the next time they open Get-ly.' : undefined
    });
  });

  const reset = (member: Member) => {
    if (!window.confirm(`Reset two-factor for ${member.email}? They sign in with their password and set it up again.`)) return;
    act(async () => {
      await rpc('public', 'security_reset_member_mfa', { p_user: member.user_id });
      toast.success('Two-factor reset', { detail: `${member.email} can sign in with their password now` });
    });
  };

  if (!status) {
    return error ? <p className="error">{error}</p> : (
      <div className="stack" role="status" aria-label="Loading security">
        <div className="page-head"><Skeleton width={140} height={28} /></div>
        <div className="card"><Skeleton width="60%" height={14} /><Skeleton width="40%" height={14} /></div>
      </div>
    );
  }

  const withMfa = members?.filter((m) => m.enrolled).length || 0;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Security</h1>
          <p className="muted">Two-factor sign-in: a password plus a 6-digit code from an app on your phone.</p>
        </div>
        <Link className="button" href="/saas/team"><Icon name="settings" size={16} />Team</Link>
      </div>

      {error && <p className="error">{error}</p>}

      <div className="card">
        <div className={s.section}>
          <div className={s.sectionText}>
            <h2>Your two-factor sign-in</h2>
            <p>{factors.length ? 'On. Each time you sign in you type a code from your authenticator app.' : 'Off. Anyone with your password can get in.'}</p>
          </div>
          <ul className={s.list}>
            {factors.map((f) => (
              <li key={f.id} className={s.row}>
                <span className={s.rowText}><strong>{f.friendly_name || 'Authenticator app'}</strong><span>Added {formatDate(f.created_at)}</span></span>
                <span className={s.rowActions}>
                  <span className="badge paid">on</span>
                  <button className="ghost small danger" disabled={busy} onClick={() => removeFactor(f)}>Remove</button>
                </span>
              </li>
            ))}
          </ul>
          <div className="form-actions">
            <Link className={factors.length ? 'button' : 'button primary'} href={`/mfa?mode=enrol&next=${encodeURIComponent('/saas/security')}`}>
              <Icon name="plus" size={16} />{factors.length ? 'Add another phone' : 'Set up two-factor'}
            </Link>
          </div>
        </div>

        <div className={s.section}>
          <div className={s.sectionText}>
            <h2>Company rule</h2>
            <p>
              {status.required ? 'Everyone in this company must use two-factor. People without it are taken to set it up when they next open Get-ly; nobody is shut out.'
                : 'Two-factor is optional here. Turn the rule on to ask everyone to use it.'}
            </p>
          </div>
          {manager ? (
            <div className="form-actions">
              {status.required
                ? <button disabled={busy} onClick={() => setRule(false)}>Make it optional</button>
                : <button className="primary" disabled={busy || !factors.length} onClick={() => setRule(true)}>Everyone must use two-factor</button>}
              {!status.required && !factors.length && <span className="muted small">Set it up for yourself first.</span>}
            </div>
          ) : <p className="muted small">Only owners and admins can change this.</p>}
        </div>

        {manager && members && (
          <div className={s.section}>
            <div className={s.sectionText}>
              <h2>Who has it on</h2>
              <p>{withMfa} of {members.length} {members.length === 1 ? 'person' : 'people'}. If someone loses their phone, reset it here and they set it up again.</p>
            </div>
            <ul className={s.list}>
              {members.map((m) => (
                <li key={m.user_id} className={s.row}>
                  <span className={s.rowText}>
                    <strong>{m.email}{m.is_me && <span className="muted" style={{ fontWeight: 400 }}> (you)</span>}</strong>
                    <span>{m.enrolled ? `On since ${formatDate(m.since)}` : 'Not set up'}{m.last_sign_in ? ` · last signed in ${formatDate(m.last_sign_in)}` : ''}</span>
                  </span>
                  <span className={s.rowActions}>
                    <span className={`badge ${m.enrolled ? 'paid' : status.required ? 'pending' : 'closed'}`}>{m.enrolled ? 'on' : 'off'}</span>
                    <span className={`${s.role} ${s[m.role] || ''}`}>{m.role}</span>
                    {m.enrolled && !m.is_me && (m.role !== 'owner' || status.role === 'owner') && (
                      <button className="ghost small danger" disabled={busy} onClick={() => reset(m)}>Reset</button>
                    )}
                  </span>
                </li>
              ))}
            </ul>
          </div>
        )}
      </div>
    </div>
  );
}
