#!/usr/bin/env python3
"""Checks that every text in the app is translated into every language, and keeps the files sorted.
Usage: scripts/strings.py                              check
       scripts/strings.py de "English" "Deutsch" ...   add or change texts of one language
       scripts/strings.py --table file ...             add lines of "English | de=Deutsch | fr=Français"
"""
import glob, os, re, sys
os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
path = "Resources/%s.lproj/Localizable.strings"
languages = sorted(os.path.basename(p)[:-6] for p in glob.glob("Resources/*.lproj") if "/en." not in p)
texts = {l: dict(re.findall(r'^"(.*)" = "(.*)";$', open(path % l).read(), re.M)) if os.path.exists(path % l) else {} for l in languages}

given = sys.argv[1:]
if given[:1] == ["--table"]:
    for line in (l.rstrip("\n") for f in given[1:] for l in open(f)):
        key, *values = line.split(" | ")
        for value in values:
            language, _, value = value.partition("=")
            texts[language][key] = value
elif given:
    texts[given[0]].update(zip(given[1::2], given[2::2]))

code = "".join(open(f).read() for f in glob.glob("Sources/*/*.swift"))
used = set(re.findall(r'\btext\("((?:[^"\\]|\\.)*)"', code)) | set(re.findall(r'localizedString\(forKey: "([^"]*)"', code))
places = lambda s: re.findall(r"%(?:\d+\$)?(@|lld)", s)
wrong = False
for language, known in texts.items():
    for key in [k for k in known if '"%s"' % k not in code]:
        print(language, "no longer used:", key)
        del known[key]
    for key in sorted((used | set(texts["de"])) - set(known)):
        print(language, "missing:", key)
        wrong = True
    for key, value in known.items():
        # Values may only change places if they are numbered, otherwise a number would be read as a text.
        numbered = "$" in value
        if (sorted(places(key)) != sorted(places(value))) if numbered else (places(key) != places(value)):
            print(language, "has other values:", key)
            wrong = True
    with open(path % language, "w") as out:
        for key in sorted(known): out.write('"%s" = "%s";\n' % (key, known[key]))
with open(path % "en", "w") as out:
    for key in sorted(texts["de"]): out.write('"%s" = "%s";\n' % (key, key))
sys.exit(1 if wrong else 0)
