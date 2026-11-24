-- 1076: SA country pack, ZATCA Phase 2 (integration) facts checked 2026-11-22 (research notes:
-- side-session notes zatca-phase2-research.md). mandate stays 'live' (Phase 1 since 4 Dec 2021, Phase 2 in waves since
-- 1 Jan 2023). Adds the waves read by einvoice.zatca_readiness (migration 1075).
--   Waves 22-25: ZATCA news pages (high confidence). Wave 25: VAT-taxable revenue over SAR 187,500 in 2022, 2023, 2024
--   or 2025, connect no later than 1 Feb 2027 (zatca.gov.sa/en/MediaCenter/News/Pages/Wave25-E-invoicing.aspx).
--   Wave 24 (SAR 375,000, 2022-2024) closed 30 Jun 2026.
--   Waves 1-21: secondary sources (ZATCA took the old wave pages down); waves 2-15 show the start of the window
--   because end dates conflict between sources ('deadline' is null there and 'start' is used for ordering).
-- Penalties: ZATCA's simplified guide to VAT and e-invoicing violations, 2nd edition 2024 (Arabic, official PDF).
UPDATE accounting.country_packs
SET pack = jsonb_set(pack, '{einvoicing}', coalesce(pack->'einvoicing', '{}') || jsonb_build_object(
      'mandate', 'live',
      'system', 'ZATCA Fatoora e-invoicing (Phase 1 generation since 2021-12-04; Phase 2 integration in waves since 2023-01-01)',
      'format', 'UBL 2.1 XML (ZATCA profile)',
      'from', '2021-12-04',
      'phase2_from', '2023-01-01',
      'notice_months', 6,
      'clearance', 'Standard tax invoices (B2B/B2G) are cleared by ZATCA before they are shared with the buyer',
      'reporting_hours', 24,
      'environments', jsonb_build_object(
        'developer', 'https://gw-fatoora.zatca.gov.sa/e-invoicing/developer-portal',
        'simulation', 'https://gw-fatoora.zatca.gov.sa/e-invoicing/simulation',
        'production', 'https://gw-fatoora.zatca.gov.sa/e-invoicing/core'),
      'otp', 'Generated on fatoora.zatca.gov.sa (Onboard new solution unit/device), one per unit, valid for 1 hour',
      'waves', jsonb_build_array(
        jsonb_build_object('wave', 1,  'threshold', 3000000000, 'years', jsonb_build_array('2021'), 'start', '2023-01-01', 'deadline', '2023-06-30', 'confidence', 'medium'),
        jsonb_build_object('wave', 2,  'threshold', 500000000,  'years', jsonb_build_array('2021'), 'start', '2023-07-01', 'deadline', null, 'confidence', 'medium'),
        jsonb_build_object('wave', 3,  'threshold', 250000000,  'years', jsonb_build_array('2021', '2022'), 'start', '2023-10-01', 'deadline', null, 'confidence', 'medium'),
        jsonb_build_object('wave', 4,  'threshold', 150000000,  'years', jsonb_build_array('2021', '2022'), 'start', '2023-11-01', 'deadline', null, 'confidence', 'medium'),
        jsonb_build_object('wave', 5,  'threshold', 100000000,  'years', jsonb_build_array('2021', '2022'), 'start', '2023-12-01', 'deadline', null, 'confidence', 'medium'),
        jsonb_build_object('wave', 6,  'threshold', 70000000,   'years', jsonb_build_array('2021', '2022'), 'start', '2024-01-01', 'deadline', null, 'confidence', 'medium'),
        jsonb_build_object('wave', 7,  'threshold', 50000000,   'years', jsonb_build_array('2021', '2022'), 'start', '2024-02-01', 'deadline', null, 'confidence', 'medium'),
        jsonb_build_object('wave', 8,  'threshold', 40000000,   'years', jsonb_build_array('2021', '2022'), 'start', '2024-03-01', 'deadline', null, 'confidence', 'medium'),
        jsonb_build_object('wave', 9,  'threshold', 30000000,   'years', jsonb_build_array('2021', '2022'), 'start', '2024-06-01', 'deadline', null, 'confidence', 'medium'),
        jsonb_build_object('wave', 10, 'threshold', 25000000,   'years', jsonb_build_array('2022', '2023'), 'start', '2024-10-01', 'deadline', null, 'confidence', 'medium'),
        jsonb_build_object('wave', 11, 'threshold', 15000000,   'years', jsonb_build_array('2022', '2023'), 'start', '2024-11-01', 'deadline', null, 'confidence', 'medium'),
        jsonb_build_object('wave', 12, 'threshold', 10000000,   'years', jsonb_build_array('2022', '2023'), 'start', '2024-12-01', 'deadline', null, 'confidence', 'medium'),
        jsonb_build_object('wave', 13, 'threshold', 7000000,    'years', jsonb_build_array('2022', '2023'), 'start', '2025-01-01', 'deadline', null, 'confidence', 'medium'),
        jsonb_build_object('wave', 14, 'threshold', 5000000,    'years', jsonb_build_array('2022', '2023'), 'start', '2025-02-01', 'deadline', null, 'confidence', 'medium'),
        jsonb_build_object('wave', 15, 'threshold', 4000000,    'years', jsonb_build_array('2022', '2023'), 'start', '2025-03-01', 'deadline', null, 'confidence', 'medium'),
        jsonb_build_object('wave', 16, 'threshold', 3000000,    'years', jsonb_build_array('2022', '2023'), 'start', '2025-04-01', 'deadline', '2025-06-30', 'confidence', 'medium'),
        jsonb_build_object('wave', 17, 'threshold', 2500000,    'years', jsonb_build_array('2022', '2023'), 'deadline', '2025-07-31', 'confidence', 'medium'),
        jsonb_build_object('wave', 18, 'threshold', 2000000,    'years', jsonb_build_array('2022', '2023'), 'deadline', '2025-08-31', 'confidence', 'medium'),
        jsonb_build_object('wave', 19, 'threshold', 1750000,    'years', jsonb_build_array('2022', '2023'), 'deadline', '2025-09-30', 'confidence', 'medium'),
        jsonb_build_object('wave', 20, 'threshold', 1500000,    'years', jsonb_build_array('2022', '2023'), 'deadline', '2025-10-31', 'confidence', 'medium'),
        jsonb_build_object('wave', 21, 'threshold', 1250000,    'years', jsonb_build_array('2022', '2023', '2024'), 'deadline', '2025-11-30', 'confidence', 'medium'),
        jsonb_build_object('wave', 22, 'threshold', 1000000,    'years', jsonb_build_array('2022', '2023', '2024'), 'deadline', '2025-12-31', 'confidence', 'high',
          'source', 'https://zatca.gov.sa/en/MediaCenter/News/Pages/e-invoicing-wave-22-2025.aspx'),
        jsonb_build_object('wave', 23, 'threshold', 750000,     'years', jsonb_build_array('2022', '2023', '2024'), 'deadline', '2026-03-31', 'confidence', 'high',
          'source', 'https://zatca.gov.sa/ar/MediaCenter/News/Pages/e-invoicing-wave-23-2025.aspx'),
        jsonb_build_object('wave', 24, 'threshold', 375000,     'years', jsonb_build_array('2022', '2023', '2024'), 'deadline', '2026-06-30', 'confidence', 'high',
          'source', 'https://zatca.gov.sa/en/Pages/news-1426.aspx'),
        jsonb_build_object('wave', 25, 'threshold', 187500,     'years', jsonb_build_array('2022', '2023', '2024', '2025'), 'deadline', '2027-02-01', 'confidence', 'high',
          'announced', '2026-07-24', 'source', 'https://zatca.gov.sa/en/MediaCenter/News/Pages/Wave25-E-invoicing.aspx')),
      'penalties', jsonb_build_array(
        'every violation starts with a warning',
        'not integrating with FATOORA: SAR 10,000 rising to SAR 50,000 on repeats (30 days to fix)',
        'not issuing or not sharing e-invoices with ZATCA, deleting or editing them: SAR 5,000 rising to SAR 40,000 (30 days to fix)',
        'missing QR code or required fields, storage failures, not reporting system faults: SAR 1,000 rising to SAR 40,000 (60 days to fix)',
        'a repeat counts only within 12 months of the previous violation'),
      'sources', jsonb_build_array(
        jsonb_build_object('url', 'https://zatca.gov.sa/en/E-Invoicing/Introduction/Pages/Roll-out-phases.aspx', 'checked', '2026-11-22'),
        jsonb_build_object('url', 'https://zatca.gov.sa/en/MediaCenter/News/Pages/Wave25-E-invoicing.aspx', 'checked', '2026-11-22'),
        jsonb_build_object('url', 'https://zatca.gov.sa/ar/E-Invoicing/Introduction/Guidelines/Documents/E-Invoice%20VAT.pdf', 'checked', '2026-11-22'),
        jsonb_build_object('url', 'https://fatoora.zatca.gov.sa', 'checked', '2026-11-22')),
      'aggregator_supported', true),
    true),
  updated_at = now()
WHERE country = 'SA';
