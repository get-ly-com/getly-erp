// Resolve hooks so node --test can load lib/*.ts directly: "@/x" -> frontend/x, and
// extensionless relative imports -> ".ts". No dependencies; Node 22.6+ strips the types.
import { existsSync, statSync } from 'node:fs';
import { fileURLToPath, pathToFileURL } from 'node:url';
import path from 'node:path';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const isFile = (f) => { try { return statSync(f).isFile(); } catch { return false; } };
const withExt = (file) => {
  if (isFile(file)) return file;
  for (const ext of ['.ts', '.tsx', '.js', '/index.ts']) if (existsSync(file + ext)) return file + ext;
  return null;
};

export async function resolve(specifier, context, next) {
  // Next has no list of short names in its package file, so plain Node needs the full one
  if (specifier === 'next/server') return next('next/server.js', context);
  let file = null;
  if (specifier.startsWith('@/')) file = withExt(path.join(ROOT, specifier.slice(2)));
  else if ((specifier.startsWith('./') || specifier.startsWith('../')) && context.parentURL?.startsWith('file:') && !path.extname(specifier)) {
    file = withExt(path.resolve(path.dirname(fileURLToPath(context.parentURL)), specifier));
  }
  if (file) return next(pathToFileURL(file).href, context);
  return next(specifier, context);
}
