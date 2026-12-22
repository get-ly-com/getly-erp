import type { NextApiRequest, NextApiResponse } from 'next';
import { overLimit, tokenOf, userClient } from './serverDb';

// Server only: passes one Company API call to the database, which checks the key, its rights and its own companies.
export type ApiAction = 'list' | 'get' | 'create' | 'update';
export const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const plainObject = (v: unknown): v is Record<string, unknown> => Boolean(v) && typeof v === 'object' && !Array.isArray(v);

export async function companiesCall(req: NextApiRequest, res: NextApiResponse, action: ApiAction, id: string | null) {
  res.setHeader('Cache-Control', 'no-store');
  // Slows down anyone trying keys; a working key has its own limit in the database
  if (await overLimit(req, res, 'companies-api', 120)) return;
  const key = tokenOf(req);
  if (!key) return res.status(401).json({ error: 'Send your API key as Authorization: Bearer <key>' });
  if (id !== null && !UUID.test(id)) return res.status(404).json({ error: 'There is no company with that id made by this key' });
  const writes = action === 'create' || action === 'update';
  if (writes && !plainObject(req.body)) return res.status(400).json({ error: 'Send a JSON object' });
  const { data, error } = await userClient('').rpc('companies_api', { p_key: key, p_action: action, p_id: id, p_body: writes ? req.body : {} });
  if (error) {
    console.error('Company API failed:', error.code, error.message);
    return res.status(500).json({ error: 'Something went wrong. Nothing was changed. Try again.' });
  }
  const answer = data as { status: number; body?: unknown; error?: string };
  return res.status(answer.status).json(answer.error ? { error: answer.error } : answer.body);
}
