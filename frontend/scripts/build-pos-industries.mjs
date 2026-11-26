// Builds supabase-migration-1573-pos-industries.sql: 100 retail and hospitality POS profiles.
// Each profile switches on till features, quick keys and the follow-up messages that suit the trade.
//   node frontend/scripts/build-pos-industries.mjs
// Feature codes the register understands (pages/dashboard/shop/register.tsx):
//   age_check:<min age>, serials, warranty:<months>, service_ticket:<label>:<days to ready>, rental:<days>,
//   measurements:<field|field|...>, delivery, gift_note, instalments
// Links to existing screens: weighed, prescriptions, menu, tables, kitchen, jewellery, car_wash, parking, bookings, loyalty, gift_cards
import { writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const DAY = 1440;
// Follow-up presets: event, name, delay, text
const F = {
  thanks: { event: 'pos.sale_completed', name: 'Receipt and thank you', delay: 0, sms: 'Thanks for shopping at {store}, {first_name}. Receipt #{number}: {currency} {total}.' },
  review: { event: 'pos.sale_completed', name: 'How did we do?', delay: DAY, sms: 'Hi {first_name}, thanks for visiting {store} yesterday. How did we do? Just reply to this message.' },
  refill: { event: 'pos.sale_completed', name: 'Refill reminder (25 days)', delay: 25 * DAY, sms: 'Hi {first_name}, your medicine from {store} may be running low. Reply or pop in and we will have your refill ready.' },
  eyetest: { event: 'pos.sale_completed', name: 'Eye test due (1 year)', delay: 365 * DAY, sms: 'Hi {first_name}, it has been a year since your visit to {store}. Time for your eye test. Reply to book.' },
  rebook28: { event: 'pos.sale_completed', name: 'Time to rebook (4 weeks)', delay: 28 * DAY, sms: 'Hi {first_name}, it has been 4 weeks since your visit to {store}. Ready for the next one? Reply to book.' },
  rebook21: { event: 'pos.sale_completed', name: 'Time for a trim (3 weeks)', delay: 21 * DAY, sms: 'Hi {first_name}, time for a fresh cut? Reply to book your next visit at {store}.' },
  rebook14: { event: 'pos.sale_completed', name: 'Time to rebook (2 weeks)', delay: 14 * DAY, sms: 'Hi {first_name}, ready for your next visit to {store}? Reply to book.' },
  reorder30: { event: 'pos.sale_completed', name: 'Running low? (30 days)', delay: 30 * DAY, sms: 'Hi {first_name}, running low on what you bought at {store} last month? Reply and we will set it aside for you.' },
  reorder60: { event: 'pos.sale_completed', name: 'Time to restock (60 days)', delay: 60 * DAY, sms: 'Hi {first_name}, time to restock? {store} has your favourites in. Reply to reserve.' },
  service180: { event: 'pos.sale_completed', name: 'Service check (6 months)', delay: 180 * DAY, sms: 'Hi {first_name}, it is 6 months since your visit to {store}. Book a free check-up by replying to this message.' },
  service365: { event: 'pos.sale_completed', name: 'Yearly check (12 months)', delay: 365 * DAY, sms: 'Hi {first_name}, a year has passed since your purchase at {store}. Reply to book a yearly check.' },
  ticket: { event: 'pos.ticket_created', name: 'Drop-off confirmation', delay: 0, sms: 'Hi {first_name}, {store} has your item. Ticket {ticket}. We expect it ready by {pickup_date}.' },
  ready: { event: 'pos.ticket_ready', name: 'Ready to collect', delay: 0, sms: 'Good news {first_name}, your item at {store} is ready to collect. Ticket {ticket}.' },
  rental: { event: 'pos.rental_due', name: 'Rental due back tomorrow', delay: 0, sms: 'Hi {first_name}, a reminder that your rental from {store} is due back on {return_date}.' },
  warranty: { event: 'pos.warranty_ending', name: 'Warranty ending soon', delay: 0, sms: 'Hi {first_name}, the warranty on your purchase from {store} ends on {warranty_end}. Reply if anything needs looking at.' },
  winback: { event: 'pos.sale_completed', name: 'We miss you (90 days)', delay: 90 * DAY, sms: 'Hi {first_name}, we have not seen you at {store} for a while. Come back this week and say this message for a treat.' },
  care7: { event: 'pos.sale_completed', name: 'Care tips (7 days)', delay: 7 * DAY, sms: 'Hi {first_name}, how is your new purchase from {store}? Reply with any questions and we will help.' }
};

// [code, name, sector, features, quick keys, follow-ups, receipt note, return days]
const I = [
  // Food and grocery retail
  ['grocery', 'Supermarket and grocery', 'Food and grocery', 'weighed loyalty gift_cards', 'Fruit|Vegetables|Dairy|Bakery|Drinks|Frozen', 'thanks winback', 'Keep your receipt for returns.', 7],
  ['convenience', 'Convenience store', 'Food and grocery', 'age_check:18 loyalty', 'Drinks|Snacks|Tobacco|Top-up|Newspapers', 'thanks', null, 7],
  ['butcher', 'Butcher', 'Food and grocery', 'weighed delivery', 'Beef|Lamb|Chicken|Mince|Sausages', 'thanks reorder30', 'Keep refrigerated.', 0],
  ['bakery', 'Bakery', 'Food and grocery', 'weighed delivery gift_note', 'Bread|Cakes|Pastries|Custom order', 'thanks review', null, 0],
  ['fishmonger', 'Fishmonger', 'Food and grocery', 'weighed', 'Fresh fish|Shellfish|Fillets|Smoked', 'thanks', 'Keep refrigerated.', 0],
  ['greengrocer', 'Greengrocer', 'Food and grocery', 'weighed delivery', 'Fruit|Vegetables|Herbs|Boxes', 'thanks reorder30', null, 0],
  ['deli', 'Delicatessen', 'Food and grocery', 'weighed menu gift_note', 'Cheese|Cured meats|Olives|Sandwiches', 'thanks review', null, 0],
  ['liquor', 'Liquor store', 'Food and grocery', 'age_check:21 loyalty delivery', 'Beer|Wine|Spirits|Mixers|Ice', 'thanks reorder60', 'Please drink responsibly.', 14],
  ['wine', 'Wine shop', 'Food and grocery', 'age_check:21 loyalty gift_note delivery', 'Red|White|Rose|Sparkling|Gift boxes', 'thanks reorder60', 'Please drink responsibly.', 14],
  ['health_food', 'Health food and organic store', 'Food and grocery', 'weighed loyalty', 'Organic|Gluten free|Supplements|Bulk', 'thanks reorder30', null, 14],
  ['sweets', 'Sweet shop and confectionery', 'Food and grocery', 'weighed gift_note', 'Chocolate|Pick and mix|Gift boxes|Mithai', 'thanks', null, 0],
  ['tea_coffee', 'Tea and coffee retailer', 'Food and grocery', 'weighed loyalty gift_note', 'Coffee beans|Ground|Loose tea|Accessories', 'thanks reorder30', null, 14],
  ['world_grocery', 'Halal and world foods grocery', 'Food and grocery', 'weighed loyalty delivery', 'Rice|Spices|Halal meat|Frozen|Drinks', 'thanks reorder30', null, 7],
  ['farm_shop', 'Farm shop', 'Food and grocery', 'weighed loyalty', 'Eggs|Meat|Veg boxes|Preserves', 'thanks reorder30', null, 0],
  ['dates', 'Dates and nuts shop', 'Food and grocery', 'weighed gift_note delivery', 'Dates|Nuts|Dried fruit|Gift trays', 'thanks reorder60', null, 0],
  // Food service
  ['cafe', 'Cafe and coffee shop', 'Food service', 'menu loyalty', 'Coffee|Tea|Pastries|Sandwiches|Cold drinks', 'thanks winback', null, 0],
  ['quick_service', 'Quick service restaurant', 'Food service', 'menu kitchen loyalty delivery', 'Burgers|Wraps|Sides|Drinks|Meals', 'thanks winback', null, 0],
  ['restaurant', 'Full service restaurant', 'Food service', 'menu kitchen tables bookings', 'Starters|Mains|Desserts|Drinks', 'thanks review', null, 0],
  ['bar', 'Bar and pub', 'Food service', 'menu tables age_check:21', 'Draught|Bottles|Spirits|Soft drinks|Snacks', 'thanks', 'Please drink responsibly.', 0],
  ['juice_bar', 'Juice and smoothie bar', 'Food service', 'menu loyalty', 'Juices|Smoothies|Bowls|Shots', 'thanks winback', null, 0],
  ['ice_cream', 'Ice cream and dessert parlour', 'Food service', 'menu loyalty', 'Scoops|Sundaes|Shakes|Waffles', 'thanks', null, 0],
  ['food_truck', 'Food truck', 'Food service', 'menu', 'Mains|Sides|Drinks', 'thanks', null, 0],
  ['pizzeria', 'Pizzeria and takeaway', 'Food service', 'menu kitchen delivery', 'Pizza|Sides|Desserts|Drinks|Deals', 'thanks winback', null, 0],
  ['bubble_tea', 'Bubble tea shop', 'Food service', 'menu loyalty', 'Milk tea|Fruit tea|Toppings|Snacks', 'thanks winback', null, 0],
  ['shawarma', 'Shawarma and grill', 'Food service', 'menu kitchen delivery', 'Shawarma|Grills|Platters|Juices', 'thanks winback', null, 0],
  // Health and beauty
  ['pharmacy', 'Pharmacy', 'Health and beauty', 'prescriptions loyalty', 'Prescriptions|Pain relief|Vitamins|Baby|Skin care', 'thanks refill', 'Ask your pharmacist about side effects.', 14],
  ['optician', 'Optician', 'Health and beauty', 'measurements:Right SPH|Right CYL|Right AXIS|Left SPH|Left CYL|Left AXIS|PD service_ticket:Glasses:7 bookings instalments', 'Frames|Lenses|Contact lenses|Sunglasses|Eye test', 'ticket ready eyetest', null, 30],
  ['cosmetics', 'Cosmetics and beauty store', 'Health and beauty', 'loyalty gift_note gift_cards', 'Makeup|Skin care|Hair|Fragrance', 'thanks reorder60', null, 14],
  ['perfume', 'Perfume shop', 'Health and beauty', 'loyalty gift_note gift_cards', 'Men|Women|Gift sets|Samples', 'thanks reorder60', null, 14],
  ['oud_attar', 'Oud and attar house', 'Health and beauty', 'weighed gift_note loyalty', 'Oud oil|Attar|Bakhoor|Burners|Gift sets', 'thanks reorder60', null, 7],
  ['supplements', 'Vitamins and supplements', 'Health and beauty', 'loyalty', 'Protein|Vitamins|Pre-workout|Weight', 'thanks reorder30', null, 14],
  ['hair_salon', 'Hair salon', 'Health and beauty', 'bookings loyalty gift_cards', 'Cut|Colour|Blow dry|Treatments|Products', 'thanks rebook28', null, 0],
  ['barber', 'Barber shop', 'Health and beauty', 'bookings loyalty', 'Haircut|Beard|Shave|Kids cut|Products', 'thanks rebook21', null, 0],
  ['nail_salon', 'Nail salon', 'Health and beauty', 'bookings loyalty gift_cards', 'Manicure|Pedicure|Gel|Acrylics|Nail art', 'thanks rebook14', null, 0],
  ['spa', 'Spa and massage', 'Health and beauty', 'bookings gift_cards gift_note', 'Massage|Facial|Body|Packages|Vouchers', 'thanks rebook28 review', null, 0],
  ['medical_supplies', 'Medical and mobility supplies', 'Health and beauty', 'serials warranty:12 rental:30 delivery instalments', 'Mobility|Daily living|Monitors|Rental', 'thanks rental warranty', null, 14],
  // Fashion
  ['boutique', 'Clothing boutique', 'Fashion', 'gift_note loyalty gift_cards', 'Dresses|Tops|Bottoms|Outerwear|Accessories', 'thanks winback', 'Exchanges within 14 days with receipt.', 14],
  ['menswear', 'Menswear', 'Fashion', 'measurements:Chest|Waist|Inside leg|Collar service_ticket:Alteration:5 loyalty', 'Suits|Shirts|Trousers|Shoes|Accessories', 'thanks ticket ready', null, 14],
  ['womenswear', 'Womenswear', 'Fashion', 'gift_note loyalty', 'Dresses|Tops|Bottoms|Occasion|Accessories', 'thanks winback', null, 14],
  ['kidswear', 'Children\'s clothing', 'Fashion', 'gift_note loyalty', 'Baby|Girls|Boys|School|Shoes', 'thanks', null, 30],
  ['shoes', 'Shoe store', 'Fashion', 'loyalty gift_cards', 'Men|Women|Kids|Sports|Care', 'thanks care7', null, 30],
  ['sportswear', 'Sportswear', 'Fashion', 'loyalty', 'Running|Gym|Football|Swim|Kids', 'thanks winback', null, 30],
  ['lingerie', 'Lingerie and swimwear', 'Fashion', 'measurements:Band|Cup gift_note', 'Bras|Briefs|Nightwear|Swim', 'thanks', 'Hygiene items cannot be returned.', 14],
  ['bridal', 'Bridal and occasion wear', 'Fashion', 'measurements:Bust|Waist|Hips|Length service_ticket:Fitting:21 instalments', 'Gowns|Veils|Accessories|Alterations', 'ticket ready', null, 0],
  ['abaya', 'Abaya and modest fashion', 'Fashion', 'measurements:Length|Shoulder|Sleeve service_ticket:Tailoring:5 gift_note loyalty', 'Abayas|Shaylas|Kaftans|Jalabiya|Accessories', 'thanks ticket ready', null, 7],
  ['tailor', 'Tailor and alterations', 'Fashion', 'measurements:Chest|Waist|Hips|Inside leg|Length|Sleeve service_ticket:Alteration:5', 'Alteration|Hemming|Made to measure|Repairs', 'ticket ready', null, 0],
  ['jewellery', 'Jewellery store', 'Fashion', 'jewellery serials warranty:12 service_ticket:Repair:10 instalments gift_note', 'Rings|Necklaces|Earrings|Bracelets|Gold|Repairs', 'thanks ticket ready warranty', null, 14],
  ['watches', 'Watch shop', 'Fashion', 'serials warranty:24 service_ticket:Service:14 gift_note instalments', 'Watches|Straps|Batteries|Servicing', 'thanks ticket ready warranty', null, 14],
  ['handbags', 'Handbags and accessories', 'Fashion', 'gift_note loyalty', 'Handbags|Wallets|Belts|Scarves|Sunglasses', 'thanks', null, 14],
  ['school_uniform', 'School uniform shop', 'Fashion', 'measurements:Age|Chest|Waist loyalty', 'Shirts|Trousers|Skirts|Jumpers|PE kit', 'thanks', null, 30],
  // Home and garden
  ['furniture', 'Furniture store', 'Home and garden', 'delivery warranty:24 instalments', 'Sofas|Beds|Dining|Storage|Outdoor', 'thanks warranty', null, 14],
  ['home_decor', 'Home decor', 'Home and garden', 'gift_note delivery loyalty', 'Lighting|Cushions|Rugs|Wall art|Candles', 'thanks', null, 30],
  ['kitchenware', 'Kitchenware and cookware', 'Home and garden', 'gift_note warranty:12', 'Pans|Knives|Bakeware|Gadgets|Tableware', 'thanks', null, 30],
  ['hardware', 'Hardware store', 'Home and garden', 'weighed rental:1 loyalty', 'Tools|Fixings|Plumbing|Electrical|Hire', 'thanks rental', null, 30],
  ['paint', 'Paint and decorating', 'Home and garden', 'measurements:Colour code|Finish|Litres loyalty', 'Paint|Brushes|Wallpaper|Prep', 'thanks', 'Tinted paint cannot be returned.', 14],
  ['garden_centre', 'Garden centre and nursery', 'Home and garden', 'delivery loyalty gift_cards', 'Plants|Seeds|Compost|Tools|Garden furniture', 'thanks care7', null, 14],
  ['florist', 'Florist', 'Home and garden', 'delivery gift_note', 'Bouquets|Plants|Wedding|Sympathy|Delivery', 'thanks review', null, 0],
  ['lighting', 'Lighting store', 'Home and garden', 'warranty:24 delivery', 'Ceiling|Lamps|Bulbs|Outdoor|Smart', 'thanks warranty', null, 30],
  ['mattress', 'Mattress and bed store', 'Home and garden', 'delivery warranty:60 instalments', 'Mattresses|Beds|Pillows|Bedding', 'thanks care7 warranty', null, 30],
  ['flooring', 'Flooring and tiles', 'Home and garden', 'measurements:Room|Square metres|Pattern delivery', 'Tiles|Laminate|Carpet|Vinyl|Adhesive', 'thanks', null, 14],
  ['appliances', 'Home appliance store', 'Home and garden', 'serials warranty:24 delivery instalments', 'Fridges|Washers|Cookers|Small appliances|Air conditioning', 'thanks warranty service365', null, 14],
  ['building_supplies', 'Building supplies', 'Home and garden', 'weighed delivery rental:1', 'Timber|Cement|Bricks|Insulation|Plant hire', 'thanks rental', null, 14],
  // Electronics and tech
  ['mobile_phones', 'Mobile phone store', 'Electronics and tech', 'serials warranty:12 instalments', 'Phones|Cases|Chargers|SIM and top-up|Screen protectors', 'thanks warranty', null, 14],
  ['computers', 'Computer store', 'Electronics and tech', 'serials warranty:12 service_ticket:Repair:5 instalments', 'Laptops|Desktops|Monitors|Accessories|Repairs', 'thanks ticket ready warranty', null, 14],
  ['electronics', 'Consumer electronics', 'Electronics and tech', 'serials warranty:12 delivery instalments', 'TV|Audio|Gaming|Cameras|Smart home', 'thanks warranty', null, 14],
  ['phone_repair', 'Phone and device repair', 'Electronics and tech', 'serials service_ticket:Repair:2 warranty:3', 'Screens|Batteries|Charging ports|Diagnostics|Accessories', 'ticket ready warranty', null, 0],
  ['cameras', 'Camera and photo store', 'Electronics and tech', 'serials warranty:12 rental:3', 'Cameras|Lenses|Tripods|Memory|Hire', 'thanks rental warranty', null, 14],
  ['video_games', 'Video game store', 'Electronics and tech', 'serials age_check:18 loyalty', 'Consoles|Games|Accessories|Pre-owned|Gift cards', 'thanks', null, 14],
  ['music_instruments', 'Music instruments', 'Electronics and tech', 'serials warranty:12 rental:30 service_ticket:Setup:3 instalments', 'Guitars|Keys|Drums|Strings|Rental', 'thanks rental ticket ready', null, 14],
  // Auto and transport
  ['auto_parts', 'Auto parts', 'Auto and transport', 'serials warranty:12', 'Filters|Brakes|Batteries|Oils|Lights', 'thanks', null, 30],
  ['tyres', 'Tyre and fitting centre', 'Auto and transport', 'measurements:Plate|Tyre size|Mileage warranty:12 bookings', 'Tyres|Fitting|Alignment|Puncture repair', 'thanks service180', null, 0],
  ['car_wash', 'Car wash and detailing', 'Auto and transport', 'car_wash loyalty', 'Exterior|Full valet|Interior|Subscriptions', 'thanks rebook14', null, 0],
  ['motorcycle', 'Motorcycle parts and gear', 'Auto and transport', 'serials warranty:12 service_ticket:Service:3', 'Helmets|Clothing|Parts|Servicing', 'thanks ticket ready service180', null, 14],
  ['bike_shop', 'Bicycle shop', 'Auto and transport', 'serials warranty:12 service_ticket:Service:3 rental:1', 'Bikes|Parts|Clothing|Servicing|Hire', 'thanks ticket ready service180', null, 14],
  ['fuel_station', 'Fuel station shop', 'Auto and transport', 'age_check:18 loyalty', 'Fuel|Drinks|Snacks|Car care|Tobacco', 'thanks', null, 0],
  ['parking', 'Parking operator', 'Auto and transport', 'parking', 'Hourly|Daily|Monthly|Validation', 'thanks', null, 0],
  // Hobby and leisure
  ['bookstore', 'Bookstore', 'Hobby and leisure', 'gift_note loyalty gift_cards', 'Fiction|Non-fiction|Children|Stationery|Orders', 'thanks winback', null, 30],
  ['islamic_books', 'Islamic books and gifts', 'Hobby and leisure', 'gift_note loyalty', 'Quran|Books|Prayer mats|Tasbih|Gifts', 'thanks', null, 14],
  ['toys', 'Toy store', 'Hobby and leisure', 'gift_note loyalty', 'Baby|Games|Outdoor|Building|Dolls', 'thanks', null, 30],
  ['stationery', 'Stationery and office supplies', 'Hobby and leisure', 'loyalty delivery', 'Pens|Paper|Filing|Ink|School', 'thanks reorder60', null, 30],
  ['art_supplies', 'Art supplies', 'Hobby and leisure', 'loyalty', 'Paint|Brushes|Canvas|Paper|Drawing', 'thanks', null, 30],
  ['craft_fabric', 'Craft and fabric store', 'Hobby and leisure', 'measurements:Metres|Width loyalty', 'Fabric|Yarn|Sewing|Haberdashery|Kits', 'thanks', 'Cut fabric cannot be returned.', 14],
  ['sporting_goods', 'Sporting goods', 'Hobby and leisure', 'serials loyalty service_ticket:Stringing:2', 'Fitness|Rackets|Team sports|Cycling|Water sports', 'thanks ticket ready', null, 30],
  ['outdoor', 'Outdoor and camping', 'Hobby and leisure', 'rental:7 loyalty', 'Tents|Clothing|Footwear|Cooking|Hire', 'thanks rental', null, 30],
  ['pet_store', 'Pet store', 'Hobby and leisure', 'loyalty delivery bookings', 'Dog|Cat|Fish|Small pets|Grooming', 'thanks reorder30', null, 14],
  ['gift_shop', 'Gift and souvenir shop', 'Hobby and leisure', 'gift_note', 'Souvenirs|Cards|Gifts|Wrapping', 'thanks', null, 14],
  ['party_supplies', 'Party supplies', 'Hobby and leisure', 'rental:3 gift_note delivery', 'Balloons|Tableware|Decorations|Costumes|Hire', 'thanks rental', null, 7],
  ['collectibles', 'Comics and collectibles', 'Hobby and leisure', 'serials loyalty', 'Comics|Trading cards|Figures|Board games', 'thanks', null, 14],
  ['music_store', 'Music and vinyl store', 'Hobby and leisure', 'loyalty', 'Vinyl|CDs|Turntables|Merch', 'thanks', null, 14],
  // Services and specialty retail
  ['dry_cleaner', 'Dry cleaner and laundry', 'Services and specialty', 'service_ticket:Cleaning:2 delivery loyalty', 'Shirts|Suits|Dresses|Bedding|Wash and fold', 'ticket ready', null, 0],
  ['tobacco_vape', 'Tobacco and vape shop', 'Services and specialty', 'age_check:21 loyalty', 'E-liquids|Devices|Coils|Tobacco|Accessories', 'thanks reorder30', 'Sale to minors is against the law.', 7],
  ['thrift', 'Second-hand and charity shop', 'Services and specialty', 'gift_note', 'Clothing|Books|Homeware|Electricals', 'thanks', null, 7],
  ['antiques', 'Antiques and vintage', 'Services and specialty', 'serials delivery gift_note instalments', 'Furniture|Ceramics|Jewellery|Art', 'thanks', null, 0],
  ['duty_free', 'Duty free and travel retail', 'Services and specialty', 'age_check:18 gift_note', 'Fragrance|Liquor|Tobacco|Confectionery|Electronics', 'thanks', null, 0],
  ['museum_shop', 'Museum and attraction shop', 'Services and specialty', 'gift_note', 'Tickets|Souvenirs|Books|Kids', 'thanks review', null, 14],
  ['print_copy', 'Print and copy shop', 'Services and specialty', 'service_ticket:Job:1 delivery', 'Printing|Copying|Binding|Signs|Photos', 'ticket ready', null, 0],
  ['key_shoe_repair', 'Key cutting and shoe repair', 'Services and specialty', 'service_ticket:Repair:3', 'Keys|Shoe repair|Engraving|Watch batteries', 'ticket ready', null, 0],
  ['equipment_rental', 'Equipment and tool hire', 'Services and specialty', 'serials rental:1 delivery', 'Power tools|Access|Garden|Party|Cleaning', 'rental thanks', null, 0],
  ['baby_store', 'Baby and nursery store', 'Services and specialty', 'serials warranty:12 delivery gift_note', 'Prams|Car seats|Nursery|Feeding|Clothing', 'thanks warranty', null, 30],
  ['gym_shop', 'Gym and club pro shop', 'Services and specialty', 'loyalty bookings', 'Memberships|Supplements|Apparel|Classes', 'thanks winback', null, 14]
];

if (I.length !== 100) throw new Error(`Expected 100 industries, have ${I.length}`);
const codes = new Set(I.map((i) => i[0]));
if (codes.size !== 100) throw new Error('Duplicate industry code');

const q = (v) => (v === null || v === undefined ? 'NULL' : `'${String(v).replace(/'/g, "''")}'`);
const arr = (list) => `ARRAY[${list.map(q).join(', ')}]::text[]`;

const rows = I.map(([code, name, sector, features, keys, follows, note, returns], n) => {
  const feats = features.split(/ (?=[a-z_]+(?:[: ]|$))/).filter(Boolean);
  const fu = follows.split(' ').filter(Boolean);
  fu.forEach((k) => { if (!F[k]) throw new Error(`Unknown follow-up ${k} in ${code}`); });
  return `  (${q(code)}, ${q(name)}, ${q(sector)}, ${arr(feats)}, ${arr(keys.split('|'))}, ${arr(fu)}, ${q(note)}, ${returns}, ${n + 1})`;
});
const presets = Object.entries(F).map(([k, f]) => `  (${q(k)}, ${q(f.event)}, ${q(f.name)}, ${f.delay}, ${q(f.sms)})`);

const sql = `-- 1573 Retail POS for 100 industries (generated by frontend/scripts/build-pos-industries.mjs; edit the script, not this file)
--   commerce.pos_industries   the catalog: features the till switches on, quick keys, follow-up messages, return days
--   commerce.pos_profile      which industry each company runs (and any features it turned off)
--   commerce.pos_sale_extras  what the till captured beyond the sale: serials, ID check, warranty, tickets, rentals, measurements
-- Follow-ups become messaging hub rules (1570), so they go out by SMS, WhatsApp or email like everything else.

CREATE TABLE IF NOT EXISTS commerce.pos_industries (
  code TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  sector TEXT NOT NULL,
  features TEXT[] NOT NULL DEFAULT '{}',
  quick_keys TEXT[] NOT NULL DEFAULT '{}',
  followups TEXT[] NOT NULL DEFAULT '{}',
  receipt_note TEXT,
  return_days INT NOT NULL DEFAULT 14,
  sort INT NOT NULL DEFAULT 100
);
ALTER TABLE commerce.pos_industries ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS pos_industries_read ON commerce.pos_industries;
CREATE POLICY pos_industries_read ON commerce.pos_industries FOR SELECT TO authenticated USING (true);
GRANT SELECT ON commerce.pos_industries TO authenticated;

CREATE TABLE IF NOT EXISTS commerce.pos_followups (
  key TEXT PRIMARY KEY,
  event_key TEXT NOT NULL REFERENCES core.msg_events(key),
  name TEXT NOT NULL,
  delay_minutes INT NOT NULL DEFAULT 0,
  sms_body TEXT NOT NULL
);
ALTER TABLE commerce.pos_followups ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS pos_followups_read ON commerce.pos_followups;
CREATE POLICY pos_followups_read ON commerce.pos_followups FOR SELECT TO authenticated USING (true);
GRANT SELECT ON commerce.pos_followups TO authenticated;

INSERT INTO commerce.pos_followups (key, event_key, name, delay_minutes, sms_body) VALUES
${presets.join(',\n')}
ON CONFLICT (key) DO UPDATE SET event_key = excluded.event_key, name = excluded.name, delay_minutes = excluded.delay_minutes, sms_body = excluded.sms_body;

INSERT INTO commerce.pos_industries (code, name, sector, features, quick_keys, followups, receipt_note, return_days, sort) VALUES
${rows.join(',\n')}
ON CONFLICT (code) DO UPDATE SET name = excluded.name, sector = excluded.sector, features = excluded.features, quick_keys = excluded.quick_keys,
  followups = excluded.followups, receipt_note = excluded.receipt_note, return_days = excluded.return_days, sort = excluded.sort;

CREATE TABLE IF NOT EXISTS commerce.pos_profile (
  tenant_id UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  industry_code TEXT NOT NULL REFERENCES commerce.pos_industries(code),
  features_off TEXT[] NOT NULL DEFAULT '{}',
  quick_keys TEXT[],
  receipt_note TEXT,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE commerce.pos_profile ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS commerce.pos_sale_extras (
  order_id UUID PRIMARY KEY REFERENCES commerce.orders(id) ON DELETE CASCADE,
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  industry_code TEXT,
  age_checked_by UUID,
  min_age INT,
  serials JSONB NOT NULL DEFAULT '[]',
  warranty_months INT CHECK (warranty_months BETWEEN 0 AND 240),
  warranty_end DATE,
  measurements JSONB NOT NULL DEFAULT '{}',
  ticket TEXT,
  ticket_label TEXT,
  ticket_details TEXT,
  pickup_on DATE,
  ticket_status TEXT CHECK (ticket_status IN ('open', 'ready', 'collected')),
  ready_at TIMESTAMPTZ,
  collected_at TIMESTAMPTZ,
  rental_return_on DATE,
  returned_at TIMESTAMPTZ,
  delivery_on DATE,
  delivery_address TEXT,
  gift_note TEXT,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS pos_sale_extras_open ON commerce.pos_sale_extras (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS pos_sale_extras_rental ON commerce.pos_sale_extras (rental_return_on) WHERE returned_at IS NULL AND rental_return_on IS NOT NULL;
CREATE INDEX IF NOT EXISTS pos_sale_extras_warranty ON commerce.pos_sale_extras (warranty_end) WHERE warranty_end IS NOT NULL;
ALTER TABLE commerce.pos_sale_extras ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION commerce.pos_is_admin(p_tenant UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND role IN ('owner', 'admin'))
$$;

CREATE OR REPLACE FUNCTION commerce.pos_industry_list()
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(jsonb_agg(to_jsonb(i) || jsonb_build_object('followup_details',
      (SELECT coalesce(jsonb_agg(to_jsonb(f) ORDER BY array_position(i.followups, f.key)), '[]') FROM commerce.pos_followups f WHERE f.key = ANY (i.followups)))
    ORDER BY i.sort), '[]') FROM commerce.pos_industries i
$$;

CREATE OR REPLACE FUNCTION commerce.pos_profile_get(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE p commerce.pos_profile; i commerce.pos_industries;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO p FROM commerce.pos_profile WHERE tenant_id = p_tenant;
  IF NOT FOUND THEN RETURN jsonb_build_object('industry', NULL, 'can_edit', commerce.pos_is_admin(p_tenant)); END IF;
  SELECT * INTO i FROM commerce.pos_industries WHERE code = p.industry_code;
  RETURN jsonb_build_object(
    'can_edit', commerce.pos_is_admin(p_tenant),
    'industry', to_jsonb(i) || jsonb_build_object('followup_details',
      (SELECT coalesce(jsonb_agg(to_jsonb(f) ORDER BY array_position(i.followups, f.key)), '[]') FROM commerce.pos_followups f WHERE f.key = ANY (i.followups))),
    'features', (SELECT coalesce(jsonb_agg(f), '[]') FROM unnest(i.features) f WHERE split_part(f, ':', 1) <> ALL (p.features_off)),
    'features_off', to_jsonb(p.features_off),
    'quick_keys', to_jsonb(coalesce(p.quick_keys, i.quick_keys)),
    'receipt_note', coalesce(p.receipt_note, i.receipt_note),
    'followups_installed', (SELECT count(*) FROM core.msg_rules r WHERE r.tenant_id = p_tenant AND r.source LIKE 'industry:' || i.code || '%'),
    'open_tickets', (SELECT count(*) FROM commerce.pos_sale_extras x WHERE x.tenant_id = p_tenant AND x.ticket_status IN ('open', 'ready')),
    'rentals_out', (SELECT count(*) FROM commerce.pos_sale_extras x WHERE x.tenant_id = p_tenant AND x.rental_return_on IS NOT NULL AND x.returned_at IS NULL));
END $$;

-- Choose the industry; optionally install its follow-up messages as hub rules (SMS on; the admin can add WhatsApp or email)
CREATE OR REPLACE FUNCTION commerce.pos_profile_set(p_tenant UUID, p_code TEXT, p_features_off TEXT[] DEFAULT '{}',
  p_quick_keys TEXT[] DEFAULT NULL, p_receipt_note TEXT DEFAULT NULL, p_install_followups BOOLEAN DEFAULT true)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE i commerce.pos_industries; f commerce.pos_followups; v_keys TEXT[];
BEGIN
  IF NOT commerce.pos_is_admin(p_tenant) THEN RAISE EXCEPTION 'Only owners and admins can change the till setup'; END IF;
  SELECT * INTO i FROM commerce.pos_industries WHERE code = p_code;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose your industry'; END IF;
  SELECT array_agg(left(btrim(k), 40)) INTO v_keys FROM unnest(coalesce(p_quick_keys, '{}')) k WHERE btrim(k) <> '';
  IF cardinality(v_keys) > 12 THEN RAISE EXCEPTION 'Up to 12 quick keys'; END IF;
  INSERT INTO commerce.pos_profile (tenant_id, industry_code, features_off, quick_keys, receipt_note, updated_by, updated_at)
    VALUES (p_tenant, p_code, coalesce(p_features_off, '{}'), v_keys, nullif(left(btrim(coalesce(p_receipt_note, '')), 300), ''), auth.uid(), now())
    ON CONFLICT (tenant_id) DO UPDATE SET industry_code = excluded.industry_code, features_off = excluded.features_off,
      quick_keys = excluded.quick_keys, receipt_note = excluded.receipt_note, updated_by = excluded.updated_by, updated_at = now();

  IF p_install_followups THEN
    -- Replace untouched rules from an earlier industry; rules the admin edited stay
    DELETE FROM core.msg_rules WHERE tenant_id = p_tenant AND source LIKE 'industry:%' AND source NOT LIKE '% (edited)';
    FOR f IN SELECT x.* FROM commerce.pos_followups x WHERE x.key = ANY (i.followups) ORDER BY array_position(i.followups, x.key) LOOP
      INSERT INTO core.msg_rules (tenant_id, event_key, name, channels, delay_minutes, sms_body, email_subject, email_body, active, source, created_by)
        VALUES (p_tenant, f.event_key, left(f.name, 120), ARRAY['sms'], f.delay_minutes, f.sms_body,
          left(f.name, 180) || ' | {store}', f.sms_body, true, 'industry:' || i.code, auth.uid());
    END LOOP;
  END IF;
  RETURN commerce.pos_profile_get(p_tenant);
END $$;

-- After the till saves a sale: keep what the industry asked for and raise the matching events
CREATE OR REPLACE FUNCTION commerce.pos_sale_extras_save(p_tenant UUID, p_order UUID, p_data JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  o commerce.orders;
  d JSONB := coalesce(p_data, '{}'::jsonb);
  v_ticket TEXT;
  v_months INT := nullif(d->>'warranty_months', '')::int;
  v_pickup DATE := nullif(d->>'pickup_on', '')::date;
  v_return DATE := nullif(d->>'rental_return_on', '')::date;
  v_delivery DATE := nullif(d->>'delivery_on', '')::date;
  v_ind TEXT;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO o FROM commerce.orders WHERE id = p_order AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Sale not found'; END IF;
  SELECT industry_code INTO v_ind FROM commerce.pos_profile WHERE tenant_id = p_tenant;
  IF v_months IS NOT NULL AND v_months NOT BETWEEN 0 AND 240 THEN RAISE EXCEPTION 'Warranty can be up to 240 months'; END IF;
  IF jsonb_typeof(coalesce(d->'serials', '[]')) <> 'array' OR jsonb_array_length(coalesce(d->'serials', '[]')) > 200 THEN RAISE EXCEPTION 'Too many serial numbers'; END IF;
  IF coalesce((d->>'ticket')::boolean, false) THEN v_ticket := 'T-' || o.number; END IF;

  INSERT INTO commerce.pos_sale_extras (order_id, tenant_id, industry_code, age_checked_by, min_age, serials, warranty_months, warranty_end,
      measurements, ticket, ticket_label, ticket_details, pickup_on, ticket_status, rental_return_on, delivery_on, delivery_address, gift_note, created_by)
    VALUES (o.id, p_tenant, v_ind,
      CASE WHEN coalesce((d->>'age_checked')::boolean, false) THEN auth.uid() END, nullif(d->>'min_age', '')::int,
      coalesce(d->'serials', '[]'), v_months, CASE WHEN v_months > 0 THEN (o.created_at::date + make_interval(months => v_months))::date END,
      CASE WHEN jsonb_typeof(d->'measurements') = 'object' THEN d->'measurements' ELSE '{}'::jsonb END,
      v_ticket, left(d->>'ticket_label', 60), left(d->>'ticket_details', 1000), v_pickup, CASE WHEN v_ticket IS NOT NULL THEN 'open' END,
      v_return, v_delivery, left(d->>'delivery_address', 500), left(d->>'gift_note', 500), auth.uid())
    ON CONFLICT (order_id) DO NOTHING;

  IF v_ticket IS NOT NULL THEN
    PERFORM core.msg_event_safe(p_tenant, 'pos.ticket_created',
      jsonb_build_object('customer_name', o.customer_name, 'phone', coalesce(nullif(d->>'phone', ''), o.phone), 'email', coalesce(nullif(d->>'email', ''), o.email),
        'number', o.number::text, 'ticket', v_ticket, 'pickup_date', coalesce(to_char(v_pickup, 'Dy DD Mon'), 'soon'),
        'details', coalesce(left(d->>'ticket_details', 300), d->>'ticket_label', '')),
      'commerce.pos_sale_extras', o.id::text);
  END IF;
  -- A number typed at the till for a walk-in sale: keep it on the order so later messages reach them
  -- and raise the sale event again so the receipt and follow-ups that were skipped for want of a number go out
  IF (nullif(d->>'phone', '') IS NOT NULL AND o.phone IS NULL) OR (nullif(d->>'email', '') IS NOT NULL AND o.email IS NULL) THEN
    UPDATE commerce.orders SET phone = coalesce(phone, left(nullif(d->>'phone', ''), 40)), email = coalesce(email, left(lower(nullif(d->>'email', '')), 254))
      WHERE id = o.id RETURNING * INTO o;
    DELETE FROM core.msg_outbox WHERE tenant_id = p_tenant AND source_table = 'commerce.orders' AND source_id = o.id::text
      AND status = 'skipped' AND error IN ('No valid mobile number', 'No valid email address');
    PERFORM core.msg_event_safe(p_tenant, 'pos.sale_completed', jsonb_build_object('customer_name', o.customer_name, 'phone', o.phone, 'email', o.email,
      'number', o.number::text, 'total', core.msg_money(o.total), 'currency', o.currency, 'order_id', o.id, 'date', to_char(o.created_at, 'DD Mon YYYY')),
      'commerce.orders', o.id::text);
  END IF;
  PERFORM core.msg_kick();
  RETURN jsonb_build_object('ticket', v_ticket);
END $$;

CREATE OR REPLACE FUNCTION commerce.pos_tickets(p_tenant UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'tickets', (SELECT coalesce(jsonb_agg(jsonb_build_object('order_id', x.order_id, 'number', o.number, 'ticket', x.ticket, 'label', x.ticket_label,
        'details', x.ticket_details, 'pickup_on', x.pickup_on, 'status', x.ticket_status, 'ready_at', x.ready_at, 'collected_at', x.collected_at,
        'customer_name', o.customer_name, 'phone', o.phone, 'email', o.email, 'total', o.total, 'currency', o.currency, 'created_at', x.created_at,
        'measurements', x.measurements, 'serials', x.serials) ORDER BY (x.ticket_status = 'collected'), x.pickup_on NULLS LAST, x.created_at DESC), '[]')
      FROM commerce.pos_sale_extras x JOIN commerce.orders o ON o.id = x.order_id
      WHERE x.tenant_id = p_tenant AND x.ticket IS NOT NULL AND (x.ticket_status <> 'collected' OR x.collected_at > now() - interval '30 days')),
    'rentals', (SELECT coalesce(jsonb_agg(jsonb_build_object('order_id', x.order_id, 'number', o.number, 'return_on', x.rental_return_on, 'returned_at', x.returned_at,
        'customer_name', o.customer_name, 'phone', o.phone, 'serials', x.serials, 'overdue', x.returned_at IS NULL AND x.rental_return_on < current_date)
        ORDER BY (x.returned_at IS NOT NULL), x.rental_return_on), '[]')
      FROM commerce.pos_sale_extras x JOIN commerce.orders o ON o.id = x.order_id
      WHERE x.tenant_id = p_tenant AND x.rental_return_on IS NOT NULL AND (x.returned_at IS NULL OR x.returned_at > now() - interval '30 days')),
    'warranties', (SELECT coalesce(jsonb_agg(jsonb_build_object('order_id', x.order_id, 'number', o.number, 'warranty_end', x.warranty_end,
        'customer_name', o.customer_name, 'serials', x.serials) ORDER BY x.warranty_end), '[]')
      FROM commerce.pos_sale_extras x JOIN commerce.orders o ON o.id = x.order_id
      WHERE x.tenant_id = p_tenant AND x.warranty_end >= current_date AND x.warranty_end < current_date + 90));
END $$;

CREATE OR REPLACE FUNCTION commerce.pos_ticket_set(p_tenant UUID, p_order UUID, p_action TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE x commerce.pos_sale_extras; o commerce.orders;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO x FROM commerce.pos_sale_extras WHERE order_id = p_order AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Ticket not found'; END IF;
  SELECT * INTO o FROM commerce.orders WHERE id = p_order;
  IF p_action = 'ready' THEN
    IF x.ticket IS NULL THEN RAISE EXCEPTION 'This sale has no ticket'; END IF;
    UPDATE commerce.pos_sale_extras SET ticket_status = 'ready', ready_at = now() WHERE order_id = p_order;
    PERFORM core.msg_event_safe(p_tenant, 'pos.ticket_ready',
      jsonb_build_object('customer_name', o.customer_name, 'phone', o.phone, 'email', o.email, 'number', o.number::text, 'ticket', x.ticket,
        'details', coalesce(x.ticket_details, x.ticket_label, '')), 'commerce.pos_sale_extras', p_order::text);
    PERFORM core.msg_kick();
  ELSIF p_action = 'collected' THEN
    UPDATE commerce.pos_sale_extras SET ticket_status = 'collected', collected_at = now() WHERE order_id = p_order;
  ELSIF p_action = 'reopen' THEN
    UPDATE commerce.pos_sale_extras SET ticket_status = 'open', ready_at = NULL, collected_at = NULL WHERE order_id = p_order;
  ELSIF p_action = 'returned' THEN
    UPDATE commerce.pos_sale_extras SET returned_at = now() WHERE order_id = p_order;
  ELSE
    RAISE EXCEPTION 'Unknown action';
  END IF;
  RETURN commerce.pos_tickets(p_tenant);
END $$;

-- Every morning: rentals due back tomorrow, warranties ending in 30 days, invoices one day overdue
CREATE OR REPLACE FUNCTION core.msg_daily()
RETURNS INT LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r RECORD; n INT := 0;
BEGIN
  FOR r IN SELECT x.*, o.customer_name, o.phone, o.email, o.number FROM commerce.pos_sale_extras x JOIN commerce.orders o ON o.id = x.order_id
           WHERE x.returned_at IS NULL AND x.rental_return_on = current_date + 1 LOOP
    n := n + core.msg_event_safe(r.tenant_id, 'pos.rental_due', jsonb_build_object('customer_name', r.customer_name, 'phone', r.phone, 'email', r.email,
      'number', r.number::text, 'return_date', to_char(r.rental_return_on, 'Dy DD Mon')), 'commerce.pos_sale_extras', 'rental:' || r.order_id);
  END LOOP;
  FOR r IN SELECT x.*, o.customer_name, o.phone, o.email, o.number FROM commerce.pos_sale_extras x JOIN commerce.orders o ON o.id = x.order_id
           WHERE x.warranty_end = current_date + 30 LOOP
    n := n + core.msg_event_safe(r.tenant_id, 'pos.warranty_ending', jsonb_build_object('customer_name', r.customer_name, 'phone', r.phone, 'email', r.email,
      'number', r.number::text, 'warranty_end', to_char(r.warranty_end, 'DD Mon YYYY')), 'commerce.pos_sale_extras', 'warranty:' || r.order_id);
  END LOOP;
  FOR r IN SELECT i.*, c.phone AS c_phone, c.email AS c_email, c.name AS c_name FROM accounting.invoices i LEFT JOIN accounting.customers c ON c.id = i.customer_id
           WHERE i.due_date = current_date - 1 AND i.status IN ('sent', 'partial')
             AND i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0) > 0
             AND EXISTS (SELECT 1 FROM core.msg_rules m WHERE m.tenant_id = i.tenant_id AND m.event_key = 'accounting.invoice_overdue' AND m.active) LOOP
    n := n + core.msg_event_safe(r.tenant_id, 'accounting.invoice_overdue', jsonb_build_object('customer_name', coalesce(r.customer_name, r.c_name),
      'phone', r.c_phone, 'email', coalesce(r.customer_email, r.c_email), 'number', r.invoice_number, 'currency', r.currency,
      'balance', core.msg_money(r.amount - coalesce(r.amount_paid, 0) - coalesce(r.amount_credited, 0)), 'due_date', to_char(r.due_date, 'DD Mon YYYY')),
      'accounting.invoices', 'overdue:' || r.id);
  END LOOP;
  RETURN n;
END $$;

REVOKE ALL ON FUNCTION commerce.pos_is_admin(UUID), core.msg_daily() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION commerce.pos_industry_list(), commerce.pos_profile_get(UUID), commerce.pos_profile_set(UUID, TEXT, TEXT[], TEXT[], TEXT, BOOLEAN),
  commerce.pos_sale_extras_save(UUID, UUID, JSONB), commerce.pos_tickets(UUID), commerce.pos_ticket_set(UUID, UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION commerce.pos_industry_list(), commerce.pos_profile_get(UUID), commerce.pos_profile_set(UUID, TEXT, TEXT[], TEXT[], TEXT, BOOLEAN),
  commerce.pos_sale_extras_save(UUID, UUID, JSONB), commerce.pos_tickets(UUID), commerce.pos_ticket_set(UUID, UUID, TEXT) TO authenticated;

DO $$ BEGIN
  PERFORM cron.unschedule('messages-hub-daily') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'messages-hub-daily');
  PERFORM cron.schedule('messages-hub-daily', '15 7 * * *', 'SELECT core.msg_daily()');
END $$;
`;

const here = dirname(fileURLToPath(import.meta.url));
const out = join(here, '..', '..', 'supabase-migration-1573-pos-industries.sql');
writeFileSync(out, sql);
console.log(`Wrote ${out} (${I.length} industries, ${sql.length} bytes)`);
