// Pure rules for the DPIA (Data Protection Impact Assessment) routes. grc.save_dpia and
// grc.sign_off_dpia already exist live and already enforce the real rules (Article 36 high
// residual-risk gate, owner/admin only, length limits); this file only pre-validates the shape
// of what a route accepts before it spends a round trip on the database, the same split
// attestations-calc.js and sox-control-calc.js already use.
const MAX_TEXT = 8000;
const MAX_OUTCOME_NOTE = 4000;
const MAX_RISKS = 50;
const RISK_LIKELIHOODS = ['remote', 'possible', 'probable'];
const RISK_SEVERITIES = ['minimal', 'significant', 'severe'];
const RISK_RESIDUALS = ['low', 'medium', 'high'];
const OUTCOMES = ['proceed', 'proceed_with_changes', 'consult_regulator'];

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const trimmed = (value) => (value === undefined || value === null ? '' : String(value).trim());

// Returns a list of error messages for a create/edit submission; an empty list means it is valid.
const validateDpiaInput = ({ activityId, description, necessity, proportionality, dpoAdvice, risks } = {}) => {
  const errors = [];
  if (!UUID_RE.test(activityId || '')) errors.push('activity_id must be the processing activity this DPIA covers');

  [['description', description], ['necessity', necessity], ['proportionality', proportionality], ['dpo_advice', dpoAdvice]]
    .forEach(([label, value]) => {
      if (value !== undefined && value !== null && String(value).length > MAX_TEXT) {
        errors.push(`${label} must be at most ${MAX_TEXT} characters`);
      }
    });

  if (risks !== undefined && risks !== null) {
    if (!Array.isArray(risks)) errors.push('risks must be a list');
    else if (risks.length > MAX_RISKS) errors.push(`risks can have at most ${MAX_RISKS} entries`);
    else {
      risks.forEach((risk, index) => {
        if (!trimmed(risk?.risk)) errors.push(`risks[${index}].risk is required`);
        if (!RISK_LIKELIHOODS.includes(risk?.likelihood)) errors.push(`risks[${index}].likelihood must be one of: ${RISK_LIKELIHOODS.join(', ')}`);
        if (!RISK_SEVERITIES.includes(risk?.severity)) errors.push(`risks[${index}].severity must be one of: ${RISK_SEVERITIES.join(', ')}`);
        if (!RISK_RESIDUALS.includes(risk?.residual)) errors.push(`risks[${index}].residual must be one of: ${RISK_RESIDUALS.join(', ')}`);
      });
    }
  }
  return errors;
};

// Returns a list of error messages for a sign-off submission; an empty list means it is valid.
const validateSignOff = ({ outcome, signoffBy, outcomeNote } = {}) => {
  const errors = [];
  if (!OUTCOMES.includes(outcome)) errors.push(`outcome must be one of: ${OUTCOMES.join(', ')}`);
  if (!UUID_RE.test(signoffBy || '')) errors.push('signoff_by must be who signed it off');
  if (outcomeNote !== undefined && outcomeNote !== null && String(outcomeNote).length > MAX_OUTCOME_NOTE) {
    errors.push(`outcome_note must be at most ${MAX_OUTCOME_NOTE} characters`);
  }
  return errors;
};

module.exports = { MAX_TEXT, MAX_OUTCOME_NOTE, MAX_RISKS, OUTCOMES, validateDpiaInput, validateSignOff };
