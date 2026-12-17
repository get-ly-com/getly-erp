const test = require('node:test');
const assert = require('node:assert/strict');
const {
  RegulatoryLibraryError,
  requireId,
  parseAdoptInput,
  parseItemInput,
  shapeOverview,
} = require('./regulatory-library-calc');

// --- requireId ---

test('requireId accepts a well-formed uuid', () => {
  assert.equal(requireId('11111111-1111-1111-1111-111111111111', 'a thing'), '11111111-1111-1111-1111-111111111111');
});

test('requireId rejects a missing or malformed id', () => {
  assert.throws(() => requireId('', 'a thing'), RegulatoryLibraryError);
  assert.throws(() => requireId('not-a-uuid', 'a thing'), RegulatoryLibraryError);
  assert.throws(() => requireId(undefined, 'a thing'), RegulatoryLibraryError);
});

// --- parseAdoptInput (mirrors grc.adopt_framework's library lookup) ---

test('parseAdoptInput accepts a lowercase framework key', () => {
  assert.deepEqual(parseAdoptInput({ key: 'gdpr' }), { key: 'gdpr' });
  assert.deepEqual(parseAdoptInput({ key: 'pdpl_gdpr' }), { key: 'pdpl_gdpr' });
});

test('parseAdoptInput trims whitespace', () => {
  assert.deepEqual(parseAdoptInput({ key: '  iso27001  ' }), { key: 'iso27001' });
});

test('parseAdoptInput rejects a missing, empty or malformed key', () => {
  assert.throws(() => parseAdoptInput({}), RegulatoryLibraryError);
  assert.throws(() => parseAdoptInput({ key: '' }), RegulatoryLibraryError);
  assert.throws(() => parseAdoptInput({ key: 'GDPR' }), RegulatoryLibraryError);
  assert.throws(() => parseAdoptInput({ key: 'has spaces' }), RegulatoryLibraryError);
  assert.throws(() => parseAdoptInput(null), RegulatoryLibraryError);
});

// --- parseItemInput (mirrors grc.save_item's guards) ---

test('parseItemInput defaults applicable to true and trims the note', () => {
  assert.deepEqual(parseItemInput({ note: '  looks fine  ' }), { applicable: true, note: 'looks fine' });
});

test('parseItemInput requires a reason when marking a requirement not applicable', () => {
  assert.throws(() => parseItemInput({ applicable: false }), RegulatoryLibraryError);
  assert.throws(() => parseItemInput({ applicable: false, note: '   ' }), RegulatoryLibraryError);
});

test('parseItemInput allows not-applicable with a reason', () => {
  assert.deepEqual(
    parseItemInput({ applicable: false, note: 'We do not process card data' }),
    { applicable: false, note: 'We do not process card data' }
  );
});

test('parseItemInput caps the note at 1000 characters', () => {
  const long = 'x'.repeat(1500);
  const result = parseItemInput({ note: long });
  assert.equal(result.note.length, 1000);
});

test('parseItemInput omits controls when the key is absent, so the mapping is left untouched', () => {
  const result = parseItemInput({ note: 'fine' });
  assert.equal(Object.prototype.hasOwnProperty.call(result, 'controls'), false);
});

test('parseItemInput validates each control id and passes an empty array through', () => {
  const id = '22222222-2222-2222-2222-222222222222';
  assert.deepEqual(parseItemInput({ controls: [id] }), { applicable: true, note: '', controls: [id] });
  assert.deepEqual(parseItemInput({ controls: [] }), { applicable: true, note: '', controls: [] });
  assert.throws(() => parseItemInput({ controls: ['not-a-uuid'] }), RegulatoryLibraryError);
});

// --- shapeOverview (defends the route against a short-circuited RPC result) ---

test('shapeOverview passes through grc.xf_overview\'s shape', () => {
  const raw = {
    role: 'admin',
    can_edit: true,
    can_manage: true,
    library: [{ key: 'gdpr', name: 'GDPR key articles' }],
    frameworks: [{ id: '1', name: 'GDPR key articles', pct: 50 }],
    collectors: [{ key: 'mfa_enabled', name: 'MFA enabled' }],
  };
  assert.deepEqual(shapeOverview(raw), {
    role: 'admin',
    canEdit: true,
    canManage: true,
    library: raw.library,
    frameworks: raw.frameworks,
    collectors: raw.collectors,
  });
});

test('shapeOverview defends against a null or malformed RPC result', () => {
  assert.deepEqual(shapeOverview(null), { role: null, canEdit: false, canManage: false, library: [], frameworks: [], collectors: [] });
  assert.deepEqual(shapeOverview({}), { role: null, canEdit: false, canManage: false, library: [], frameworks: [], collectors: [] });
});
