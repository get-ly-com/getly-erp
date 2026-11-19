-- 457: ISIC Rev. 4 class on every industry and sub-industry.
-- NACE Rev. 2 is the EU version of ISIC Rev. 4: same divisions and groups, but NACE splits some
-- ISIC classes. The ISIC class is the NACE code without the dot, except for the classes below,
-- which roll up to their ISIC parent class. Rerun safely: it recomputes from nace.

ALTER TABLE core.industry_taxonomy ADD COLUMN IF NOT EXISTS isic4 TEXT;

CREATE TABLE IF NOT EXISTS core.nace_isic4 (nace TEXT PRIMARY KEY, isic4 TEXT NOT NULL);
ALTER TABLE core.nace_isic4 ENABLE ROW LEVEL SECURITY;
DELETE FROM core.nace_isic4;
INSERT INTO core.nace_isic4 (nace, isic4) VALUES
('08.11','0810'),('08.12','0810'),
('10.11','1010'),('10.12','1010'),('10.13','1010'),('10.32','1030'),('10.39','1030'),('10.41','1040'),('10.51','1050'),
('10.71','1071'),('10.81','1072'),('10.82','1073'),('10.83','1079'),('10.84','1079'),('10.85','1075'),('10.86','1079'),('10.89','1079'),('10.91','1080'),
('11.07','1104'),('13.10','1311'),('13.20','1312'),('13.30','1313'),('13.96','1399'),
('14.12','1410'),('14.13','1410'),('14.19','1410'),('17.21','1702'),('17.29','1709'),('18.12','1811'),
('20.11','2011'),('20.13','2011'),('20.14','2011'),('20.15','2012'),('20.16','2013'),('20.20','2021'),('20.30','2022'),
('20.41','2023'),('20.42','2023'),('20.52','2029'),('20.59','2029'),('21.10','2100'),('21.20','2100'),
('22.21','2220'),('22.29','2220'),('23.11','2310'),('23.31','2392'),('23.32','2392'),('23.41','2393'),('23.51','2394'),
('23.63','2395'),('23.70','2396'),('24.41','2420'),('24.42','2420'),('25.40','2520'),
('26.11','2610'),('26.12','2610'),('27.11','2710'),('28.14','2813'),('28.22','2816'),('28.23','2817'),('28.29','2819'),
('28.30','2821'),('28.41','2822'),('28.92','2824'),('28.93','2825'),('28.94','2826'),('28.99','2829'),
('29.31','2930'),('29.32','2930'),('31.09','3100'),('32.99','3290'),('33.16','3315'),
('35.11','3510'),('35.12','3510'),('35.13','3510'),('35.14','3510'),('35.21','3520'),('35.22','3520'),('38.32','3830'),
('41.10','4100'),('41.20','4100'),('42.11','4210'),('42.12','4210'),('42.13','4210'),('42.21','4220'),('42.91','4290'),('42.99','4290'),
('43.33','4330'),('43.34','4330'),('43.39','4330'),('43.91','4390'),('43.99','4390'),
('45.11','4510'),('45.31','4530'),('46.12','4610'),('46.19','4610'),('46.34','4630'),('46.39','4630'),
('46.46','4649'),('46.48','4649'),('46.69','4659'),('46.71','4661'),('46.72','4662'),('46.73','4663'),('46.75','4669'),
('47.29','4721'),('47.43','4742'),('47.64','4763'),('47.72','4771'),('47.73','4772'),('47.77','4773'),('47.78','4773'),
('49.10','4911'),('49.20','4912'),('49.31','4921'),('49.32','4922'),('49.39','4922'),('49.41','4923'),('49.50','4930'),
('50.10','5011'),('50.20','5012'),('51.21','5120'),('51.22','5120'),('55.20','5510'),('55.30','5520'),
('58.21','5820'),('58.29','5820'),('62.03','6202'),('68.20','6810'),('68.31','6820'),('68.32','6820'),
('70.21','7020'),('70.22','7020'),('71.11','7110'),('71.12','7110'),('72.11','7210'),('72.19','7210'),
('73.11','7310'),('73.12','7310'),('77.11','7710'),('77.12','7710'),('77.31','7730'),('77.32','7730'),('77.39','7730'),
('81.22','8129'),('84.24','8423'),('84.25','8423'),('85.20','8510'),('85.31','8521'),('85.32','8522'),
('85.41','8530'),('85.42','8530'),('85.51','8541'),('85.53','8549'),('85.59','8549'),('85.60','8550'),
('86.21','8620'),('86.22','8620'),('86.23','8620'),('88.99','8890'),
('90.01','9000'),('90.02','9000'),('90.03','9000'),('90.04','9000'),('93.13','9311'),('96.04','9609');

UPDATE core.industry_taxonomy t
   SET isic4 = coalesce((SELECT m.isic4 FROM core.nace_isic4 m WHERE m.nace = t.nace), replace(t.nace, '.', ''))
 WHERE t.nace IS NOT NULL;
UPDATE core.industry_taxonomy t SET words = concat_ws(' ', t.words, 'isic', t.isic4) WHERE t.isic4 IS NOT NULL AND t.words NOT LIKE '% isic %';

CREATE OR REPLACE FUNCTION core.industry_taxonomy_for(p_tenant UUID)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT jsonb_build_object(
    'nodes', (SELECT jsonb_agg(jsonb_build_object('c', t.code, 'p', t.parent, 'l', t.level, 'n', t.name, 'i', t.isic, 'k', t.pack, 'pn', ip.name, 'na', t.naics, 'ne', t.nace, 'is', t.isic4, 'x', t.code_exact) ORDER BY t.sort)
              FROM core.industry_taxonomy t LEFT JOIN accounting.industry_packs ip ON ip.code = t.pack),
    'dims', (SELECT jsonb_agg(jsonb_build_object('dim', d.dim, 'code', d.code, 'name', d.name, 'note', d.note, 'multi', d.multi) ORDER BY d.dim, d.sort) FROM core.taxonomy_dimensions d),
    'mine', (SELECT to_jsonb(c) - 'tenant_id' FROM core.tenant_classification c WHERE c.tenant_id = p_tenant
               AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid())),
    'packs', (SELECT jsonb_agg(code) FROM accounting.industry_packs));
$$;
