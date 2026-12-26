#!/usr/bin/env python3
"""Checks that every text in the app has a German translation, and keeps the files sorted.
Usage: scripts/strings.py ["English" "Deutsch" ...] to add or change texts."""
import glob, os, re, sys
os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
path = "Resources/%s.lproj/Localizable.strings"
german = dict(re.findall(r'^"(.*)" = "(.*)";$', open(path % "de").read(), re.M))
german.update(zip(sys.argv[1::2], sys.argv[2::2]))
code = "".join(open(f).read() for f in glob.glob("Sources/Cove/*.swift"))
used = set(re.findall(r'text\("((?:[^"\\]|\\.)*)"', code))
for key in [k for k in german if '"%s"' % k not in code]:
    print("no longer used:", key)
    del german[key]
missing = used - set(german)
for key in sorted(missing): print("missing:", key)
for lang in ("de", "en"):
    with open(path % lang, "w") as out:
        for key in sorted(german): out.write('"%s" = "%s";\n' % (key, german[key] if lang == "de" else key))
sys.exit(1 if missing else 0)
