def E(title, subject, body): return ('email', title, {'subject': subject, 'body': body})
def S(title, body): return ('sms', title, {'body': body})
def C(title, replies): return ('canned', title, {'replies': replies})
