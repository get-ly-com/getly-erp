// Server only: SCORM package helpers (manifest, content types, the file cookie)

export const SCORM_BUCKET = 'scorm';
export const SCORM_COOKIE = 'getly_scorm';

const TYPES: Record<string, string> = {
  html: 'text/html; charset=utf-8', htm: 'text/html; charset=utf-8', xhtml: 'application/xhtml+xml',
  js: 'text/javascript; charset=utf-8', mjs: 'text/javascript; charset=utf-8', css: 'text/css; charset=utf-8',
  json: 'application/json', xml: 'application/xml', xsd: 'application/xml', dtd: 'application/xml-dtd', txt: 'text/plain; charset=utf-8',
  png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', svg: 'image/svg+xml', webp: 'image/webp', ico: 'image/x-icon', bmp: 'image/bmp',
  mp3: 'audio/mpeg', wav: 'audio/wav', ogg: 'audio/ogg', m4a: 'audio/mp4', mp4: 'video/mp4', webm: 'video/webm', ogv: 'video/ogg', vtt: 'text/vtt',
  woff: 'font/woff', woff2: 'font/woff2', ttf: 'font/ttf', otf: 'font/otf', eot: 'application/vnd.ms-fontobject',
  pdf: 'application/pdf', swf: 'application/x-shockwave-flash', wasm: 'application/wasm'
};

export const contentType = (name: string) => TYPES[(name.split('.').pop() || '').toLowerCase()] || 'application/octet-stream';

const attr = (tag: string, name: string) => {
  const match = tag.match(new RegExp(`\\s${name}\\s*=\\s*("([^"]*)"|'([^']*)')`, 'i'));
  return match ? (match[2] ?? match[3] ?? '') : '';
};

const decodeXml = (s: string) => s.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&amp;/g, '&');

// Finds the page to open first: the default organisation's first item with a resource, else the
// first SCO resource, else the first resource with an href. Paths are relative to the manifest.
export function readManifest(xml: string): { launch: string; title: string; version: string } {
  const text = xml.replace(/<!--[\s\S]*?-->/g, '');
  const resources = new Map<string, { href: string; type: string; base: string }>();
  const resourcesBase = attr((text.match(/<(?:\w+:)?resources\b[^>]*>/i) || [''])[0], 'xml:base');
  for (const match of Array.from(text.matchAll(/<(?:\w+:)?resource\b[^>]*>/gi))) {
    const tag = match[0];
    resources.set(attr(tag, 'identifier'), { href: attr(tag, 'href'), type: attr(tag, '(?:\\w+:)?scormtype').toLowerCase(), base: attr(tag, 'xml:base') });
  }
  const orgs = text.match(/<(?:\w+:)?organizations\b[^>]*>/i)?.[0] || '';
  const wanted = attr(orgs, 'default');
  const orgBlocks = Array.from(text.matchAll(/<(?:\w+:)?organization\b([^>]*)>([\s\S]*?)<\/(?:\w+:)?organization>/gi));
  const org = orgBlocks.find((m) => attr(`<x ${m[1]}>`, 'identifier') === wanted) || orgBlocks[0];
  let chosen: { href: string; base: string } | undefined;
  let params = '';
  if (org) {
    for (const item of Array.from(org[2].matchAll(/<(?:\w+:)?item\b[^>]*>/gi))) {
      const ref = attr(item[0], 'identifierref');
      const res = ref ? resources.get(ref) : undefined;
      if (res?.href) { chosen = res; params = attr(item[0], 'parameters'); break; }
    }
  }
  if (!chosen) chosen = Array.from(resources.values()).find((r) => r.href && r.type === 'sco') || Array.from(resources.values()).find((r) => r.href);
  if (!chosen) throw new Error('The package’s imsmanifest.xml doesn’t name a page to open');
  let launch = decodeXml(`${resourcesBase}${chosen.base}${chosen.href}`);
  if (params) launch += (launch.includes('?') ? '&' : '?') + decodeXml(params).replace(/^[?&]/, '');

  const titleBlock = (org?.[2] || '').match(/<(?:\w+:)?title>([\s\S]*?)<\/(?:\w+:)?title>/i);
  const version = (text.match(/<(?:\w+:)?schemaversion>([\s\S]*?)<\/(?:\w+:)?schemaversion>/i)?.[1] || '1.2').trim();
  return { launch, title: decodeXml((titleBlock?.[1] || '').replace(/<!\[CDATA\[|\]\]>/g, '').trim()).slice(0, 160), version };
}
