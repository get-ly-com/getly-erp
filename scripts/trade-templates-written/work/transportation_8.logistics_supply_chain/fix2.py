p = __file__.replace('fix2.py', 'build.py')
s = open(p).read()
a = "'Thank you after a {job}'"
assert a in s
s = s.replace(a, "'Thank you after {a_job}'")
s = s.replace("**V}\n", "**V}\n    V['a_job'] = ('an ' if V['job'][0] in 'aeiou' else 'a ') + V['job']\n", 1)
open(p, 'w').write(s)
