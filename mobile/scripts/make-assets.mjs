// Builds the app icon and splash source images from the website's own logo
// (frontend/public/icons/favicon.svg), then lets @capacitor/assets cut every Android and iOS size.
// Run: npm run assets
import { readFileSync, mkdirSync } from 'node:fs';
import { execSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import sharp from 'sharp';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '..');
const svg = readFileSync(path.resolve(root, '../frontend/public/icons/favicon.svg'), 'utf8');
const out = path.join(root, 'assets');
mkdirSync(out, { recursive: true });

const BRAND = '#5145e5';
// The "G" mark alone, white, no rounded square: used on the adaptive icon and the splash
const mark = svg
  .replace(/<rect[^>]*\/>/, '')
  .replace(/<defs>.*<\/defs>/, '');
const png = (source, size) => sharp(Buffer.from(source), { density: 72 * (size / 64) * 1.2 }).resize(size, size).png().toBuffer();

// Full icon (iOS and older Android): the logo square filling the canvas, corners left to the OS
const square = svg.replace(/rx="15"/, 'rx="0"');
await sharp(await png(square, 1024)).toFile(path.join(out, 'icon-only.png'));

// Adaptive icon: mark inside the 66% safe zone on a transparent layer, plus a brand background
const markPng = await png(mark, 560);
await sharp({ create: { width: 1024, height: 1024, channels: 4, background: { r: 0, g: 0, b: 0, alpha: 0 } } })
  .composite([{ input: markPng, gravity: 'center' }]).png().toFile(path.join(out, 'icon-foreground.png'));
await sharp({ create: { width: 1024, height: 1024, channels: 4, background: BRAND } }).png().toFile(path.join(out, 'icon-background.png'));

// Splash: mark centred on brand colour (same in dark mode so the launch never flashes white)
const splashMark = await png(mark, 640);
for (const name of ['splash.png', 'splash-dark.png']) {
  await sharp({ create: { width: 2732, height: 2732, channels: 4, background: BRAND } })
    .composite([{ input: splashMark, gravity: 'center' }]).png().toFile(path.join(out, name));
}

console.log('Source images written to mobile/assets. Cutting every size…');
execSync(`npx capacitor-assets generate --android --ios --iconBackgroundColor "${BRAND}" --iconBackgroundColorDark "${BRAND}" --splashBackgroundColor "${BRAND}" --splashBackgroundColorDark "${BRAND}"`, { cwd: root, stdio: 'inherit' });
