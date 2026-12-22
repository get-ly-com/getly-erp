// Test-only signing pair for the Brazil NF-e tests. Reuses the throwaway
// self-signed certificate already kept in this folder; it protects nothing.
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import type { Signer } from '../../lib/nfe/dsig.ts';

const here = fileURLToPath(new URL('.', import.meta.url));

export function selfSignedForTests(): Signer {
  return {
    certPem: readFileSync(join(here, 'test-only-cert.pem'), 'utf8'),
    keyPem: readFileSync(join(here, 'test-only-key.pem'), 'utf8'),
  };
}
