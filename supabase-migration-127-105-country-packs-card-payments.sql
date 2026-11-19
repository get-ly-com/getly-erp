-- Global launch: 105 country packs, and card payments at the till through local partners.
--
-- 1. 65 more country packs (40 -> 105): currency, sales tax, fiscal year, working week, date format,
--    usual return cycle. Starter data, marked with checked_on; each card tells users to confirm locally.
-- 2. core.payment_partners: who takes card and wallet payments in each country (Stripe, Adyen, SumUp,
--    Razorpay, Paystack, Flutterwave, M-Pesa, Moyasar, HyperPay, Mercado Pago, Xendit, iyzico and more).
--    The shop settings page suggests the ones for the company's countries.
-- 3. commerce.card_connectors: one per company. Built in: Stripe (pay link / QR), Razorpay (payment link),
--    a Test simulator, and "Your own API" for any aggregator or bank we don't have yet: the company gives
--    a create URL, a status URL and an auth header, in test or live mode. Secrets are kept in Vault and
--    are only ever read back by our server (commerce.card_server_context, which needs the server key).
-- 4. commerce.card_payments: every card attempt from the register, with the provider's reference.

-- 1. Country packs ------------------------------------------------------------------------------

INSERT INTO core.country_packs (code, name, region, currency, languages, tax_name, tax_standard, tax_reduced, tax_note, fiscal_year_start, week_starts, weekend, date_format, phone_prefix, tax_return_every, tax_return_due_days) VALUES
 -- Europe
 ('DK','Denmark','Europe','DKK','{da}','VAT',25,'{}',NULL,'01-01',1,'{6,7}','DD-MM-YYYY','+45','quarter',40),
 ('NO','Norway','Europe','NOK','{nb,nn}','VAT',25,'{15,12}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+47','two_months',40),
 ('FI','Finland','Europe','EUR','{fi,sv}','VAT',25.5,'{14,10}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+358','month',42),
 ('CZ','Czech Republic','Europe','CZK','{cs}','VAT',21,'{12}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+420','month',25),
 ('HU','Hungary','Europe','HUF','{hu}','VAT',27,'{18,5}',NULL,'01-01',1,'{6,7}','YYYY.MM.DD','+36','month',20),
 ('RO','Romania','Europe','RON','{ro}','VAT',21,'{11}','Rates changed in August 2025','01-01',1,'{6,7}','DD.MM.YYYY','+40','month',25),
 ('GR','Greece','Europe','EUR','{el}','VAT',24,'{13,6}','myDATA e-books apply','01-01',1,'{6,7}','DD/MM/YYYY','+30','month',30),
 ('SK','Slovakia','Europe','EUR','{sk}','VAT',23,'{19,5}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+421','month',25),
 ('SI','Slovenia','Europe','EUR','{sl}','VAT',22,'{9.5,5}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+386','month',30),
 ('HR','Croatia','Europe','EUR','{hr}','VAT',25,'{13,5}','Fiscalised receipts apply','01-01',1,'{6,7}','DD.MM.YYYY','+385','month',20),
 ('BG','Bulgaria','Europe','EUR','{bg}','VAT',20,'{9}','Euro since January 2026','01-01',1,'{6,7}','DD.MM.YYYY','+359','month',14),
 ('LT','Lithuania','Europe','EUR','{lt}','VAT',21,'{12,5}',NULL,'01-01',1,'{6,7}','YYYY-MM-DD','+370','month',25),
 ('LV','Latvia','Europe','EUR','{lv}','VAT',21,'{12,5}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+371','month',20),
 ('EE','Estonia','Europe','EUR','{et}','VAT',24,'{13,9}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+372','month',20),
 ('LU','Luxembourg','Europe','EUR','{lb,fr,de}','VAT',17,'{14,8,3}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+352','quarter',15),
 ('CY','Cyprus','Europe','EUR','{el,en}','VAT',19,'{9,5}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+357','quarter',40),
 ('MT','Malta','Europe','EUR','{mt,en}','VAT',18,'{7,5}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+356','quarter',45),
 ('IS','Iceland','Europe','ISK','{is}','VAT',24,'{11}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+354','two_months',35),
 ('UA','Ukraine','Europe','UAH','{uk}','VAT',20,'{14,7}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+380','month',20),
 ('RS','Serbia','Europe','RSD','{sr}','VAT',20,'{10}','E-invoicing (SEF) applies','01-01',1,'{6,7}','DD.MM.YYYY','+381','month',15),
 -- Middle East and Africa
 ('JO','Jordan','Middle East','JOD','{ar,en}','GST',16,'{8,4}',NULL,'01-01',7,'{5,6}','DD/MM/YYYY','+962','two_months',30),
 ('LB','Lebanon','Middle East','LBP','{ar,fr,en}','VAT',11,'{}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+961','quarter',20),
 ('IL','Israel','Middle East','ILS','{he,ar}','VAT',18,'{}','Rate raised to 18% in 2025','01-01',7,'{5,6}','DD/MM/YYYY','+972','month',15),
 ('IQ','Iraq','Middle East','IQD','{ar,ku}','Sales tax',NULL,'{}','No general VAT; sales tax applies to some services','01-01',7,'{5,6}','DD/MM/YYYY','+964',NULL,NULL),
 ('MA','Morocco','Africa','MAD','{ar,fr}','VAT',20,'{14,10,7}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+212','month',20),
 ('TN','Tunisia','Africa','TND','{ar,fr}','VAT',19,'{13,7}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+216','month',28),
 ('DZ','Algeria','Africa','DZD','{ar,fr}','VAT',19,'{9}',NULL,'01-01',7,'{5,6}','DD/MM/YYYY','+213','month',20),
 ('GH','Ghana','Africa','GHS','{en}','VAT',15,'{}','Levies (NHIL, GETFund) add to the effective rate','01-01',1,'{6,7}','DD/MM/YYYY','+233','month',30),
 ('TZ','Tanzania','Africa','TZS','{sw,en}','VAT',18,'{}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+255','month',20),
 ('UG','Uganda','Africa','UGX','{en,sw}','VAT',18,'{}','EFRIS e-invoicing applies','07-01',1,'{6,7}','DD/MM/YYYY','+256','month',15),
 ('RW','Rwanda','Africa','RWF','{rw,en,fr}','VAT',18,'{}','EBM receipts apply','01-01',1,'{6,7}','DD/MM/YYYY','+250','month',15),
 ('ET','Ethiopia','Africa','ETB','{am}','VAT',15,'{}',NULL,'07-08',1,'{6,7}','DD/MM/YYYY','+251','month',30),
 ('CI','Côte d''Ivoire','Africa','XOF','{fr}','VAT',18,'{9}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+225','month',15),
 ('SN','Senegal','Africa','XOF','{fr}','VAT',18,'{10}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+221','month',15),
 ('CM','Cameroon','Africa','XAF','{fr,en}','VAT',19.25,'{}','Includes the council surcharge','01-01',1,'{6,7}','DD/MM/YYYY','+237','month',15),
 ('ZM','Zambia','Africa','ZMW','{en}','VAT',16,'{}','Smart Invoice applies','01-01',1,'{6,7}','DD/MM/YYYY','+260','month',18),
 ('MU','Mauritius','Africa','MUR','{en,fr}','VAT',15,'{}',NULL,'07-01',1,'{6,7}','DD/MM/YYYY','+230','quarter',20),
 ('BW','Botswana','Africa','BWP','{en,tn}','VAT',14,'{}',NULL,'07-01',1,'{6,7}','DD/MM/YYYY','+267','two_months',25),
 ('NA','Namibia','Africa','NAD','{en}','VAT',15,'{}',NULL,'03-01',1,'{6,7}','YYYY/MM/DD','+264','two_months',25),
 -- Asia
 ('CN','China','Asia','CNY','{zh}','VAT',13,'{9,6}','Fapiao e-invoicing applies','01-01',1,'{6,7}','YYYY-MM-DD','+86','month',15),
 ('HK','Hong Kong','Asia','HKD','{zh,en}',NULL,NULL,'{}','No sales tax','04-01',1,'{6,7}','DD/MM/YYYY','+852',NULL,NULL),
 ('TW','Taiwan','Asia','TWD','{zh}','Business tax',5,'{}','Government uniform e-invoices apply','01-01',1,'{6,7}','YYYY/MM/DD','+886','two_months',15),
 ('KR','South Korea','Asia','KRW','{ko}','VAT',10,'{}','Electronic tax invoices apply','01-01',1,'{6,7}','YYYY.MM.DD','+82','quarter',25),
 ('LK','Sri Lanka','Asia','LKR','{si,ta,en}','VAT',18,'{}',NULL,'04-01',1,'{6,7}','YYYY-MM-DD','+94','month',20),
 ('NP','Nepal','Asia','NPR','{ne}','VAT',13,'{}',NULL,'07-16',7,'{6}','YYYY-MM-DD','+977','month',25),
 ('KH','Cambodia','Asia','KHR','{km}','VAT',10,'{}','USD is widely used for prices','01-01',1,'{6,7}','DD/MM/YYYY','+855','month',20),
 ('KZ','Kazakhstan','Asia','KZT','{kk,ru}','VAT',16,'{}','Tax code reform from 2026','01-01',1,'{6,7}','DD.MM.YYYY','+7','quarter',45),
 ('UZ','Uzbekistan','Asia','UZS','{uz,ru}','VAT',12,'{}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+998','month',20),
 ('AZ','Azerbaijan','Asia','AZN','{az}','VAT',18,'{}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+994','month',20),
 ('GE','Georgia','Asia','GEL','{ka}','VAT',18,'{}',NULL,'01-01',1,'{6,7}','DD.MM.YYYY','+995','month',15),
 ('MN','Mongolia','Asia','MNT','{mn}','VAT',10,'{}','E-receipts (e-barimt) apply','01-01',1,'{6,7}','YYYY.MM.DD','+976','month',10),
 -- Americas
 ('AR','Argentina','Americas','ARS','{es}','VAT',21,'{10.5,27}','27% applies to some utilities','01-01',1,'{6,7}','DD/MM/YYYY','+54','month',20),
 ('CL','Chile','Americas','CLP','{es}','VAT',19,'{}','SII e-invoicing applies','01-01',1,'{6,7}','DD-MM-YYYY','+56','month',20),
 ('CO','Colombia','Americas','COP','{es}','VAT',19,'{5}','DIAN e-invoicing applies','01-01',1,'{6,7}','DD/MM/YYYY','+57','two_months',20),
 ('PE','Peru','Americas','PEN','{es}','IGV',18,'{10}','16% IGV plus 2% municipal tax; SUNAT e-invoicing','01-01',1,'{6,7}','DD/MM/YYYY','+51','month',20),
 ('EC','Ecuador','Americas','USD','{es}','VAT',15,'{5,0}','SRI e-invoicing applies','01-01',1,'{6,7}','DD/MM/YYYY','+593','month',28),
 ('UY','Uruguay','Americas','UYU','{es}','VAT',22,'{10}','CFE e-invoicing applies','01-01',1,'{6,7}','DD/MM/YYYY','+598','month',20),
 ('PY','Paraguay','Americas','PYG','{es,gn}','VAT',10,'{5}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+595','month',25),
 ('BO','Bolivia','Americas','BOB','{es}','VAT',13,'{}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+591','month',20),
 ('CR','Costa Rica','Americas','CRC','{es}','VAT',13,'{4,2,1}','Hacienda e-invoicing applies','01-01',1,'{6,7}','DD/MM/YYYY','+506','month',15),
 ('PA','Panama','Americas','USD','{es}','ITBMS',7,'{10,15}','Higher rates for alcohol and tobacco','01-01',1,'{6,7}','DD/MM/YYYY','+507','month',15),
 ('DO','Dominican Republic','Americas','DOP','{es}','ITBIS',18,'{16}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+1','month',20),
 ('GT','Guatemala','Americas','GTQ','{es}','VAT',12,'{}','FEL e-invoicing applies','01-01',1,'{6,7}','DD/MM/YYYY','+502','month',30),
 ('JM','Jamaica','Americas','JMD','{en}','GCT',15,'{}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+1','month',30),
 ('TT','Trinidad and Tobago','Americas','TTD','{en}','VAT',12,'{}',NULL,'01-01',1,'{6,7}','DD/MM/YYYY','+1','two_months',25)
ON CONFLICT (code) DO UPDATE SET name = EXCLUDED.name, region = EXCLUDED.region, currency = EXCLUDED.currency, languages = EXCLUDED.languages,
  tax_name = EXCLUDED.tax_name, tax_standard = EXCLUDED.tax_standard, tax_reduced = EXCLUDED.tax_reduced, tax_note = EXCLUDED.tax_note,
  fiscal_year_start = EXCLUDED.fiscal_year_start, week_starts = EXCLUDED.week_starts, weekend = EXCLUDED.weekend,
  date_format = EXCLUDED.date_format, phone_prefix = EXCLUDED.phone_prefix,
  tax_return_every = EXCLUDED.tax_return_every, tax_return_due_days = EXCLUDED.tax_return_due_days, checked_on = CURRENT_DATE;

-- 2. Payment partners --------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS core.payment_partners (
  code TEXT PRIMARY KEY CHECK (code ~ '^[a-z0-9_]{2,40}$'),
  name TEXT NOT NULL,
  countries TEXT[] NOT NULL,
  methods TEXT[] NOT NULL,           -- card_present, pay_link, qr, wallet, mobile_money
  adapter TEXT NOT NULL CHECK (adapter IN ('stripe', 'razorpay', 'custom')),
  website TEXT NOT NULL,
  note TEXT
);
ALTER TABLE core.payment_partners ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS read_all ON core.payment_partners;
CREATE POLICY read_all ON core.payment_partners FOR SELECT TO authenticated USING (true);
GRANT SELECT ON core.payment_partners TO authenticated;

INSERT INTO core.payment_partners (code, name, countries, methods, adapter, website, note) VALUES
 ('stripe','Stripe','{US,CA,GB,IE,DE,FR,IT,ES,PT,NL,BE,AT,CH,PL,SE,DK,NO,FI,CZ,HU,RO,GR,SK,SI,HR,BG,LT,LV,EE,LU,CY,MT,AU,NZ,JP,SG,HK,MY,TH,MX,BR,AE}','{pay_link,qr,card_present}','stripe','https://stripe.com','Built in: pay link and QR. Card readers through Stripe Terminal.'),
 ('razorpay','Razorpay','{IN,MY}','{pay_link,qr,wallet}','razorpay','https://razorpay.com','Built in: payment links, UPI and cards.'),
 ('adyen','Adyen','{US,CA,GB,IE,DE,FR,IT,ES,PT,NL,BE,AT,CH,PL,SE,DK,NO,FI,CZ,AU,NZ,SG,HK,JP,BR,MX,AE}','{card_present,pay_link}','custom','https://www.adyen.com','For larger merchants; connect with Your own API.'),
 ('square','Square','{US,CA,GB,IE,AU,JP,FR,ES}','{card_present,pay_link}','custom','https://squareup.com',NULL),
 ('sumup','SumUp','{GB,IE,DE,FR,IT,ES,PT,NL,BE,AT,CH,PL,SE,DK,NO,FI,CZ,HU,RO,GR,SK,SI,HR,BG,LT,LV,EE,LU,CY,MT,BR,CL,CO,PE,US}','{card_present,pay_link}','custom','https://www.sumup.com','Low-cost card readers.'),
 ('checkout_com','Checkout.com','{GB,IE,DE,FR,NL,US,HK,SG,AE,SA,KW,QA,BH,OM,JO,EG}','{pay_link,card_present}','custom','https://www.checkout.com',NULL),
 ('paystack','Paystack','{NG,GH,ZA,KE,CI}','{pay_link,qr,card_present}','custom','https://paystack.com',NULL),
 ('flutterwave','Flutterwave','{NG,GH,KE,ZA,TZ,UG,RW,CM,CI,SN,ZM,EG,MA}','{pay_link,mobile_money}','custom','https://flutterwave.com',NULL),
 ('mpesa','M-Pesa (Safaricom Daraja)','{KE,TZ}','{mobile_money}','custom','https://developer.safaricom.co.ke','STK push to the customer''s phone.'),
 ('mtn_momo','MTN MoMo','{GH,UG,RW,CM,CI,ZM}','{mobile_money}','custom','https://momodeveloper.mtn.com',NULL),
 ('yoco','Yoco','{ZA}','{card_present,pay_link}','custom','https://www.yoco.com',NULL),
 ('peach','Peach Payments','{ZA,KE,MU}','{pay_link}','custom','https://www.peachpayments.com',NULL),
 ('cmi','CMI','{MA}','{card_present,pay_link}','custom','https://www.cmi.co.ma',NULL),
 ('moyasar','Moyasar','{SA}','{pay_link,wallet}','custom','https://moyasar.com','Mada, Apple Pay and cards.'),
 ('hyperpay','HyperPay','{SA,AE,JO,EG,KW,QA,BH,OM}','{pay_link,card_present}','custom','https://www.hyperpay.com',NULL),
 ('ngenius','Network International (N-Genius)','{AE,SA,JO,EG,KW,BH,OM}','{card_present,pay_link}','custom','https://www.network.ae',NULL),
 ('paymob','Paymob','{EG,PK,SA,AE,OM}','{pay_link,wallet,card_present}','custom','https://paymob.com',NULL),
 ('fawry','Fawry','{EG}','{pay_link,wallet}','custom','https://fawry.com',NULL),
 ('tranzila','Tranzila','{IL}','{card_present,pay_link}','custom','https://www.tranzila.com',NULL),
 ('jazzcash','JazzCash','{PK}','{wallet,qr}','custom','https://www.jazzcash.com.pk',NULL),
 ('easypaisa','Easypaisa','{PK}','{wallet,qr}','custom','https://easypaisa.com.pk',NULL),
 ('bkash','bKash','{BD}','{wallet,qr}','custom','https://www.bkash.com',NULL),
 ('sslcommerz','SSLCOMMERZ','{BD}','{pay_link}','custom','https://sslcommerz.com',NULL),
 ('payhere','PayHere','{LK}','{pay_link}','custom','https://www.payhere.lk',NULL),
 ('khalti','Khalti','{NP}','{wallet,qr}','custom','https://khalti.com',NULL),
 ('xendit','Xendit','{ID,PH,TH,VN,MY}','{pay_link,qr,wallet}','custom','https://www.xendit.co',NULL),
 ('midtrans','Midtrans','{ID}','{pay_link,qr}','custom','https://midtrans.com','QRIS and cards.'),
 ('paymongo','PayMongo','{PH}','{pay_link,qr,wallet}','custom','https://www.paymongo.com','GCash, Maya and cards.'),
 ('opn','Opn Payments (Omise)','{TH,JP,SG,MY}','{pay_link,qr}','custom','https://www.opn.ooo',NULL),
 ('aba','ABA PayWay','{KH}','{qr,pay_link}','custom','https://www.payway.com.kh','KHQR.'),
 ('vnpay','VNPAY','{VN}','{qr,pay_link}','custom','https://vnpay.vn',NULL),
 ('alipay','Alipay+','{CN,HK,MY,TH,SG,KR}','{qr,wallet}','custom','https://global.alipay.com',NULL),
 ('wechatpay','WeChat Pay','{CN,HK}','{qr,wallet}','custom','https://pay.weixin.qq.com',NULL),
 ('tosspayments','Toss Payments','{KR}','{pay_link,wallet}','custom','https://www.tosspayments.com',NULL),
 ('ecpay','ECPay','{TW}','{pay_link,card_present}','custom','https://www.ecpay.com.tw',NULL),
 ('kaspi','Kaspi Pay','{KZ}','{qr,wallet}','custom','https://kaspi.kz',NULL),
 ('payme','Payme','{UZ}','{qr,wallet}','custom','https://payme.uz',NULL),
 ('bog','Bank of Georgia (iPay)','{GE}','{pay_link,card_present}','custom','https://bankofgeorgia.ge',NULL),
 ('liqpay','LiqPay','{UA}','{pay_link,qr}','custom','https://www.liqpay.ua',NULL),
 ('iyzico','iyzico','{TR}','{pay_link,card_present}','custom','https://www.iyzico.com',NULL),
 ('payu','PayU','{PL,CZ,RO,TR,IN,CO,PE}','{pay_link}','custom','https://payu.com',NULL),
 ('przelewy24','Przelewy24','{PL}','{pay_link}','custom','https://www.przelewy24.pl','BLIK and bank transfers.'),
 ('vipps_mobilepay','Vipps MobilePay','{NO,DK,FI}','{wallet,qr}','custom','https://vippsmobilepay.com',NULL),
 ('twint','TWINT','{CH}','{wallet,qr}','custom','https://www.twint.ch',NULL),
 ('tyro','Tyro','{AU}','{card_present}','custom','https://www.tyro.com',NULL),
 ('windcave','Windcave','{NZ,AU}','{card_present,pay_link}','custom','https://www.windcave.com',NULL),
 ('mercadopago','Mercado Pago','{AR,BR,MX,CL,CO,PE,UY}','{pay_link,qr,card_present}','custom','https://www.mercadopago.com','Point card readers and QR.'),
 ('pagseguro','PagBank (PagSeguro)','{BR}','{card_present,pay_link,qr}','custom','https://pagseguro.uol.com.br','Pix and cards.'),
 ('clip','Clip','{MX}','{card_present,pay_link}','custom','https://clip.mx',NULL),
 ('transbank','Transbank','{CL}','{card_present,pay_link}','custom','https://www.transbank.cl',NULL),
 ('wompi','Wompi','{CO}','{pay_link,qr}','custom','https://wompi.co','Nequi, PSE and cards.'),
 ('niubiz','Niubiz','{PE}','{card_present,pay_link}','custom','https://www.niubiz.com.pe',NULL),
 ('bac','BAC Credomatic','{CR,GT,PA}','{card_present,pay_link}','custom','https://www.baccredomatic.com',NULL),
 ('azul','AZUL','{DO}','{card_present,pay_link}','custom','https://www.azul.com.do',NULL),
 ('fac','First Atlantic Commerce','{JM,TT}','{pay_link}','custom','https://www.fac.bm',NULL)
ON CONFLICT (code) DO UPDATE SET name = EXCLUDED.name, countries = EXCLUDED.countries, methods = EXCLUDED.methods,
  adapter = EXCLUDED.adapter, website = EXCLUDED.website, note = EXCLUDED.note;

-- 3. Card connectors ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS commerce.card_connectors (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider TEXT NOT NULL CHECK (provider IN ('test', 'stripe', 'razorpay', 'custom')),
  partner TEXT REFERENCES core.payment_partners(code) ON DELETE SET NULL,  -- which partner a custom API is for
  mode TEXT NOT NULL DEFAULT 'test' CHECK (mode IN ('test', 'live')),
  config JSONB NOT NULL DEFAULT '{}'::jsonb,   -- non-secret: key id, URLs, header name
  secret_id UUID,                              -- Vault: secret key or auth header value
  is_active BOOLEAN NOT NULL DEFAULT true,
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE commerce.card_connectors ENABLE ROW LEVEL SECURITY;  -- no policies: read through the functions only

CREATE OR REPLACE FUNCTION commerce.card_connectors_secret_cleanup() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF OLD.secret_id IS NOT NULL THEN DELETE FROM vault.secrets WHERE id = OLD.secret_id; END IF;
  RETURN OLD;
END;
$$;
DROP TRIGGER IF EXISTS card_connectors_secret_cleanup ON commerce.card_connectors;
CREATE TRIGGER card_connectors_secret_cleanup AFTER DELETE ON commerce.card_connectors
  FOR EACH ROW EXECUTE FUNCTION commerce.card_connectors_secret_cleanup();

-- Anyone at the till sees which connector is on (never the secret)
CREATE OR REPLACE FUNCTION commerce.card_connector(p_tenant UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c commerce.card_connectors;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO c FROM commerce.card_connectors WHERE tenant_id = p_tenant;
  RETURN jsonb_build_object(
    'connector', CASE WHEN c.tenant_id IS NULL THEN NULL ELSE jsonb_build_object('provider', c.provider, 'partner', c.partner, 'mode', c.mode, 'is_active', c.is_active,
      'config', c.config - 'secret', 'has_secret', c.secret_id IS NOT NULL, 'updated_at', c.updated_at) END,
    'countries', coalesce((SELECT array_agg(t.country ORDER BY NOT t.is_home, t.country) FROM core.tenant_countries t WHERE t.tenant_id = p_tenant), '{}'),
    'partners', coalesce((SELECT jsonb_agg(to_jsonb(p) ORDER BY (p.adapter = 'custom'), p.name) FROM core.payment_partners p), '[]'::jsonb));
END;
$$;

-- Owners and admins set it up. p_secret NULL keeps the saved secret; '' removes it.
CREATE OR REPLACE FUNCTION commerce.save_card_connector(p_tenant UUID, p_provider TEXT, p_mode TEXT, p_config JSONB, p_secret TEXT DEFAULT NULL, p_partner TEXT DEFAULT NULL, p_active BOOLEAN DEFAULT true)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  old UUID;
  v_config JSONB := coalesce(p_config, '{}'::jsonb) - 'secret';
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can set up card payments';
  END IF;
  IF p_provider NOT IN ('test', 'stripe', 'razorpay', 'custom') THEN RAISE EXCEPTION 'Choose a payment provider'; END IF;
  IF p_mode NOT IN ('test', 'live') THEN RAISE EXCEPTION 'Choose test or live'; END IF;
  IF p_provider = 'test' AND p_mode = 'live' THEN RAISE EXCEPTION 'The simulator only runs in test mode'; END IF;
  IF p_partner IS NOT NULL AND NOT EXISTS (SELECT 1 FROM core.payment_partners WHERE code = p_partner) THEN RAISE EXCEPTION 'Unknown payment partner'; END IF;
  IF p_secret IS NOT NULL AND length(p_secret) > 4000 THEN RAISE EXCEPTION 'That key is too long'; END IF;
  IF p_provider = 'stripe' AND p_secret IS NOT NULL AND p_secret <> '' AND p_secret !~ ('^(sk|rk)_' || p_mode || '_') THEN
    RAISE EXCEPTION 'Use a Stripe % secret key (it starts with sk_%_ or rk_%_)', p_mode, p_mode, p_mode;
  END IF;
  IF p_provider = 'razorpay' AND coalesce(v_config->>'key_id', '') !~ ('^rzp_' || p_mode || '_') THEN
    RAISE EXCEPTION 'Use a Razorpay % key id (it starts with rzp_%_)', p_mode, p_mode;
  END IF;
  IF p_provider = 'custom' THEN
    IF coalesce(v_config->>'create_url', '') !~ '^https://\S{4,}$' OR length(v_config->>'create_url') > 500 THEN RAISE EXCEPTION 'The create payment URL must start with https://'; END IF;
    IF coalesce(v_config->>'status_url', '') !~ '^https://\S{4,}$' OR length(v_config->>'status_url') > 500 OR position('{id}' IN v_config->>'status_url') = 0 THEN
      RAISE EXCEPTION 'The status URL must start with https:// and contain {id}';
    END IF;
    IF coalesce(v_config->>'auth_header', 'Authorization') !~ '^[A-Za-z0-9-]{1,60}$' THEN RAISE EXCEPTION 'The header name can only have letters, numbers and dashes'; END IF;
  END IF;

  INSERT INTO commerce.card_connectors (tenant_id, provider, partner, mode, config, is_active, updated_by, updated_at)
  VALUES (p_tenant, p_provider, p_partner, p_mode, v_config, coalesce(p_active, true), auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET provider = EXCLUDED.provider, partner = EXCLUDED.partner, mode = EXCLUDED.mode, config = EXCLUDED.config,
    is_active = EXCLUDED.is_active, updated_by = EXCLUDED.updated_by, updated_at = now();

  SELECT secret_id INTO old FROM commerce.card_connectors WHERE tenant_id = p_tenant;
  IF p_secret = '' AND old IS NOT NULL THEN
    UPDATE commerce.card_connectors SET secret_id = NULL WHERE tenant_id = p_tenant;
    DELETE FROM vault.secrets WHERE id = old;
  ELSIF p_secret IS NOT NULL AND p_secret <> '' THEN
    IF old IS NOT NULL THEN PERFORM vault.update_secret(old, p_secret);
    ELSE UPDATE commerce.card_connectors SET secret_id = vault.create_secret(p_secret, 'card_connector_' || p_tenant, 'Card payment provider key') WHERE tenant_id = p_tenant;
    END IF;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION commerce.remove_card_connector(p_tenant UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin')) THEN
    RAISE EXCEPTION 'Only owners and admins can set up card payments';
  END IF;
  DELETE FROM commerce.card_connectors WHERE tenant_id = p_tenant;
END;
$$;

-- Our server only (needs the server key): the provider settings including the secret
CREATE OR REPLACE FUNCTION commerce.card_server_context(p_key TEXT, p_tenant UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE c commerce.card_connectors; v_secret TEXT;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO c FROM commerce.card_connectors WHERE tenant_id = p_tenant AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Card payments aren’t set up. An owner or admin can connect a provider in Shop settings.'; END IF;
  IF c.secret_id IS NOT NULL THEN SELECT s.decrypted_secret INTO v_secret FROM vault.decrypted_secrets s WHERE s.id = c.secret_id; END IF;
  RETURN jsonb_build_object('provider', c.provider, 'partner', c.partner, 'mode', c.mode, 'config', c.config, 'secret', v_secret,
    'currency', (SELECT coalesce(nullif(s.currency, ''), 'USD') FROM commerce.settings_or_default(p_tenant) s),
    'company', (SELECT t.name FROM public.tenants t WHERE t.id = p_tenant));
END;
$$;

-- 4. Card payments -----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS commerce.card_payments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider TEXT NOT NULL,
  mode TEXT NOT NULL,
  amount NUMERIC(14,2) NOT NULL CHECK (amount > 0),
  currency TEXT NOT NULL,
  reference TEXT NOT NULL,
  provider_ref TEXT,
  pay_url TEXT,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'declined', 'cancelled', 'failed')),
  detail TEXT,
  order_id UUID,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_card_payments_tenant ON commerce.card_payments (tenant_id, created_at DESC);
ALTER TABLE commerce.card_payments ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS member_rows ON commerce.card_payments;
CREATE POLICY member_rows ON commerce.card_payments FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT m.tenant_id FROM public.tenant_members m WHERE m.user_id = (SELECT auth.uid())));
GRANT SELECT ON commerce.card_payments TO authenticated;

-- Written by our server as the provider answers
CREATE OR REPLACE FUNCTION commerce.card_payment_record(p_key TEXT, p_tenant UUID, p_id UUID, p_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r commerce.card_payments;
BEGIN
  PERFORM einvoice.require_server(p_key, p_tenant);
  PERFORM accounting.require_member(p_tenant);
  IF p_id IS NULL THEN
    INSERT INTO commerce.card_payments (tenant_id, provider, mode, amount, currency, reference, provider_ref, pay_url, status, detail, created_by)
    VALUES (p_tenant, p_data->>'provider', p_data->>'mode', (p_data->>'amount')::numeric, upper(p_data->>'currency'), left(p_data->>'reference', 100),
            left(p_data->>'provider_ref', 200), left(p_data->>'pay_url', 1000), coalesce(p_data->>'status', 'pending'), left(p_data->>'detail', 300), auth.uid())
    RETURNING * INTO r;
  ELSE
    UPDATE commerce.card_payments SET status = coalesce(p_data->>'status', status), detail = coalesce(left(p_data->>'detail', 300), detail),
      provider_ref = coalesce(left(p_data->>'provider_ref', 200), provider_ref), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant AND status = 'pending'
    RETURNING * INTO r;
    IF NOT FOUND THEN SELECT * INTO r FROM commerce.card_payments WHERE id = p_id AND tenant_id = p_tenant; END IF;
    IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found'; END IF;
  END IF;
  RETURN to_jsonb(r);
END;
$$;

-- The till links an approved payment to the sale it paid for
CREATE OR REPLACE FUNCTION commerce.link_card_payment(p_tenant UUID, p_payment UUID, p_order UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  UPDATE commerce.card_payments SET order_id = p_order, updated_at = now()
  WHERE id = p_payment AND tenant_id = p_tenant AND status = 'approved' AND order_id IS NULL
    AND EXISTS (SELECT 1 FROM commerce.orders o WHERE o.id = p_order AND o.tenant_id = p_tenant);
END;
$$;

REVOKE ALL ON FUNCTION commerce.card_connector(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.save_card_connector(UUID, TEXT, TEXT, JSONB, TEXT, TEXT, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.remove_card_connector(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.card_server_context(TEXT, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.card_payment_record(TEXT, UUID, UUID, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.link_card_payment(UUID, UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.card_connectors_secret_cleanup() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION commerce.card_connector(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.save_card_connector(UUID, TEXT, TEXT, JSONB, TEXT, TEXT, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.remove_card_connector(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.card_server_context(TEXT, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.card_payment_record(TEXT, UUID, UUID, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.link_card_payment(UUID, UUID, UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
