"""Puts a fresh list from build.py into a migration:  python scripts/module-lock/build.py | python scripts/module-lock/embed.py <file.sql>"""
import re, sys

data, path = sys.stdin.read(), sys.argv[1]
assert data.startswith('{') and '$' not in data, 'no list on stdin'
sql = open(path, encoding='utf-8').read()
out, n = re.subn(r'\$calls\$.*?\$calls\$', lambda _: '$calls$' + data + '$calls$', sql, flags=re.S)
assert n == 1, 'list not found in ' + path
open(path, 'w', encoding='utf-8', newline='\n').write(out)
