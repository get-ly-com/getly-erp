// Helpers for the "create a webhook from a built-in template" routes.
// The templates themselves (name, description, pre-set events, sample payload) are static
// reference data seeded by the database migration and served by the integrations.* RPCs;
// this file only shapes the HTTP request into the RPC's parameters.

const KEY = /^[a-z0-9][a-z0-9_-]{0,79}$/;

const templateKey = (value) => {
  const key = String(value ?? '').trim().toLowerCase();
  if (!KEY.test(key)) {
    const error = new Error('Template not found');
    error.status = 404;
    throw error;
  }
  return key;
};

// The tenant always supplies their own URL; a template never carries or guesses one.
const fromTemplateFields = (body) => {
  const name = String(body?.name ?? '').trim().slice(0, 80);
  return {
    p_url: String(body?.url ?? '').trim().slice(0, 500),
    p_name: name ? name : null
  };
};

module.exports = { templateKey, fromTemplateFields };
