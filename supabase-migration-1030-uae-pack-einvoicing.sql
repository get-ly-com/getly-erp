-- 1030: UAE country pack e-invoicing facts, checked 2026-11-22 against official sources
-- (MD 243/2025 as amended by MD 197/2026, MD 244/2025 as amended by MD 66/2026, Cabinet Decision 173/2026,
-- PINT AE 1.0.4 on docs.peppol.eu). mandate stays 'phased'; adds the dates, format ids and penalties.
UPDATE accounting.country_packs
SET pack = jsonb_set(pack, '{einvoicing}', coalesce(pack->'einvoicing', '{}') || jsonb_build_object(
      'mandate', 'phased',
      'system', 'UAE e-invoicing (Peppol five-corner model through an accredited service provider)',
      'format', 'peppol_pint_ae',
      'format_version', 'PINT AE 1.0.4',
      'customization_id', 'urn:peppol:pint:billing-1@ae-1',
      'profile_id', 'urn:peppol:bis:billing',
      'participant_id', '0235:<first 10 digits of the TRN (TIN)>',
      'from', '2026-07-01',
      'phases', jsonb_build_array(
        jsonb_build_object('who', 'Pilot and voluntary', 'live', '2026-07-01'),
        jsonb_build_object('who', 'Revenue AED 50 million or more', 'appoint_asp_by', '2026-10-30', 'live', '2027-01-01'),
        jsonb_build_object('who', 'Revenue below AED 50 million', 'appoint_asp_by', '2027-03-31', 'live', '2027-07-01'),
        jsonb_build_object('who', 'Government entities', 'appoint_asp_by', '2027-03-31', 'live', '2027-10-01')),
      'b2c_in_scope', false,
      'issue_within', '14 business days',
      'aggregator_supported', true,
      'penalties', jsonb_build_array(
        'Not implementing or not appointing a provider: AED 5,000, then AED 5,000 a month, at most AED 50,000 in 12 months',
        'Each e-invoice or e-credit note not issued: AED 100, at most AED 5,000 a month',
        'Not telling the provider about changed registration data: AED 250 a day, at most AED 5,000 a month')),
    true)
  || jsonb_build_object('sources', coalesce(pack->'sources', '[]') || jsonb_build_array(
      jsonb_build_object('url', 'https://mof.gov.ae/en/about-us/initiatives/einvoicing/', 'checked', '2026-11-22'),
      jsonb_build_object('url', 'https://docs.peppol.eu/poac/ae/pint-ae/', 'checked', '2026-11-22'))),
  updated_at = now()
WHERE country = 'AE';
