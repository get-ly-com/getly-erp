// Pure rules for the per-tenant privacy toggle panel (core.privacy_settings, wired via the
// already-live public.privacy_get/public.privacy_set RPCs -- see migration 6432's header for why
// no new SQL was needed here).
const ALLOWED_KEYS = ['allow_indexing', 'allow_insights', 'allow_transcription', 'short_emails'];

// Returns a list of error messages for a single-key update; an empty list means it is valid.
const validateSettingUpdate = ({ key, value } = {}) => {
  const errors = [];
  if (!ALLOWED_KEYS.includes(key)) errors.push(`key must be one of: ${ALLOWED_KEYS.join(', ')}`);
  if (typeof value !== 'boolean') errors.push('value must be true or false');
  return errors;
};

module.exports = { ALLOWED_KEYS, validateSettingUpdate };
