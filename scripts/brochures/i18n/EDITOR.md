# Editor brief: Getly one-page brochure wording

You are the second pair of eyes: a native-level copy editor. Another writer produced the files; your job is to find what they got wrong and fix it in place. Assume there are mistakes.

The files are in this folder, one per language, 28 keys each, same keys as en.json. Read en.json first.

How each string appears on the printed page (this decides the grammar):
- eyebrow: small line above everything. h: the main headline. sub: one or two sentences under it.
- trade, country: tiny labels above the trade name and the country name.
- s1, s2, s3: CAPTIONS printed UNDER a big standalone number (the number varies from 3 to 190). They must be standalone captions in the dictionary/heading form, like a column title: "Records ready for your trade". They must NOT be written as a continuation of the number. A caption is right only if it stays grammatical under 1, 3, 13, 22 and 104 alike. In languages where a noun changes after a numeral (Slavic, Baltic, Finnish, Estonian, Arabic, Romanian "de", etc.) use the plain plural heading form.
- rec: a section heading. setup: tiny label above the country name.
- tax, cur, pay, einv: small labels; each has a value under it. "yes" is the value shown under "pay" (payroll rules) and must agree with that label. e_live, e_phased, e_planned, e_none are values shown under "einv" and must agree with that label.
- also: one sentence. how: heading. st1, st2, st3: three numbered steps. write: label above an email address. scan: label under a QR code. note: one short sentence. demo: one short closing line.

What to check, string by string:
1. Grammar, spelling, diacritics, agreement, punctuation conventions of the language. Zero tolerance.
2. Would a local business owner really say it this way? Replace anything that reads like translated English or like advertising filler. No buzzwords, no "seamless / empower / unlock / revolutionary" equivalents, no exclamation marks, no em dashes, no emoji.
3. Same meaning as the English; nothing added, nothing promised that the English does not say.
4. "Getly" stays in Latin letters and uninflected; rephrase around it if the language would inflect it.
5. Length close to the English or shorter.

Edit the files directly. Keep valid UTF-8 JSON with exactly the 28 keys. When done, re-read every file to confirm it parses.

Report back, per language: how many strings you changed, the one or two most important fixes, and a confidence mark for the final file: A (I would print this), B (good, a native check is still advisable), C (needs a native speaker before print).
