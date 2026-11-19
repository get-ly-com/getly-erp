-- Migration 458: everyday businesses the taxonomy was missing, plus the words people actually type.
-- Found by running 60 common small-business descriptions through core.find_industry: dental clinics,
-- law firms, florists, tailors, butchers, garages and others had no entry (or matched the wrong one,
-- e.g. "dental clinic" -> Orthopedics). Each new type points at an existing pack. Safe to re-run.

INSERT INTO core.industry_taxonomy (code, parent, level, name, pack, sort, naics, nace, code_exact, words)
VALUES
  ('healthcare_13.medical_clinics.dental_clinics', 'healthcare_13.medical_clinics', 3, 'Dental clinics', 'dental', 867, '621210', '86.23', true,
   'dental clinics dentist dentists dental practice dental surgery dental care teeth tooth orthodontist orthodontics braces implants oral surgery hygienist medical clinics healthcare'),
  ('healthcare_13.medical_clinics.orthodontics', 'healthcare_13.medical_clinics', 3, 'Orthodontics', 'dental', 868, '621210', '86.23', true,
   'orthodontics orthodontist braces aligners invisalign dental teeth straightening medical clinics healthcare'),
  ('healthcare_13.medical_clinics.eye_clinics', 'healthcare_13.medical_clinics', 3, 'Eye clinics', 'optical', 869, '621320', '86.22', true,
   'eye clinics eye clinic ophthalmology ophthalmologist optometrist optometry eye doctor vision lasik medical clinics healthcare'),
  ('professional_15.legal_services.law_firms', 'professional_15.legal_services', 3, 'Law firms', 'legal', 1001, '541110', '69.10', true,
   'law firms law firm lawyer lawyers attorney attorneys solicitor solicitors advocate advocates legal practice barrister legal services'),
  ('wholesale_7.retail_trade.florists', 'wholesale_7.retail_trade', 3, 'Florists', 'retail', 517, '459310', '47.76', true,
   'florists florist flower shop flowers bouquets flower delivery floral arrangements retail trade'),
  ('wholesale_7.retail_trade.mobile_phone_shops', 'wholesale_7.retail_trade', 3, 'Mobile phone shops', 'electronics', 518, '449210', '47.42', true,
   'mobile phone shops mobile shop phone shop cell phone store smartphones phone accessories phone repair sim cards retail trade'),
  ('wholesale_7.retail_trade.clothing_boutiques', 'wholesale_7.retail_trade', 3, 'Clothing boutiques', 'fashion', 519, '458110', '47.71', true,
   'clothing boutiques clothing boutique clothes shop clothing store apparel abaya dresses fashion boutique retail trade'),
  ('wholesale_7.retail_trade.butchers', 'wholesale_7.retail_trade', 3, 'Butchers', 'grocery', 520, '445240', '47.22', true,
   'butchers butcher butcher shop meat shop halal meat meat market poultry shop retail trade'),
  ('sports_19.wellness.tailors', 'sports_19.wellness', 3, 'Tailors and alterations', 'laundry_repair', 1246, '811490', '95.29', true,
   'tailors tailor tailoring alterations dressmaker seamstress bespoke suits stitching'),
  ('automotive_21.vehicle_care.auto_repair_garages', 'automotive_21.vehicle_care', 3, 'Car repair garages', 'auto_workshop', 1291, '811111', '45.20', true,
   'car repair garages car repair garage auto repair mechanic mechanics workshop car service servicing tyres tires oil change vehicle care'),
  ('entertainment_20.creative_business_services.wedding_event_planners', 'entertainment_20.creative_business_services', 3, 'Wedding and event planners', 'events_venue', 1276, '812990', '82.30', true,
   'wedding and event planners wedding planner event planner event management events organiser party planner weddings creative business services')
ON CONFLICT (code) DO UPDATE SET name = EXCLUDED.name, pack = EXCLUDED.pack, words = EXCLUDED.words;

-- Synonyms for types that existed but scored too low on everyday words
UPDATE core.industry_taxonomy SET words = words || ' hair salon hairdresser hair stylist nail salon nails manicure pedicure lashes brows'
  WHERE code = 'sports_19.wellness.beauty_salons' AND words NOT LIKE '%hairdresser%';
UPDATE core.industry_taxonomy SET words = words || ' barber shop barber gents salon men''s grooming'
  WHERE code = 'sports_19.wellness.barbershops' AND words NOT LIKE '%gents salon%';
UPDATE core.industry_taxonomy SET words = words || ' car wash auto detailing car detailing valeting'
  WHERE code = 'automotive_21.vehicle_care.vehicle_washing' AND words NOT LIKE '%car detailing%';
UPDATE core.industry_taxonomy SET words = words || ' tuition centre tuition center tutoring tutor coaching centre exam prep'
  WHERE code = 'education_14.vocational_professional_training.tutoring_centres' AND words NOT LIKE '%tuition%';
UPDATE core.industry_taxonomy SET words = words || ' nursery daycare child care kindergarten preschool creche'
  WHERE code = 'education_14.early_education.daycare' AND words NOT LIKE '%creche%';
UPDATE core.industry_taxonomy SET words = words || ' optician opticians glasses spectacles eyewear contact lenses'
  WHERE code = 'wholesale_7.retail_trade.optical_stores' AND words NOT LIKE '%spectacles%';
