p = __file__.replace('fix1.py', 'build.py')
s = open(p).read()
a = r"{welcome_line}\n\nEvery shipment gets a tracking link and proof of delivery. Reply"
b = r"{win_line}\n\nIf you have shipments coming up, reply and we will take a look.\n\n"
assert a in s and b in s
s = s.replace(a, r"{welcome_line}\n\n{welcome_tail} Reply").replace(b, r"{win_line}\n\n{win_tail}\n\n")
open(p, 'w').write(s)
