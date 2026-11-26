// On-premises guard, Get-ly side: verifies a customer box, records events, issues short-lived licences.
// The code key that unlocks the shipped app is sealed to Get-ly's unwrap key at release time and only ever
// re-sealed to the box's one-boot key here, after every check passes. It is never stored anywhere.
import type { NextApiRequest } from 'next';
import { RouteError, clientIp, userClient } from '@/lib/serverDb';
import { serverKey } from '@/lib/zatca/server';
import { LABEL_BOOT, LABEL_RELEASE, openSealed, sealTo, signObj, verifyObj } from '@/lib/guardCrypto.mjs';
import { GUARD_RELEASE_PUB } from '@/lib/guardKeys';

const MAX_SKEW_MS = 5 * 60 * 1000;
const ID = /^[a-z0-9-]{8,64}$/;

export type Manifest = {
  install_id: string; customer: string; watermark: string; install_pub: string; wrapped_key: { eph: string; box: string };
  app_hash: string; files: Record<string, string>; guard_url: string; created: string; release_hash: string;
};

const env = (name: string) => {
  const v = (process.env[name] || '').replace(/\\n/g, '\n').trim();
  if (!v) throw new RouteError('Guard isn’t switched on for this server yet', 503);
  return v;
};

async function db<T>(name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await userClient('').rpc(name, { p_key: serverKey(), ...args });
  if (error) throw new RouteError(error.message || 'Guard database call failed', error.code === '42501' ? 403 : 500);
  return data as T;
}

const freshEnough = (ts: unknown) => typeof ts === 'number' && Math.abs(Date.now() - ts) < MAX_SKEW_MS;

export function readManifest(body: any): Manifest {
  const m = body?.manifest as Manifest;
  if (!m || !ID.test(String(m.install_id || '')) || !verifyObj(m, body.manifest_sig, GUARD_RELEASE_PUB)) {
    throw new RouteError('Not a Get-ly release', 403);
  }
  return m;
}

export async function checkin(req: NextApiRequest) {
  const b = req.body || {};
  const m = readManifest(b);
  const signed = { install_id: m.install_id, fp: b.fp, eph_pub: b.eph_pub, ts: b.ts, nonce: b.nonce, state: b.state, release_hash: m.release_hash };
  if (!verifyObj(signed, b.sig, m.install_pub)) throw new RouteError('Bad signature', 403);
  if (!freshEnough(b.ts)) throw new RouteError('Clock is off by more than 5 minutes', 400);
  if (typeof b.fp !== 'string' || b.fp.length !== 64 || typeof b.nonce !== 'string' || b.nonce.length < 16) throw new RouteError('Bad check-in', 400);

  const ip = clientIp(req);
  const r = await db<any>('guard_checkin', {
    p_install: m.install_id, p_customer: String(m.customer).slice(0, 200), p_watermark: m.watermark, p_pub: m.install_pub,
    p_release: m.release_hash, p_fp: b.fp, p_ip: ip, p_nonce: b.nonce
  });

  const now = Date.now();
  if (!r?.ok) {
    // Revoked, already shredded, copied to another machine or a reused identity: tell the box to destroy its code copy
    const reason = String(r?.reason || 'refused');
    const licence = { install_id: m.install_id, status: reason, action: reason === 'replay' ? 'retry' : 'shred', issued: now, nonce: b.nonce };
    return { licence, licence_sig: signObj(licence, env('GUARD_LICENCE_KEY')) };
  }

  const licence = {
    install_id: m.install_id, status: 'active', action: 'run', issued: now, nonce: b.nonce, fp: b.fp,
    exp: now + Number(r.grace_hours || 72) * 3600_000, checkin_minutes: Number(r.checkin_minutes || 60)
  };
  const out: Record<string, unknown> = { licence, licence_sig: signObj(licence, env('GUARD_LICENCE_KEY')) };
  if (b.state?.phase === 'boot') {
    const codeKey = openSealed(env('GUARD_UNWRAP_KEY'), m.wrapped_key, LABEL_RELEASE);
    try { out.key_box = sealTo(b.eph_pub, codeKey, LABEL_BOOT); } finally { codeKey.fill(0); }
  }
  return out;
}

const LEVELS = new Set(['info', 'warn', 'high', 'critical']);

export async function event(req: NextApiRequest) {
  const b = req.body || {};
  if (!ID.test(String(b.install_id || ''))) throw new RouteError('Bad event', 400);
  const pub = await db<string | null>('guard_install_pub', { p_install: b.install_id });
  if (!pub) throw new RouteError('Not found', 404);
  const signed = { install_id: b.install_id, layer: b.layer, kind: b.kind, severity: b.severity, detail: b.detail, ts: b.ts, nonce: b.nonce };
  if (!verifyObj(signed, b.sig, pub)) throw new RouteError('Bad signature', 403);
  if (!freshEnough(b.ts)) throw new RouteError('Clock is off by more than 5 minutes', 400);
  if (!LEVELS.has(b.severity) || !Number.isInteger(b.layer) || typeof b.kind !== 'string') throw new RouteError('Bad event', 400);
  const detail = b.detail && typeof b.detail === 'object' ? b.detail : {};
  if (JSON.stringify(detail).length > 4000) throw new RouteError('Detail too large', 400);
  await db('guard_event', { p_install: b.install_id, p_layer: b.layer, p_kind: b.kind, p_severity: b.severity, p_detail: detail, p_ip: clientIp(req) });
  return { ok: true };
}
