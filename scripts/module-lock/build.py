"""Works out which database calls belong only to modules a free company may not have (migration 9180).

A call is listed when every screen that uses it belongs to business modules. Calls used by a screen that is
always free (CRM, Setup, Today...), by a public page, by the phone app, or by code we cannot place stay open.
Run again after adding module functions:  python scripts/module-lock/build.py > module_calls.json, then put it in a new migration as 9180 does
"""
import collections, json, os, re, subprocess, sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..')).replace('\\', '/') + '/'
FRONT = ROOT + 'frontend/'
FREE = set('access analytics assistant brain countries discuss docs import industries integrations mobile morning '
           'security setup team templates today crm'.split())
SCHEMAS = ('public accounting inventory hr social chat scheduler workforce projects billing mfg field iot comp spend treasury '
           'commerce market learning einvoice grc procure revenue marketing planning discovery').split()
OPEN = '*'  # used by something every company has, or by something we cannot place
# Reading screens that tidy up as they load (same list as temp_access.guard): a locked preview must still open
TIDY = ('commerce.overview commerce.list_orders commerce.get_order commerce.instalments_overview commerce.cd_overview inventory.list_locations '
        'scheduler.overview scheduler.hotel_guests_list scheduler.clinic_patient_get scheduler.clinic_patients_list scheduler.hosp_board '
        'scheduler.hosp_results_list scheduler.hosp_stay_get scheduler.hosp_theatre_list marketing.behavior_overview projects.court_dates_list '
        'billing.retries_list hr.kudos_overview hr.loans_overview hr.overtime_overview hr.offboarding_get hr.sg_alerts_list procure.putaway_board '
        'accounting.deposits_overview accounting.fa_overview accounting.insurance_overview accounting.teller_overview accounting.get_proforma '
        'accounting.proforma_overview accounting.list_books accounting.sale_plans_overview accounting.sod_overview accounting.coll_chase_list '
        # these add their own default settings the first time they are read
        'accounting.capital_report accounting.ecl_report accounting.ifrs17_report accounting.solvency_report accounting.bank_compliance_overview '
        'accounting.pack_plan grc.esg_report marketing.portal_overview field.booking_setup hr.year_end_list revenue.books_list').split()
# Only the module's own server uses these, but a free screen shares a file or a function name with them, which would leave them open
LOCKED = ('hr.save_employee hr.delete_employee hr.set_probation hr.add_document hr.add_task hr.delete_task hr.set_task_done hr.start_checklist '
          'hr.save_attendance hr.delete_attendance hr.approve_attendance hr.set_kiosk_pin hr.decide_leave hr.cancel_leave hr.submit_expense '
          'hr.decide_expense hr.pay_expenses hr.cancel_expense hr.void_expense hr.save_settings '
          'scheduler.save_service scheduler.delete_service scheduler.create_booking scheduler.create_repeat_bookings scheduler.cancel_booking '
          'scheduler.cancel_repeats scheduler.save_settings inventory.adjust_stock inventory.set_item_cost '
          # the item import, which shares the free import screen
          'inventory.import_item inventory.save_category inventory.categories_overview inventory.save_location '
          'procure.save_quote procure.delete_quote procure.save_settings commerce.save_settings').split()



def tracked(*globs):
    return subprocess.run(['git', 'ls-files', '--', *globs], cwd=ROOT, capture_output=True, text=True, check=True).stdout.split('\n')[:-1]


def load_sources():
    """Every committed source file in one read: opening thousands of files one by one is far slower"""
    names = tracked('frontend/*.ts', 'frontend/*.tsx', 'frontend/*.js', 'backend/services/*.js', 'backend/services/*.ts', 'mobile/*.ts', 'mobile/*.tsx', 'mobile/*.js', 'supabase/functions/*.ts')
    raw = subprocess.run(['git', 'cat-file', '--batch'], cwd=ROOT, input='\n'.join('HEAD:' + n for n in names).encode(), capture_output=True, check=True).stdout
    out, at = {}, 0
    for n in names:
        end = raw.index(b'\n', at)
        size = int(raw[at:end].split()[-1])
        out[ROOT + n] = raw[end + 1:end + 1 + size].decode('utf-8', 'replace')
        at = end + size + 2
    return out


SOURCES = load_sources()
read = SOURCES.__getitem__


def grep(pattern):
    return subprocess.run(['git', 'grep', '-hoiE', pattern, '--', '*.sql'], cwd=ROOT, capture_output=True, text=True, encoding='utf-8').stdout.split('\n')


def known_calls():
    found = collections.defaultdict(set)
    for line in grep(r'create (or replace )?function [a-z_]+\.[a-z0-9_]+') + grep(r'create table (if not exists )?[a-z_]+\.[a-z0-9_]+'):
        m = re.search(r'([a-z_]+)\.([a-z0-9_]+)$', line.strip().lower())
        if m and m[1] in SCHEMAS:
            kind = 'f' if 'function' in line.lower() else 't'
            found[m[2]].add((m[1], kind))
    return found


def products():
    out = []
    for line in read(FRONT + 'lib/nav.ts').split('\n'):
        m = re.search(r"key: '(\w+)', name: '[^']+', path: '([^']+)'", line)
        if m and 'alias: true' not in line:
            out.append((m[2], m[1]))
    return out


PRODUCTS = products()


def module_of(url):
    hits = [(len(path), key) for path, key in PRODUCTS if url == path or url.startswith(path + '/')]
    return max(hits)[1] if hits else None


def resolve(frm, spec):
    base = FRONT + spec[2:] if spec.startswith('@/') else os.path.normpath(os.path.join(os.path.dirname(frm), spec)).replace('\\', '/') if spec.startswith('.') else None
    if not base:
        return None
    return next((base + e for e in ('', '.ts', '.tsx', '.js', '/index.ts', '/index.tsx') if base + e in SOURCES), None)


CACHE = {}
CALLS = known_calls()
NAMES = set(CALLS)


def scan(path):
    if path not in CACHE:
        src = read(path)
        specs = re.findall(r"(?:from|import)\s*\(?\s*['\"]([^'\"]+)['\"]", src)
        CACHE[path] = (set(re.findall(r"['\"`]([a-z][a-z0-9_]{2,})['\"`]", src)) & NAMES,
                       set(re.findall(r"/api/([a-z0-9-]+)(?:/([a-z0-9-]+))?", src)),
                       [r for r in (resolve(path, s) for s in specs) if r and r.endswith(('.ts', '.tsx', '.js'))])
    return CACHE[path]


def closure(path):
    seen, todo = set(), [path]
    while todo:
        p = todo.pop()
        if p not in seen:
            seen.add(p)
            todo += scan(p)[2]
    return seen


def screens():
    """(files the screen loads, who it belongs to)"""
    for f in tracked('frontend/pages/*.tsx', 'frontend/pages/*.ts'):
        url = '/' + re.sub(r'(/index)?\.tsx?$', '', f[len('frontend/pages/'):])
        owner = module_of(url) if url.startswith('/dashboard') else None
        yield closure(ROOT + f), OPEN if owner is None or owner in FREE else owner


# Who owns a call that no code we have uses. 'public' and 'planning' are shared, so there such a call stays open.
OWNER = {'accounting': 'accounting,finance', 'einvoice': 'accounting', 'treasury': 'finance', 'inventory': 'inventory', 'hr': 'hr', 'learning': 'hr',
         'comp': 'compensation', 'workforce': 'workforce', 'projects': 'projects', 'billing': 'subscriptions', 'mfg': 'manufacturing', 'field': 'field',
         'iot': 'iot', 'spend': 'spend', 'procure': 'spend', 'commerce': 'shop', 'market': 'partners', 'grc': 'governance', 'revenue': 'revenue',
         'marketing': 'marketing', 'social': 'social', 'chat': 'chat', 'scheduler': 'scheduler', 'discovery': 'discovery'}
WORD = r"['\"`]([a-z][a-z0-9_]{2,})['\"`]"
# Records every module shares: CRM and Import write them too, through a table name chosen at run time
SHARED = {'accounting.customers', 'accounting.vendors', 'accounting.accounts'}
TABLE_WRITE = r"\.from\(\s*['\"`](\w+)['\"`]\s*\)\s*\.(?:insert|update|upsert|delete)\b"
SERVICE_PATH = {'chatbot-service': 'chatbot', 'social-media-service': 'social', 'integration-service': 'integrations', 'video-service': 'video'}


def server_users(routes, fns, tables, campaigns):
    """A name inside a server route belongs to the screens that call the route; elsewhere in the file, to every screen that writes through the service"""
    for f, src in SOURCES.items():
        rel = f[len(ROOT):]
        if not rel.startswith('backend/services/') or re.search(r'/tests?/|__tests__|\.test\.', rel):
            continue
        svc = rel.split('/')[2]
        top = SERVICE_PATH.get(svc, svc.replace('-service', ''))
        whole = set().union(*[o for (t, _, write), o in routes.items() if t == top and write]) or {OPEN}
        parts = re.split(r"\b(?:app|router|r)\.(get|post|put|patch|delete)\(\s*['\"`]([^'\"`]+)['\"`]", src)
        for n in range(0, len(parts), 3):
            owners, write = whole, True
            if n:
                segs = [x for x in parts[n - 1].split('/') if x and not x.startswith(':') and x not in ('api', top)]
                write = parts[n - 2] != 'get'
                owners = routes.get((top, segs[0] if segs else '', write), set()) or {OWNER_OF_SERVICE}
            for w in set(re.findall(WORD, parts[n])) & NAMES:
                fns[w] |= owners
            for t in re.findall(TABLE_WRITE, parts[n]):
                tables[t] |= owners
        if svc == 'crm-service':  # campaign tables are picked from a list in the file
            campaigns.update('marketing.' + t for t in re.findall(WORD, src))


OWNER_OF_SERVICE = '-'  # no screen calls this route: nobody to protect, so the schema's owner decides


def main():
    fns, tables, routes, files_of = (collections.defaultdict(set) for _ in range(4))
    for files, owner in screens():
        for f in files:
            files_of[f].add(owner)
    for f, owners in files_of.items():
        for w in scan(f)[0]:
            fns[w] |= owners
        for t in re.findall(TABLE_WRITE, read(f)):
            tables[t] |= owners
        for verb, top, seg in re.findall(r"(?:\bapi\.(\w+)(?:<[^(]*>)?\(\s*)?['\"`]/api/([a-z0-9-]+)(?:/([a-z0-9-]+))?", read(f)):
            routes[top, seg, False] |= owners
            if verb != 'get':
                routes[top, seg, True] |= owners
    for f in SOURCES:
        if f[len(ROOT):].startswith(('mobile/', 'supabase/functions/')):
            for w in scan(f)[0]:
                fns[w].add(OPEN)
            for t in re.findall(TABLE_WRITE, read(f)):
                tables[t].add(OPEN)
    campaigns = set()
    server_users(routes, fns, tables, campaigns)

    left_open = []
    out, stats = collections.defaultdict(lambda: collections.defaultdict(set)), collections.Counter()
    for name in sorted(NAMES):
        for schema, kind in sorted(CALLS[name]):
            who = set((fns if kind == 'f' else tables).get(name, ())) - {OWNER_OF_SERVICE}
            stats[schema, kind, 'all'] += 1
            full = f'{schema}.{name}'
            if kind == 'f' and full in LOCKED:
                who = set()  # the schema's owner decides
            if OPEN in who or full in TIDY or full in SHARED or (kind == 't' and full in campaigns) or not (who or schema in OWNER):
                if kind == 't':
                    left_open.append(full)
                continue
            stats[schema, kind, 'locked'] += 1
            # the module that owns the data may always use its own call
            out[f'{schema}.{kind}'][','.join(sorted(who | set(filter(None, OWNER.get(schema, '').split(',')))))].add(name)
    json.dump({s: {k: sorted(v) for k, v in sorted(g.items())} for s, g in sorted(out.items())}, sys.stdout, separators=(',', ':'))
    print('Tables left open:', ' '.join(left_open), file=sys.stderr)
    for s in SCHEMAS:
        print(f"{s:12} functions {stats[s, 'f', 'locked']:4} of {stats[s, 'f', 'all']:4}   tables {stats[s, 't', 'locked']:4} of {stats[s, 't', 'all']}", file=sys.stderr)


if __name__ == '__main__':
    main()
