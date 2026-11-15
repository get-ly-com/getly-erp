# Source for industry-packs-ind4.json: 26 template-mode packs built only on pages that already exist.
# Anything that needs a page we do not have yet goes in "coming", so the pack shows as core_ready, not ready.
import json, pathlib

W = {
    "cust": ("Add your customers", "/saas/crm/contacts"),
    "quote": ("Send quotes", "/saas/crm/quotes"),
    "inv": ("Invoice and collect", "/saas/accounting/customers"),
    "bills": ("Record supplier bills", "/saas/accounting/bills"),
    "stock": ("Load your stock items", "/saas/inventory"),
    "reorder": ("Set reorder levels", "/saas/inventory/reorder"),
    "recv": ("Receive goods from suppliers", "/saas/inventory/receiving"),
    "lots": ("Track batches and expiry", "/saas/inventory/expiry"),
    "serial": ("Track serial numbers", "/saas/inventory/serials"),
    "book": ("Set your services and take bookings", "/saas/scheduler/services"),
    "staff": ("Add your staff and shifts", "/saas/hr"),
    "att": ("Track attendance", "/saas/hr/attendance"),
    "pay": ("Run payroll", "/saas/hr/payroll"),
    "proj": ("Run each job as a project", "/saas/projects"),
    "time": ("Log time against jobs", "/saas/projects/timesheet"),
    "bom": ("Set up bills of materials", "/saas/manufacturing/boms"),
    "mo": ("Plan production orders", "/saas/manufacturing/planning"),
    "qc": ("Record quality checks", "/saas/manufacturing/quality"),
    "maint": ("Schedule equipment maintenance", "/saas/manufacturing/maintenance"),
    "plans": ("Set up recurring plans", "/saas/subscriptions/plans"),
    "rent": ("Rent out items and track returns", "/saas/subscriptions/rentals"),
    "shop": ("Sell at the counter", "/saas/shop/register"),
    "products": ("Publish your products", "/saas/shop/products"),
    "deliv": ("Dispatch deliveries", "/saas/field/dispatch"),
    "jobs": ("Send crews to jobs", "/saas/field/dispatch"),
    "fleet": ("Register your vehicles", "/saas/field/vehicles"),
    "assets": ("Register fixed assets", "/saas/accounting/assets"),
    "recruit": ("Track candidates", "/saas/hr/recruitment"),
    "contracts": ("Store client contracts", "/saas/projects/contracts"),
}


def P(code, name, sector, desc, voc, kpis, roles, wf, coming):
    c, cs, i, is_ = voc
    return dict(code=code, name=name, sector=sector, description=desc,
                vocabulary=dict(customer=c, customers=cs, item=i, items=is_),
                kpis=kpis, roles=roles,
                workflows=[dict(title=W[k][0], href=W[k][1]) for k in wf], coming=coming)


packs = [
    P("physiotherapy", "Physiotherapy and rehab", "Healthcare", "Session bookings, treatment packages, therapist schedules and patient invoicing.", ("Patient", "Patients", "Session", "Sessions"), ["Sessions this week", "Therapist utilisation %", "Package sessions unused", "Unpaid invoices"], ["Clinic manager", "Physiotherapist", "Front desk"], ["cust", "book", "plans", "inv", "staff", "pay"], ["Treatment plans and progress notes"]),
    P("optical", "Optician and eyewear", "Healthcare", "Frame and lens stock, eye test bookings, lab orders and counter sales.", ("Patient", "Patients", "Frame", "Frames"), ["Eye tests booked", "Frames in stock", "Average sale", "Lab orders pending"], ["Optometrist", "Dispenser", "Store manager"], ["cust", "book", "stock", "serial", "shop", "inv"], ["Prescription records", "Lens lab order tracking"]),
    P("elder_care", "Nursing home and elder care", "Healthcare", "Resident monthly fees, care staff rosters, supplies stock and family billing.", ("Resident", "Residents", "Care item", "Care items"), ["Occupancy %", "Fees overdue", "Staff hours this week", "Supplies below reorder"], ["Home manager", "Care lead", "Care assistant", "Finance officer"], ["cust", "plans", "inv", "staff", "att", "pay", "stock", "reorder"], ["Care plans and medication rounds"]),
    P("home_healthcare", "Home healthcare agency", "Healthcare", "Home visits, carer routes, timesheets and invoicing to families or payers.", ("Client", "Clients", "Visit", "Visits"), ["Visits completed", "Missed visits", "Carer hours", "Unpaid invoices"], ["Agency manager", "Scheduler", "Carer"], ["cust", "jobs", "time", "inv", "staff", "pay"], ["Visit notes and care plans"]),
    P("childcare", "Daycare and nursery", "Education", "Monthly fees, attendance, staff ratios and parent billing.", ("Parent", "Parents", "Place", "Places"), ["Children enrolled", "Fees overdue", "Attendance today", "Staff on shift"], ["Nursery manager", "Room lead", "Practitioner"], ["cust", "plans", "inv", "staff", "att", "pay"], ["Child attendance register and parent app"]),
    P("driving_school", "Driving school", "Education", "Lesson bookings, instructor diaries, lesson packages and training cars.", ("Learner", "Learners", "Lesson", "Lessons"), ["Lessons booked", "Instructor utilisation %", "Packages unused", "Test passes"], ["Owner", "Instructor", "Office admin"], ["cust", "book", "plans", "fleet", "inv", "pay"], ["Test booking and pass tracking"]),
    P("food_processing", "Food and beverage processing", "Manufacturing", "Recipes, batch production, lot traceability, expiry and quality checks.", ("Customer", "Customers", "Product", "Products"), ["Batches produced", "Yield %", "Stock near expiry", "QC failures"], ["Plant manager", "Production supervisor", "QA officer"], ["bom", "mo", "lots", "qc", "recv", "inv"], ["HACCP checklists"]),
    P("beverage_bottling", "Water and beverage bottling", "Manufacturing", "Bottling runs, returnable crates, route delivery and dealer invoicing.", ("Dealer", "Dealers", "Product", "Products"), ["Cases produced", "Crates outstanding", "Deliveries today", "Dealer balance"], ["Plant manager", "Route supervisor", "Driver"], ["bom", "mo", "qc", "deliv", "fleet", "inv"], ["Returnable crate deposits"]),
    P("dairy_poultry", "Dairy and poultry farm", "Agriculture", "Feed stock, daily production, animal health costs and buyer sales.", ("Buyer", "Buyers", "Product", "Products"), ["Daily output", "Feed cost per unit", "Mortality %", "Buyer balance"], ["Farm manager", "Supervisor", "Vet"], ["stock", "reorder", "proj", "inv", "staff", "pay"], ["Flock and herd records"]),
    P("furniture", "Furniture making and showroom", "Manufacturing", "Made-to-order pieces, materials, workshop jobs, showroom sales and delivery.", ("Customer", "Customers", "Piece", "Pieces"), ["Orders in workshop", "Materials cost %", "Deliveries due", "Deposits held"], ["Owner", "Workshop lead", "Sales"], ["quote", "bom", "mo", "shop", "deliv", "inv"], []),
    P("steel_fabrication", "Steel and metal fabrication", "Manufacturing", "Job quotes, material cutting, job costing, quality and site installs.", ("Client", "Clients", "Job", "Jobs"), ["Jobs in progress", "Margin per job", "Steel in stock (t)", "Overdue jobs"], ["Operations manager", "Estimator", "Fabricator"], ["quote", "bom", "mo", "time", "qc", "inv"], ["Cutting lists and nesting"]),
    P("plastics_chemicals", "Plastics and chemicals", "Manufacturing", "Formulations, batch production, lots, safety and bulk sales.", ("Customer", "Customers", "Product", "Products"), ["Batches produced", "Scrap %", "Lots on hold", "Machine downtime"], ["Plant manager", "Chemist", "Safety officer"], ["bom", "mo", "lots", "qc", "maint", "inv"], ["Safety data sheets"]),
    P("pharma_mfg", "Pharmaceutical manufacturing", "Manufacturing", "Batch records, lot and expiry control, quality release and distributor sales.", ("Distributor", "Distributors", "Product", "Products"), ["Batches released", "Batches on QC hold", "Stock near expiry", "Deviations"], ["Plant head", "QA head", "Production pharmacist"], ["bom", "mo", "lots", "qc", "maint", "inv"], ["GMP batch records and e-signatures"]),
    P("engineering_consult", "Engineering and architecture firm", "Professional services", "Fee proposals, project stages, timesheets and stage invoicing.", ("Client", "Clients", "Project", "Projects"), ["Billable hours %", "Work in progress", "Fees invoiced", "Overdue invoices"], ["Principal", "Project lead", "Engineer"], ["quote", "contracts", "proj", "time", "inv", "recruit"], []),
    P("hardware_building", "Hardware and building materials", "Retail and trade", "Counter and trade sales, bulk stock, contractor credit and site delivery.", ("Customer", "Customers", "Item", "Items"), ["Sales today", "Stock value", "Trade credit outstanding", "Deliveries due"], ["Store manager", "Counter staff", "Driver"], ["stock", "reorder", "shop", "quote", "deliv", "inv"], []),
    P("auto_parts", "Auto parts distributor", "Retail and trade", "Part numbers, bins, workshop customers and van sales.", ("Customer", "Customers", "Part", "Parts"), ["Parts in stock", "Fill rate %", "Workshop balance", "Slow movers"], ["Branch manager", "Parts counter", "Van rep"], ["stock", "reorder", "recv", "shop", "quote", "inv"], ["Vehicle fitment lookup"]),
    P("bookstore_stationery", "Books and stationery", "Retail and trade", "Titles, school book lists, counter sales and online orders.", ("Customer", "Customers", "Title", "Titles"), ["Sales today", "Titles in stock", "School orders", "Slow movers"], ["Store manager", "Cashier", "Buyer"], ["stock", "reorder", "shop", "products", "inv"], ["School book list ordering"]),
    P("equipment_rental", "Equipment and tool rental", "Services", "Rentals out and back, deposits, servicing and damage charges.", ("Customer", "Customers", "Equipment", "Equipment"), ["Utilisation %", "Items out", "Overdue returns", "Repairs pending"], ["Depot manager", "Counter staff", "Technician"], ["serial", "rent", "maint", "deliv", "inv"], []),
    P("travel_agency", "Travel agency and tour operator", "Services", "Trip quotes, bookings, supplier payments and customer instalments.", ("Traveller", "Travellers", "Trip", "Trips"), ["Trips booked", "Margin %", "Supplier balance", "Deposits held"], ["Agency manager", "Travel consultant", "Accounts"], ["cust", "quote", "proj", "bills", "inv"], ["Flight and hotel supplier feeds"]),
    P("recruitment", "Recruitment and staffing", "Professional services", "Client jobs, candidate pipeline, placements, temp timesheets and billing.", ("Client", "Clients", "Placement", "Placements"), ["Open roles", "Placements this month", "Temp hours billed", "Fee income"], ["Director", "Recruiter", "Payroll officer"], ["cust", "recruit", "contracts", "time", "inv", "pay"], []),
    P("cleaning_facility", "Cleaning and facility management", "Services", "Site contracts, crew rosters, recurring visits, supplies and monthly billing.", ("Client", "Clients", "Site", "Sites"), ["Active sites", "Visits done", "Crew hours", "Supplies cost %"], ["Operations manager", "Supervisor", "Cleaner"], ["contracts", "plans", "jobs", "att", "stock", "pay"], ["Site checklists with photos"]),
    P("waste_recycling", "Waste and recycling", "Services", "Collection routes, bins, weighed loads, recycled stock and customer billing.", ("Customer", "Customers", "Load", "Loads"), ["Collections today", "Tonnes collected", "Recycled stock", "Overdue bills"], ["Operations manager", "Route planner", "Driver"], ["plans", "jobs", "fleet", "stock", "inv"], ["Weighbridge tickets"]),
    P("photography_studio", "Photography and studio", "Services", "Shoot bookings, packages, deposits, edits and print sales.", ("Client", "Clients", "Shoot", "Shoots"), ["Shoots booked", "Deposits held", "Edits pending", "Average package"], ["Owner", "Photographer", "Editor"], ["cust", "book", "quote", "proj", "inv"], ["Client gallery delivery"]),
    P("car_rental", "Car rental", "Transport", "Fleet, rental agreements, deposits, servicing and damage charges.", ("Renter", "Renters", "Car", "Cars"), ["Fleet utilisation %", "Cars out", "Overdue returns", "Cars in service"], ["Branch manager", "Rental agent", "Mechanic"], ["fleet", "rent", "maint", "inv", "staff"], ["Damage check-out and check-in photos"]),
    P("coworking", "Co-working space", "Property", "Desk and office memberships, meeting room bookings and monthly billing.", ("Member", "Members", "Space", "Spaces"), ["Occupancy %", "Members", "Room bookings", "Overdue fees"], ["Community manager", "Front desk"], ["cust", "plans", "book", "inv"], ["Door access integration"]),
    P("water_utility", "Water supply and utility", "Utilities", "Customer connections, meter readings, monthly billing and network maintenance.", ("Customer", "Customers", "Connection", "Connections"), ["Connections", "Billed volume", "Collection rate %", "Leaks reported"], ["Utility manager", "Meter reader", "Field technician"], ["cust", "plans", "inv", "jobs", "maint", "assets"], ["Meter reading import and tiered tariffs"]),
]
assert len(packs) == 26 and len({p["code"] for p in packs}) == 26
pathlib.Path(__file__).with_name("industry-packs-ind4.json").write_text(json.dumps(packs, indent=1, ensure_ascii=False), encoding="utf-8")
print("ok", len(packs))
