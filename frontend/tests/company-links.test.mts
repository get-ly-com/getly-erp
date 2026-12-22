import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { LINK_ICONS, linkUrlOk, tidyUrl } from '@/lib/companyLinks';
import { PORTAL_TABS, customerTabs, lookStyle, portalLinks, textOn } from '@/lib/portalLook';

test('only https addresses and app pages are allowed', () => {
  for (const url of ['https://bank.example.com', 'https://a.co.uk/x?y=1#z', 'https://x.io:8443/', '/dashboard', '/dashboard/crm/leads?tab=mine'])
    assert.ok(linkUrlOk('staff', url), url);
  for (const url of ['', 'http://bank.example.com', 'javascript:alert(1)', 'JaVaScRiPt:alert(1)', 'data:text/html,x', '//evil.test', '/\\evil.test',
    '/dashboard/../x', '/dashboard//evil.test', '/portal', 'https://erpjoy.com@evil.test/', 'https://a b.com', 'https://localhost', 'https://10.0.0.1/',
    '/dashboard\n', 'https://x.com\n', ' https://x.com', 'https://x.com\\@evil.test'])
    assert.ok(!linkUrlOk('staff', url), JSON.stringify(url));
});

test('customers never get a link to a staff page', () => {
  assert.ok(!linkUrlOk('customer', '/dashboard'));
  assert.deepEqual(portalLinks({ links: [{ id: '1', name: 'x', url: 'javascript:alert(1)', icon: 'x', new_tab: true }] } as any), []);
});

test('typed addresses are tidied', () => {
  assert.equal(tidyUrl('staff', ' bank.com/login '), 'https://bank.com/login');
  assert.equal(tidyUrl('staff', 'https://app.test/dashboard/crm', 'https://app.test'), '/dashboard/crm');
  assert.equal(tidyUrl('staff', 'https://app.test/dashboard/crm#notes', 'https://app.test'), 'https://app.test/dashboard/crm#notes');
  assert.equal(tidyUrl('customer', 'https://app.test/dashboard/crm', 'https://app.test'), 'https://app.test/dashboard/crm');
  assert.equal(tidyUrl('staff', 'javascript:alert(1)'), 'javascript:alert(1)');
});

test('the portal shows the saved menu, in its order, after Overview', () => {
  assert.deepEqual(customerTabs(null), ['Overview', ...PORTAL_TABS]);
  assert.deepEqual(customerTabs(['Help', 'Made up', 'Invoices']), ['Overview', 'Help', 'Invoices']);
  assert.deepEqual(customerTabs([]), ['Overview']);
});

test('the tabs match the ones the database accepts', () => {
  const sql = readFileSync(new URL('../../supabase/migrations/8990_company_links.sql', import.meta.url), 'utf8');
  const listed = sql.match(/function crm\.cp_tabs[\s\S]*?array\[([^\]]+)\]/)![1].replace(/'/g, '').split(', ');
  assert.deepEqual(listed, [...PORTAL_TABS]);
});

test('text stays readable on any company colour', () => {
  assert.equal(textOn('#ffe14d'), '#000000');
  assert.equal(textOn('#173bb3'), '#ffffff');
});

test('no saved look changes nothing, and a bad colour is ignored', () => {
  assert.deepEqual(lookStyle(null), {});
  assert.deepEqual(lookStyle({ brand_color: null, font_px: 14 }), {});
  assert.deepEqual(lookStyle({ brand_color: 'red;background:url(x)', font_px: null }), {});
  assert.equal((lookStyle({ brand_color: '#aa0000', font_px: 21 }) as any)['--text-md'], '21px');
});

test('every icon on offer is one the app can draw', () => {
  const icons = readFileSync(new URL('../components/Icon.tsx', import.meta.url), 'utf8');
  for (const name of LINK_ICONS) assert.match(icons, new RegExp(`^  '?${name}'?:`, 'm'), name);
});
