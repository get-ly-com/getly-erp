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


# ---- Record types (migration 431 records engine, page /saas/accounting/records) ----
def F(key, label, type="text", options=None, required=False):
    f = {"key": key, "label": label, "type": type}
    if options: f["options"] = options
    if required: f["required"] = True
    return f


def T(code, name, link, fields, sign=False, photos=False, **extra):
    return dict(code=code, name=name, link=link, sign=sign, photos=photos, fields=fields, **extra)


PASS = ["Pass", "Fail"]
RT = {
    "physiotherapy": [
        T("treatment_plan", "Treatment plan", "customer", [F("condition", "Condition", required=True), F("goals", "Goals", "longtext"), F("sessions", "Sessions planned", "number"), F("review_on", "Review date", "date")], sign=True),
        T("session_note", "Session note", "customer", [F("pain_before", "Pain before (0-10)", "number"), F("pain_after", "Pain after (0-10)", "number"), F("treatment", "Treatment given", "longtext", required=True), F("home_exercises", "Home exercises", "longtext")], sign=True)],
    "optical": [
        T("prescription", "Prescription", "customer", [F("od_sph", "Right SPH", "number"), F("od_cyl", "Right CYL", "number"), F("od_axis", "Right axis", "number"), F("os_sph", "Left SPH", "number"), F("os_cyl", "Left CYL", "number"), F("os_axis", "Left axis", "number"), F("add", "Add", "number"), F("pd", "PD (mm)", "number"), F("expires_on", "Valid until", "date")], sign=True),
        T("lab_order", "Lens lab order", "customer", [F("lab", "Lab", required=True), F("lens", "Lens type", required=True), F("coating", "Coatings"), F("stage", "Stage", "select", ["Sent", "At lab", "Received", "Fitted", "Collected"], True)])],
    "elder_care": [
        T("care_plan", "Care plan", "customer", [F("needs", "Care needs", "longtext", required=True), F("diet", "Diet"), F("mobility", "Mobility", "select", ["Independent", "Walking aid", "Wheelchair", "Bed-bound"]), F("review_on", "Review date", "date")], sign=True),
        T("medication_round", "Medication round", "customer", [F("medicine", "Medicine", required=True), F("dose", "Dose", required=True), F("given", "Given", "check", required=True), F("reason_missed", "Reason if not given")], sign=True)],
    "home_healthcare": [
        T("visit_note", "Visit note", "customer", [F("arrived", "Arrived at"), F("left", "Left at"), F("tasks", "Tasks done", "longtext", required=True), F("concerns", "Concerns", "longtext")], sign=True, photos=True),
        T("care_plan", "Care plan", "customer", [F("needs", "Care needs", "longtext", required=True), F("visits_per_week", "Visits per week", "number"), F("review_on", "Review date", "date")], sign=True)],
    "childcare": [
        T("attendance", "Daily register", "customer", [F("child", "Child", required=True), F("date", "Date", "date", required=True), F("in_time", "Arrived"), F("out_time", "Left"), F("collected_by", "Collected by"), F("notes", "Notes", "longtext")])],
    "driving_school": [
        T("driving_test", "Driving test", "customer", [F("test_on", "Test date", "date", required=True), F("centre", "Test centre"), F("result", "Result", "select", ["Booked", "Passed", "Failed"], True), F("faults", "Faults", "number")])],
    "food_processing": [
        T("haccp_check", "HACCP check", "item", [F("ccp", "Control point", "select", ["Receiving", "Cooking", "Cooling", "Chilled storage", "Metal detection", "Packing"], True), F("reading", "Reading (temp °C or value)", "number", required=True), F("limit", "Critical limit"), F("within_limit", "Within limit", "check", required=True), F("action", "Corrective action", "longtext")], sign=True)],
    "beverage_bottling": [
        T("crates", "Crate movement", "customer", [F("crates_out", "Crates delivered", "number"), F("crates_in", "Crates returned", "number"), F("deposit", "Deposit taken", "number")], balance={"out": "crates_out", "in": "crates_in", "label": "Crates with customer"})],
    "dairy_poultry": [
        T("flock_record", "Flock and herd daily record", "none", [F("batch", "Flock or herd", required=True), F("date", "Date", "date", required=True), F("head_count", "Head count", "number"), F("mortality", "Deaths", "number"), F("feed_kg", "Feed used (kg)", "number"), F("output", "Eggs or milk (litres)", "number"), F("health", "Health notes", "longtext")])],
    "steel_fabrication": [
        T("cutting_list", "Cutting list", "customer", [F("job_ref", "Job reference", required=True), F("material", "Material and section", required=True), F("pieces", "Pieces (length x qty, one per line)", "longtext", required=True), F("stock_length", "Stock length (mm)", "number")], photos=True)],
    "plastics_chemicals": [
        T("sds", "Safety data sheet", "item", [F("hazard", "Hazard class", "select", ["None", "Flammable", "Corrosive", "Toxic", "Oxidiser", "Irritant"], True), F("ppe", "PPE needed"), F("storage", "Storage rules", "longtext"), F("revised_on", "Revised on", "date")], photos=True)],
    "pharma_mfg": [
        T("batch_record", "GMP batch record", "item", [F("batch_no", "Batch number", required=True), F("made_on", "Manufactured on", "date", required=True), F("expires_on", "Expiry", "date", required=True), F("quantity", "Quantity made", "number"), F("steps", "Steps and checks", "longtext"), F("deviation", "Deviations", "longtext"), F("release", "QA decision", "select", ["Pending", "Released", "Rejected"], True)], sign=True, photos=True)],
    "auto_parts": [
        T("fitment", "Vehicle fitment", "item", [F("make", "Make", required=True), F("model", "Model", required=True), F("year_from", "From year", "number"), F("year_to", "To year", "number"), F("engine", "Engine")])],
    "bookstore_stationery": [
        T("book_list", "School book list", "customer", [F("grade", "Class or grade", required=True), F("year", "School year"), F("titles", "Titles (one per line)", "longtext", required=True)])],
    "travel_agency": [
        T("booking", "Supplier booking", "customer", [F("supplier", "Supplier", required=True), F("ref", "Booking reference (PNR)", required=True), F("service", "Service", "select", ["Flight", "Hotel", "Transfer", "Tour", "Visa", "Insurance"], True), F("travel_on", "Travel date", "date"), F("cost", "Cost", "number")])],
    "cleaning_facility": [
        T("site_check", "Site checklist", "customer", [F("area", "Area", required=True), F("floors", "Floors done", "check"), F("washrooms", "Washrooms done", "check"), F("bins", "Bins emptied", "check"), F("issues", "Issues", "longtext")], sign=True, photos=True)],
    "waste_recycling": [
        T("weighbridge", "Weighbridge ticket", "customer", [F("vehicle", "Vehicle", required=True), F("material", "Material", "select", ["General waste", "Paper", "Plastic", "Metal", "Glass", "Organic", "Construction"], True), F("gross_kg", "Gross (kg)", "number", required=True), F("tare_kg", "Tare (kg)", "number", required=True)])],
    "photography_studio": [
        T("gallery", "Client gallery", "customer", [F("shoot", "Shoot", required=True), F("shot_on", "Shot on", "date"), F("note", "Note to the client", "longtext")], photos=True)],
    "car_rental": [
        T("vehicle_check", "Check-out and check-in", "customer", [F("vehicle", "Vehicle registration", required=True), F("direction", "Check", "select", ["Out", "In"], True), F("odometer", "Odometer", "number"), F("fuel", "Fuel", "select", ["Empty", "1/4", "1/2", "3/4", "Full"]), F("damage", "Damage noted", "longtext")], sign=True, photos=True)],
    "water_utility": [
        T("meter_reading", "Meter reading", "customer", [F("meter", "Meter number", required=True), F("reading", "Reading", "number", required=True), F("read_on", "Read on", "date", required=True)], photos=True, delta={"field": "reading", "label": "Usage since last reading"})],
}
# What the records engine now covers; anything left needs a separate integration or build.
STILL_COMING = {
    "childcare": ["Parent app"],
    "travel_agency": ["Flight and hotel supplier feeds"],
    "coworking": ["Door access integration"],
}
for p in packs:
    types = RT.get(p["code"])
    if types:
        p["record_types"] = types
        p["workflows"].append({"title": "Keep records: " + ", ".join(t["name"] for t in types), "href": "/saas/accounting/records"})
    if p["coming"]:
        p["coming"] = STILL_COMING.get(p["code"], [])
pathlib.Path(__file__).with_name("industry-packs-ind4.json").write_text(json.dumps(packs, indent=1, ensure_ascii=False), encoding="utf-8")
print("ok", len(packs))
