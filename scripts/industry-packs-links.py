# Generates supabase-migration-443-industry-pack-links.sql: the page each go-live step opens,
# for the 48 packs from migration 170 (the ind3/ind4 packs carry their own workflow_links).
# Step titles must match the pack's live `workflows` list; the migration refuses to change a pack whose list differs.
# Every href must be a real page under frontend/pages (query strings are ignored for that check).
import json, pathlib

LINKS = {
    "accounting_firm": [("Add clients", "/saas/crm/companies"), ("Add their filing deadlines as tasks", "/saas/crm/tasks"),
                        ("Send an engagement letter for e-signature", "/saas/docs/sign"), ("Bill monthly fees", "/saas/accounting/recurring")],
    "agency": [("Add clients", "/saas/crm/companies"), ("Start a project with a budget", "/saas/projects"),
               ("Log a week of time", "/saas/projects/timesheet"), ("Set up a monthly retainer", "/saas/accounting/recurring")],
    "agriculture": [("Add fields as projects", "/saas/projects/farm"), ("Add seed, fertiliser and feed stock", "/saas/inventory"),
                    ("Record input use", "/saas/projects/farm"), ("Record a harvest sale", "/saas/accounting")],
    "auto_workshop": [("Add bays and mechanics", "/saas/field/workshop"), ("Add parts and labour rates", "/saas/inventory"),
                      ("Open a job card", "/saas/field/workshop"), ("Send the estimate for approval", "/saas/field/estimates")],
    "bakery_catering": [("Add recipes as bills of materials", "/saas/manufacturing/boms"), ("Plan tomorrow's production", "/saas/manufacturing/planning"),
                        ("Create a catering quote", "/saas/crm/quotes"), ("Take a deposit", "/saas/accounting")],
    "cloud_kitchen": [("Add each brand's menu", "/saas/shop/products"), ("Add ingredient recipes", "/saas/shop/food-cost"),
                      ("Record a test delivery order", "/saas/shop/delivery"), ("Track platform fees", "/saas/shop/channels")],
    "commodity_trading": [("Add commodities and grades", "/saas/inventory/commodity"), ("Record a purchase contract", "/saas/inventory/commodity"),
                          ("Receive into the warehouse", "/saas/inventory/receiving"), ("Record a sale contract", "/saas/inventory/commodity")],
    "community_religious": [("Import members", "/saas/import"), ("Set up recurring giving", "/saas/subscriptions/plans"),
                            ("Record a Zakat or Sadaqah donation", "/saas/accounting/funds"), ("Publish an event", "/saas/scheduler")],
    "construction": [("Create a job with a budget", "/saas/projects"), ("Add subcontractors as suppliers", "/saas/accounting/vendors"),
                     ("Raise a purchase request for materials", "/saas/inventory/requests"), ("Invoice a progress stage", "/saas/projects")],
    "courier_transport": [("Add drivers as field technicians", "/saas/field/settings"), ("Add delivery job types", "/saas/field/settings"),
                          ("Dispatch a first delivery", "/saas/field/dispatch"), ("Issue fuel cards", "/saas/spend/issuing")],
    "dental": [("Add dentists and chairs", "/saas/scheduler/hours"), ("Add treatments and fees", "/saas/scheduler/services"),
               ("Publish the booking page", "/saas/scheduler/settings"), ("Send recall reminders", "/saas/scheduler/follow-up")],
    "diagnostic_lab": [("Add your test catalogue", "/saas/scheduler/services"), ("Add reagents with expiry", "/saas/inventory/expiry"),
                       ("Book a sample collection", "/saas/scheduler/lab"), ("Send a report", "/saas/scheduler/lab-report")],
    "ecommerce_brand": [("Publish your online store", "/saas/shop"), ("Add shipping rates", "/saas/shop/shipping"),
                        ("Create a discount code", "/saas/shop/discounts"), ("Connect social accounts", "/saas/social/accounts")],
    "education": [("Add classes", "/saas/school"), ("Add students with their parents", "/saas/school/parents"),
                  ("Set fee plans as subscriptions", "/saas/subscriptions/plans"), ("Send the first fee notice", "/saas/accounting/reminders")],
    "electronics": [("Add products and their warranty months", "/saas/shop/products"), ("Set up repair job types", "/saas/field/settings"),
                    ("Make a test sale", "/saas/shop/register"), ("Connect card payments", "/saas/shop/settings")],
    "events_venue": [("Add your halls as bookable resources", "/saas/scheduler/hours"), ("Create event packages", "/saas/scheduler/services"),
                     ("Take a deposit on a booking", "/saas/scheduler"), ("Set staff rosters", "/saas/shop/shifts")],
    "fashion": [("Create styles with size and colour variants", "/saas/shop/products"), ("Set season tags", "/saas/shop/products"),
                ("Set your returns and exchange policy", "/saas/shop/settings"), ("Launch a loyalty offer", "/saas/shop/settings")],
    "franchise": [("Add each branch as a location", "/saas/inventory/locations"), ("Set one price list for all branches", "/saas/crm/pricing"),
                  ("Give each branch manager their own access", "/saas/team"), ("Compare branches on Analytics", "/saas/analytics")],
    "garments": [("Create styles with size variants", "/saas/shop/products"), ("Add fabric and trims to the bill of materials", "/saas/manufacturing/boms"),
                 ("Release a work order", "/saas/manufacturing"), ("Add subcontractors as suppliers", "/saas/manufacturing/job-work")],
    "grocery": [("Import products with barcodes", "/saas/import"), ("Turn on lot and expiry tracking", "/saas/inventory/expiry"),
                ("Set supplier reorder levels", "/saas/inventory/reorder"), ("Run a first stock count", "/saas/inventory/counts")],
    "gym_fitness": [("Create membership plans", "/saas/subscriptions/plans"), ("Add classes to the schedule", "/saas/scheduler/services"),
                    ("Sign up a first member", "/saas/subscriptions"), ("Turn on renewal reminders", "/saas/subscriptions/settings")],
    "healthcare": [("Add doctors and their hours", "/saas/scheduler/hours"), ("Publish the booking page", "/saas/scheduler/settings"),
                   ("Add services and fees", "/saas/scheduler/services"), ("Send appointment reminders", "/saas/scheduler/follow-up")],
    "hospitality": [("Add each room as a bookable resource", "/saas/scheduler/hotel"), ("Set room rates", "/saas/scheduler/hotel"),
                    ("Take a test booking", "/saas/scheduler/stay"), ("Add restaurant and minibar items", "/saas/shop/products")],
    "import_export": [("Add foreign suppliers and currencies", "/saas/accounting/currencies"), ("Create a purchase order", "/saas/accounting/purchase-orders"),
                      ("Record freight and duty on the bill", "/saas/inventory/landed-costs"), ("Track the shipment", "/saas/inventory/shipping")],
    "insurance_agency": [("Import policyholders", "/saas/import"), ("Add policies with renewal dates", "/saas/subscriptions"),
                         ("Turn on renewal reminders", "/saas/subscriptions/settings"), ("Record commission", "/saas/partners/commissions")],
    "it_msp": [("Add clients", "/saas/crm/companies"), ("Set reply-time targets", "/saas/chat/settings"),
               ("Create monthly support contracts", "/saas/subscriptions/plans"), ("Log a first ticket", "/saas/chat/tickets")],
    "laundry_repair": [("Add services and prices", "/saas/shop/products"), ("Take a first order", "/saas/shop/register"),
                       ("Send a ready message", "/saas/marketing/whatsapp"), ("Collect payment on pickup", "/saas/shop/orders")],
    "legal": [("Add clients", "/saas/crm/companies"), ("Open a matter", "/saas/projects/legal"),
              ("Log time against it", "/saas/projects/timesheet"), ("Store documents in the matter folder", "/saas/docs")],
    "make_to_order": [("Create a quote with options", "/saas/manufacturing/configurator"), ("Copy a bill of materials for this order", "/saas/manufacturing/boms"),
                      ("Release the work order", "/saas/manufacturing"), ("Bill by milestone", "/saas/projects")],
    "manufacturing": [("Create your first bill of materials", "/saas/manufacturing/boms"), ("Add routing operations", "/saas/manufacturing/boms"),
                      ("Release a work order", "/saas/manufacturing"), ("Set reorder levels on parts", "/saas/inventory/reorder")],
    "microfinance": [("Add loan products", "/saas/accounting/loans"), ("Add a borrower", "/saas/crm/contacts"),
                     ("Set the repayment plan as a subscription", "/saas/subscriptions"), ("Record a collection", "/saas/accounting/portfolio-at-risk")],
    "nonprofit": [("Import donors", "/saas/import"), ("Create programmes as projects", "/saas/projects"),
                  ("Record a donation", "/saas/accounting/funds"), ("Send a receipt", "/saas/accounting")],
    "pharmacy": [("Import medicines with batch numbers", "/saas/import"), ("Turn on lot and expiry tracking", "/saas/inventory/expiry"),
                 ("Set reorder levels", "/saas/inventory/reorder"), ("Add your licence to company details", "/saas/setup/company")],
    "print_packaging": [("Create a quote", "/saas/manufacturing/price-calculator"), ("Turn the quote into a work order", "/saas/manufacturing"),
                        ("Add paper and ink stock", "/saas/inventory"), ("Invoice on delivery", "/saas/accounting")],
    "process_mfg": [("Add formulas as bills of materials", "/saas/manufacturing/boms"), ("Turn on lot and expiry tracking", "/saas/manufacturing/lots"),
                    ("Run a first batch", "/saas/manufacturing"), ("Record a quality check", "/saas/manufacturing/quality")],
    "property_mgmt": [("Add properties and units", "/saas/accounting/rent-roll"), ("Create a monthly rent subscription per tenant", "/saas/accounting/rent-roll"),
                      ("Store the lease", "/saas/docs/contracts"), ("Log a repair request", "/saas/accounting/rent-roll")],
    "real_estate_dev": [("Add the project and its units on the unit board", "/saas/accounting/unit-board"),
                        ("Save your standard instalment template", "/saas/accounting/instalments"),
                        ("Start each buyer's instalment plan", "/saas/accounting/instalments"), ("Store the sale agreement", "/saas/docs/contracts")],
    "restaurant": [("Add your menu items", "/saas/shop/products"), ("Add ingredients and their recipes as bills of materials", "/saas/shop/food-cost"),
                   ("Make a test order at the register", "/saas/shop/register"), ("Set staff shifts", "/saas/shop/shifts")],
    "retail": [("Add your products or import them", "/saas/shop/products"), ("Open the register and make a test sale", "/saas/shop/register"),
               ("Set reorder levels on top sellers", "/saas/inventory/reorder"), ("Turn on loyalty points", "/saas/shop/settings")],
    "saas": [("Create your plans", "/saas/subscriptions/plans"), ("Import subscribers", "/saas/import"),
             ("Turn on failed-payment reminders", "/saas/subscriptions/settings"), ("Set up revenue recognition", "/saas/revenue")],
    "salon_spa": [("Add staff and their hours", "/saas/scheduler/hours"), ("Add services with times and prices", "/saas/scheduler/services"),
                  ("Publish the booking page", "/saas/scheduler/settings"), ("Send WhatsApp reminders", "/saas/marketing/whatsapp")],
    "services": [("Add clients", "/saas/crm/companies"), ("Create an engagement with milestones", "/saas/projects"),
                 ("Log time", "/saas/projects/timesheet"), ("Invoice billable hours", "/saas/projects/timesheet")],
    "trades": [("Add technicians", "/saas/field/settings"), ("Add job types and prices", "/saas/field/settings"),
               ("Book and dispatch a job", "/saas/field/dispatch"), ("Take payment on site", "/saas/field/my-jobs")],
    "trading": [("Import customers with credit limits", "/saas/import"), ("Import products and prices", "/saas/import"),
                ("Set reorder levels", "/saas/inventory/reorder"), ("Send your first statement", "/saas/accounting/statements")],
    "training_institute": [("Create a course", "/saas/hr/learning"), ("Schedule a batch", "/saas/scheduler/services"),
                           ("Enrol a first learner", "/saas/hr/learning"), ("Issue a certificate", "/saas/hr/learning")],
    "tutoring": [("Add tutors and hours", "/saas/scheduler/hours"), ("Create session packs", "/saas/subscriptions/plans"),
                 ("Publish the booking page", "/saas/scheduler/settings"), ("Take a first booking", "/saas/scheduler")],
    "veterinary": [("Add vets and hours", "/saas/scheduler/hours"), ("Add services and medicines", "/saas/scheduler/services"),
                   ("Publish the booking page", "/saas/scheduler/settings"), ("Send vaccination reminders", "/saas/scheduler/follow-up")],
    "warehousing": [("Set up bins", "/saas/inventory/bins"), ("Receive a client's stock", "/saas/inventory/client-stock"),
                    ("Create a pick list", "/saas/inventory/shipping"), ("Bill storage monthly as a subscription", "/saas/subscriptions/plans")],
}

assert len(LINKS) == 48, len(LINKS)
pages = pathlib.Path(__file__).resolve().parent.parent / "frontend" / "pages"
for code, steps in LINKS.items():
    for title, href in steps:
        path = href.split("?")[0]
        assert (pages / (path.lstrip("/") + ".tsx")).exists() or (pages / path.lstrip("/") / "index.tsx").exists(), (code, href)

def q(s): return "'" + s.replace("'", "''") + "'"
rows = []
for code, steps in LINKS.items():
    titles = json.dumps([t for t, _ in steps], ensure_ascii=False)
    links = json.dumps([{"title": t, "href": h} for t, h in steps], ensure_ascii=False)
    rows.append(f"({q(code)}, {q(titles)}::jsonb, {q(links)}::jsonb)")

sql = ("-- Go-live step links for the 48 packs from migration 170. Generated by scripts/industry-packs-links.py; do not edit by hand.\n"
       "UPDATE accounting.industry_packs p\n"
       "SET pack = p.pack || jsonb_build_object('workflow_links', v.links), version = p.version + 1, updated_at = now()\n"
       "FROM (VALUES\n" + ",\n".join(rows) + "\n) AS v(code, titles, links)\n"
       "WHERE p.code = v.code AND p.pack->'workflows' = v.titles;\n")
out = pathlib.Path(__file__).resolve().parent.parent / "supabase-migration-443-industry-pack-links.sql"
out.write_text(sql, encoding="utf-8")
print("wrote", out, len(rows), "packs")
