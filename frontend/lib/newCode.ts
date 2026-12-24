import { getSupabase } from './supabase';

// Checks a new two-step code for the person who is already signed in. The database then sees a sign-in with a code from
// just now, which it asks for before it changes the admin team.
export async function confirmCode(code: string): Promise<void> {
  const { mfa } = getSupabase().auth;
  const { data, error } = await mfa.listFactors();
  if (error) throw error;
  const factor = (data?.totp || []).find((f) => f.status === 'verified');
  if (!factor) throw new Error('Set up two-step sign-in first.');
  const { error: wrong } = await mfa.challengeAndVerify({ factorId: factor.id, code: code.replace(/\s+/g, '') });
  if (wrong) throw new Error(/invalid|expired/i.test(wrong.message) ? 'That code didn’t match. Try the newest one.' : wrong.message);
}
