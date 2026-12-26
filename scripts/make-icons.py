#!/usr/bin/env python3
"""Draws the app icons offered in the settings into Resources/AppIcons. Needs Xcode's Icon Composer.
Each one is Resources/AppIcon.icon with other colours or another face."""
import json, os, re, shutil, subprocess, tempfile
os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
tool = os.environ.get("XCODE", "/Volumes/NVMe/Applications/Xcode.app") + "/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
wink = '<rect fill="FACE" x="338" y="538" width="68" height="148" rx="34"/><path fill="none" stroke="FACE" stroke-width="34" stroke-linecap="round" d="M604 632c22-34 74-34 96 0"/><path fill="none" stroke="FACE" stroke-width="30" stroke-linecap="round" d="M442 736c38.5 35 101.5 35 140 0"/>'
# name: background top and at the folder, folder top and bottom, face, another face
icons = {
    "standard": ("#1E86FA", "#8CC4FF", "#F1F8FF", "#FFFFFF", "#0B4FB3", None),
    "finder": ("#06A6FB", "#6BD8FF", "#EEF9FF", "#FFFFFF", "#0A5BC4", None),
    "deep": ("#0A2F8F", "#5B8DEB", "#EDF3FF", "#FFFFFF", "#0A2F8F", None),
    "inverted": ("#EAF4FF", "#A9D2FF", "#4FAAFF", "#0F6BEA", "#FFFFFF", None),
    "night": ("#070C1C", "#3E5C97", "#30477A", "#182444", "#CFE6FF", None),
    "graphite": ("#2B2F36", "#9AA3AF", "#F2F4F7", "#FFFFFF", "#2F343C", None),
    "mint": ("#0C9A88", "#93E6D6", "#F0FFFB", "#FFFFFF", "#0A6E62", None),
    "wink": ("#1E86FA", "#8CC4FF", "#F1F8FF", "#FFFFFF", "#0B4FB3", wink),
}
def paint(color): return "srgb:" + ",".join("%.5f" % (int(color[i:i + 2], 16) / 255) for i in (1, 3, 5)) + ",1.00000"
def draw(icon, name):
    # A big one for the Dock, and one drawn at exactly the size of the settings, for a Retina display.
    for ending, side, scale in (("", 824, 1), ("-small", 64, 2)):
        subprocess.run([tool, icon, "--export-image", "--output-file", f"Resources/AppIcons/{name}{ending}.png", "--platform", "macOS", "--rendition", "Default", "--width", str(side), "--height", str(side), "--scale", str(scale)], check=True, stdout=subprocess.DEVNULL)
os.makedirs("Resources/AppIcons", exist_ok=True)
with tempfile.TemporaryDirectory() as work:
    for name, (top, edge, front, bottom, face, other) in icons.items():
        icon = f"{work}/{name}.icon"
        shutil.copytree("Resources/AppIcon.icon", icon)
        def change(file, pairs):
            path = f"{icon}/Assets/{file}.svg"; text = open(path).read()
            for a, b in pairs: text = text.replace(a, b)
            open(path, "w").write(text)
        change("back", [("#1E86FA", top), ("#8CC4FF", edge)])
        change("front", [("#F1F8FF", front), ('stop-color="#fff"', f'stop-color="{bottom}"')])
        change("face", [("#0B4FB3", face)])
        if other: change("face", [(re.search(r"<rect.*(?=</svg>)", open(f"{icon}/Assets/face.svg").read(), re.S).group(), other.replace("FACE", face))])
        settings = json.load(open(f"{icon}/icon.json"))
        settings["fill"] = {"automatic-gradient": paint(top)}
        json.dump(settings, open(f"{icon}/icon.json", "w"))
        draw(icon, name)
