import { rpc, rpcMaybe } from './db';

// The admin team (migration 9400). The database decides what each role may do on every call; this decides what is shown.
export type AdminRole = 'owner' | 'support' | 'billing' | 'technical' | 'viewer';
export type AdminArea = 'overview' | 'companies' | 'help' | 'status' | 'money' | 'technical' | 'audit';
export type Needs = AdminArea | 'owner';
export type MyRole = { role: AdminRole; areas: Partial<Record<AdminArea, 'view' | 'change'>> };

export type TeamPerson = { user_id: string; email: string; role: AdminRole; me: boolean; added_at: string; last_sign_in_at: string | null; two_step: boolean };
export type TeamInvite = { id: string; email: string; role: AdminRole; expires_at: string; ended: boolean };
export type Team = { people: TeamPerson[]; invites: TeamInvite[] };
export type MyInvite = { id: string; email: string; role: AdminRole; expires_at: string };

export const ROLES: Record<AdminRole, { name: string; line: string }> = {
  owner: { name: 'Owner', line: 'Everything, including this team.' },
  support: { name: 'Support', line: 'Helps companies: asks to look inside, signs people out, writes help articles and the status page. Sees problems. Doesn’t see money.' },
  billing: { name: 'Billing', line: 'Contracts, plans, trials and costs. Sees companies. Doesn’t see problems.' },
  technical: { name: 'Technical', line: 'Problems, features, blocking and the status page. Sees companies. Doesn’t see money.' },
  viewer: { name: 'Read only', line: 'Sees companies, money, problems and the audit log. Changes nothing.' }
};
// Nobody is invited straight in as an owner
export const INVITE_ROLES: AdminRole[] = ['support', 'billing', 'technical', 'viewer'];

export const OWNER: MyRole = { role: 'owner', areas: {} };
export const maySee = (me: MyRole, needs: Needs): boolean => me.role === 'owner' || (needs !== 'owner' && !!me.areas[needs]);
export const mayChange = (me: MyRole, needs: Needs): boolean => me.role === 'owner' || (needs !== 'owner' && me.areas[needs] === 'change');

// The signed-in person's role, or null when they are not on the team
export async function loadMyRole(): Promise<MyRole | null> {
  try {
    return await rpcMaybe<MyRole>('public', 'platform_my_role', {}, false);
  } catch (err: any) {
    if (err?.status !== 501) throw err;
    // Database update 9400 isn't in yet: until then everyone on the list has everything, as before
    return (await rpc<boolean>('public', 'platform_admin_me', {}, false)) === true ? OWNER : null;
  }
}

export const codeProblem = (code: string): string | null => (/^\d{6}$/.test(code.replace(/\s+/g, '')) ? null : 'Enter the 6 digits from your authenticator app.');
export const emailProblem = (email: string): string | null => (/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email.trim()) ? null : 'Enter a full email address.');

const call = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);
export const teamApi = {
  team: () => call<Team>('platform_team'),
  invite: (email: string, role: AdminRole) => call<{ id: string; emailed: boolean }>('platform_team_invite', { p_email: email.trim(), p_role: role }),
  cancelInvite: (id: string) => call('platform_team_invite_cancel', { p_id: id }),
  setRole: (user: string, role: AdminRole) => call('platform_team_set_role', { p_user: user, p_role: role }),
  resetTwoStep: (user: string) => call('platform_team_reset_two_step', { p_user: user }),
  remove: (user: string) => call('platform_remove_admin', { p_user: user }),
  myInvite: () => rpcMaybe<MyInvite>('public', 'my_admin_invite', {}, false),
  accept: (id: string) => call('accept_admin_invite', { p_id: id })
};
