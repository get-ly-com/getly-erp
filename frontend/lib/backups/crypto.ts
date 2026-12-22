// Server only. Password protection for backup files. The format is OpenSSL's own, so a company can open its
// backup without ErpJoy:  openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -md sha256 -in x.zip.enc -out x.zip
// Changes to the contents are caught by the signed list inside the zip (archive.ts), not by the cipher.
import { createCipheriv, createDecipheriv, pbkdf2, randomBytes } from 'crypto';
import { Transform, type TransformCallback } from 'stream';
import { promisify } from 'util';
import { RouteError } from '../serverDb';

const MAGIC = Buffer.from('Salted__');
const HEADER = 16;
const ROUNDS = 600000;
const derive = promisify(pbkdf2);

async function keyFor(password: string, salt: Buffer) {
  const out = await derive(password, salt, ROUNDS, 48, 'sha256');
  return { key: out.subarray(0, 32), iv: out.subarray(32) };
}

export async function encryptor(password: string): Promise<Transform> {
  const salt = randomBytes(8);
  const { key, iv } = await keyFor(password, salt);
  const cipher = createCipheriv('aes-256-cbc', key, iv);
  let started = false;
  const head = () => { if (started) return []; started = true; return [MAGIC, salt]; };
  return new Transform({
    transform(chunk, _e, done) { done(null, Buffer.concat([...head(), cipher.update(chunk)])); },
    flush(done) { done(null, Buffer.concat([...head(), cipher.final()])); },
  });
}

const wrongPassword = () => new RouteError('That password doesn’t open this backup');

// Opens a protected file, and passes an unprotected zip straight through
export function decryptor(password: string | null): Transform {
  let waiting = Buffer.alloc(0);
  let mode: 'start' | 'plain' | 'cipher' = 'start';
  let decipher: ReturnType<typeof createDecipheriv> | null = null;
  const begin = async () => {
    const start = waiting;
    waiting = Buffer.alloc(0);
    if (!start.subarray(0, 8).equals(MAGIC)) { mode = 'plain'; return start; }
    if (!password) throw new RouteError('This backup is protected. Enter its password.');
    const { key, iv } = await keyFor(password, start.subarray(8, HEADER));
    decipher = createDecipheriv('aes-256-cbc', key, iv);
    mode = 'cipher';
    return decipher.update(start.subarray(HEADER));
  };
  const step = (chunk: Buffer, done: TransformCallback) => {
    if (mode === 'plain') return done(null, chunk);
    if (mode === 'cipher') return done(null, decipher!.update(chunk));
    waiting = Buffer.concat([waiting, chunk]);
    if (waiting.length < HEADER) return done();
    begin().then((out) => done(null, out), done);
  };
  return new Transform({
    transform(chunk: Buffer, _e, done) { step(chunk, done); },
    flush(done) {
      if (mode === 'start') return done(new RouteError('That file isn’t an ErpJoy backup'));
      if (mode === 'plain') return done();
      try { done(null, decipher!.final()); } catch { done(wrongPassword()); }
    },
  });
}
