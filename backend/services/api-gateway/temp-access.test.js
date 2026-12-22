const test = require('node:test');
const assert = require('node:assert');
const { guestRefusal } = require('./temp-access');

const guest = (level, ...areas) => ({ app_metadata: { temp_access: { areas, level } } });

test('people who are not guests are never refused', () => {
  assert.equal(guestRefusal({ id: 'x' }, 'DELETE', '/api/team/members/1'), null);
  assert.equal(guestRefusal({ app_metadata: { provider: 'email' } }, 'POST', '/api/tenants'), null);
  assert.equal(guestRefusal({ user_metadata: { temp_access: {} } }, 'GET', '/api/crm'), null);
});

test('a guest reaches only their own areas', () => {
  const g = guest('view', 'projects');
  assert.equal(guestRefusal(g, 'GET', '/api/projects/list?x=1'), null);
  assert.equal(guestRefusal(g, 'GET', '/api/me'), null);
  for (const url of ['/api/accounting/invoices', '/api/team', '/api/tenants', '/api/projectsx', '/api/projects/../accounting/invoices',
    '/api/projects/%2e%2e/accounting', '/api/constructor', '/internal', '/api/%zz']) assert.ok(guestRefusal(g, 'GET', url), url);
});

test('look only cannot write, and no guest can delete', () => {
  assert.ok(guestRefusal(guest('view', 'crm'), 'POST', '/api/crm/leads'));
  assert.equal(guestRefusal(guest('edit', 'crm'), 'POST', '/api/CRM/leads'), null);
  assert.ok(guestRefusal(guest('edit', 'crm'), 'DELETE', '/api/crm/leads/1'));
});

test('a token with a broken guest claim gets nothing', () => {
  assert.ok(guestRefusal({ app_metadata: { temp_access: { areas: 'crm' } } }, 'GET', '/api/crm/leads'));
});
