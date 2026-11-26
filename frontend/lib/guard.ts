// On-premises guard, Get-ly side: verifies a customer box, records events, issues short-lived licences.
// The code key that unlocks the shipped app is sealed to Get-ly's unwrap key at release time and only ever
// re-sealed to the box's one-boot key here, after every check passes. It is never stored anywhere.
import type { NextApiRequest } from 'next';
import { RouteError, clientIp, userClient } from '@/lib/serverDb';
import { serverKey } from '@/lib/zatca/server';
import { LABEL_BOOT, LABEL_RELEASE, checkinBinding, openSealed, sealTo, signObj, verifyObj } from '@/lib/guardCrypto.mjs';
import { verifyReport } from '@/lib/guardSnp.mjs';
import { AMD_CHAINS } from '@/lib/amdRoots';
import { GUARD_RELEASE_PUB } from '@/lib/guardKeys';

const MAX_SKEW_MS = 5 * 60 * 1000;
const ID = /^[a-z0-9-]{8,64}$/;

export type Manifest = {
  install_id: string; customer: string; watermark: string; install_pub: string; wrapped_key: { eph: string; box: string };
  app_hash: string; files: Record<string, string>; guard_url: string; created: string; release_hash: string;
  cvm?: boolean; measurements?: string[];
};

// Chip certificates from AMD's key service, cached in memory and in the database (they never change for a chip + TCB)
const vcekMemo = new Map<string, Buffer>();
async function getVcek(url: string): Promise<Buffer | null> {
  const hit = vcekMemo.get(url);
  if (hit) return hit;
  const cached = await db<string | null>('guard_vcek_get', { p_url: url }).catch(() => null);
  if (cached) { const der = Buffer.from(cached, 'base64'); vcekMemo.set(url, der); return der; }
  const res = await fetch(url, { signal: AbortSignal.timeout(10000) });
  if (res.status === 404) return null;
  if (!res.ok) throw new Error(`AMD key service answered ${res.status}`);
  const der = Buffer.from(await res.arrayBuffer());
  vcekMemo.set(url, der);
  await db('guard_vcek_put', { p_url: url, p_der: der.toString('base64') }).catch(() => {});
  return der;
}

class Refusal { constructor(public reason: string, public action: 'shred' | 'stop') {} }

// Layer 2: a boot inside a confidential VM must prove it with an AMD-signed report made for this check-in
async function attestation(m: Manifest, b: any, ip: string) {
  if (!m.cvm || b.state?.phase !== 'boot') return null;
  if (!b.attest?.report) return new Refusal('attestation_missing', 'stop');
  const expectReportData = checkinBinding({ install_id: m.install_id, nonce: b.nonce, eph_pub: b.eph_pub, fp: b.fp }).toString('hex');
  const report = Buffer.from(String(b.attest.report), 'base64');
  const aux = b.attest.aux ? Buffer.from(String(b.attest.aux), 'base64') : null;
  if (report.length > 4096 || (aux && aux.length > 32768)) return new Refusal('attestation_failed', 'shred');
  const v: any = await verifyReport(report, { chains: AMD_CHAINS, getVcek, expectReportData, aux });
  if (!v.ok) {
    if (/Could not get a chip certificate/.test(v.reason)) throw new RouteError('AMD’s key service is not answering. Try again in a few minutes.', 503);
    await db('guard_event', { p_install: m.install_id, p_layer: 2, p_kind: 'attestation_failed', p_severity: 'critical', p_detail: v, p_ip: ip }).catch(() => {});
    return new Refusal('attestation_failed', 'shred');
  }
  if (m.measurements?.length && !m.measurements.includes(v.measurement)) {
    await db('guard_event', { p_install: m.install_id, p_layer: 2, p_kind: 'measurement_not_approved', p_severity: 'critical', p_detail: v, p_ip: ip }).catch(() => {});
    return new Refusal('measurement_not_approved', 'shred');
  }
  return { measurement: v.measurement, chip_id: v.chip_id, product: v.product, tcb: v.tcb };
}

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
  const now = Date.now();
  const refuse = (reason: string, action: string) => {
    const licence = { install_id: m.install_id, status: reason, action, issued: now, nonce: b.nonce };
    return { licence, licence_sig: signObj(licence, env('GUARD_LICENCE_KEY')) };
  };
  const att = await attestation(m, b, ip);
  if (att instanceof Refusal) return refuse(att.reason, att.action);

  const r = await db<any>('guard_checkin', {
    p_install: m.install_id, p_customer: String(m.customer).slice(0, 200), p_watermark: m.watermark, p_pub: m.install_pub,
    p_release: m.release_hash, p_fp: b.fp, p_ip: ip, p_nonce: b.nonce, p_attest: att
  });
  // Revoked, already shredded, copied to another machine or VM image, or a reused identity: destroy the code copy
  if (!r?.ok) { const reason = String(r?.reason || 'refused'); return refuse(reason, reason === 'replay' ? 'retry' : 'shred'); }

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
