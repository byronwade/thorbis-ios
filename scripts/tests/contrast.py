#!/usr/bin/env python3
"""Contrast check for Theme.swift tokens on the grounds they sit on (design.thorbis.com's palette).

Reads the hex values straight out of Thorbis/Sources/Theme.swift, so it checks what ships.
Run: python3 scripts/tests/contrast.py  (exit 1 on any failure)
"""
import re, sys, pathlib

src = (pathlib.Path(__file__).resolve().parents[2] / "Thorbis/Sources/Theme.swift").read_text()
tokens = {}
for m in re.finditer(r"static let (\w+) = adaptive\(light: 0x(\w+), dark: 0x(\w+)(?:, highLight: 0x(\w+), highDark: 0x(\w+))?\)", src):
    name, l, d, hl, hd = m.groups()
    tokens[name] = {"light": l, "dark": d, "highLight": hl or l, "highDark": hd or d}
for m in re.finditer(r"static let (\w+) = (\w+)\n", src):
    if m.group(2) in tokens: tokens[m.group(1)] = tokens[m.group(2)]

def lum(h):
    c = [int(h[i:i+2], 16) / 255 for i in (0, 2, 4)]
    c = [x / 12.92 if x <= 0.03928 else ((x + 0.055) / 1.055) ** 2.4 for x in c]
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]

def ratio(a, b):
    la, lb = sorted([lum(a), lum(b)], reverse=True)
    return (la + 0.05) / (lb + 0.05)

grounds = ["background", "card", "fill", "field"]
checks = {
    "foreground": grounds + ["surface", "selectedSegment", "chosen", "warningSurface", "successSurface", "destructiveSurface"],
    # The job's "Before you go in" banner sets its notes and caveat on the warning surface.
    # No segmented control puts muted words on the chosen segment: all five draw it with
    # foreground and the others with subtle, so selectedSegment is checked for foreground only.
    # A chosen row keeps its second line in muted, so muted is checked on the chosen ground.
    "muted": grounds + ["surface", "chosen", "warningSurface"],
    # The unchosen segments of every segmented control sit on the track.
    "subtle": grounds + ["surface", "chosen", "warningSurface", "segmentTrack"],
    # Coloured words sit on every ground too: a ••• sheet menu draws its rows (Cancel job in
    # destructive, links in brandText) on fill, and a select or field sets them on field.
    "brandText": grounds + ["chosen", "statusDispatchedSurface"],
    "success": grounds + ["successSurface"],
    "warning": grounds + ["warningSurface"],
    "destructive": grounds + ["destructiveSurface"],
    "statusScheduledText": grounds + ["statusScheduledSurface"],
    "statusInvoicedText": grounds + ["statusInvoicedSurface"],
    "onInk": ["foreground"],
}
for t in ["foreground", "muted", "subtle"]:
    checks[t] = checks[t] + ["sidebar", "sidebarAccent"]
fails = 0
for mode in ["light", "dark", "highLight", "highDark"]:
    print(f"== {mode}")
    for text, gs in checks.items():
        row = []
        for g in gs:
            r = ratio(tokens[text][mode], tokens[g][mode])
            ok = r >= 4.5
            fails += not ok
            row.append(f"{g} {r:.2f}{'' if ok else ' FAIL'}")
        print(f"  {text:22} " + " | ".join(row))
# Non-text (WCAG 1.4.11): each status glyph hue against the grounds it is drawn on: the screen,
# the well, and its own chip surface (unscheduled and cancelled chips sit on `fill`). 3:1, counted.
glyphs = {
    "statusUnscheduled": "fill",
    "statusScheduled": "statusScheduledSurface",
    "statusDispatched": "statusDispatchedSurface",
    "statusInProgress": "warningSurface",
    "statusDone": "successSurface",
    "statusAttention": "destructiveSurface",
    "statusInvoiced": "statusInvoicedSurface",
}
print("== status glyphs, non-text 3:1 (background | well | own chip surface)")
for mode in ["light", "dark"]:
    for n, surface in glyphs.items():
        row = []
        for g in ["background", "card", surface]:
            r = ratio(tokens[n][mode], tokens[g][mode])
            ok = r >= 3
            fails += not ok
            row.append(f"{g} {r:.2f}{'' if ok else ' FAIL'}")
        print(f"  {mode:5} {n:20} " + " | ".join(row))
# Place marks (design.thorbis.com Color): non-text 3:1 on the canvas, the panel (drawer, menu)
# and a chip's fill, outlined at rest and filled when it is the place.
print("== place marks, non-text 3:1 (background | card | fill)")
for mode in ["light", "dark"]:
    for n in ["markOlive", "markForest", "markPumpkin", "markBurnt", "markAccent", "markBlue", "markTeal", "markRed", "markGrey"]:
        row = []
        for g in ["background", "card", "fill"]:
            r = ratio(tokens[n][mode], tokens[g][mode])
            ok = r >= 3
            fails += not ok
            row.append(f"{g} {r:.2f}{'' if ok else ' FAIL'}")
        print(f"  {mode:5} {n:12} " + " | ".join(row))
# The accent as a mark on its own (a focus ring, a radio, the check on a chosen row): non-text 3:1.
print("== accent marks, non-text 3:1 (background | card | field | chosen)")
for mode in ["light", "dark"]:
    row = []
    for g in ["background", "card", "field", "chosen"]:
        r = ratio(tokens["brand"][mode], tokens[g][mode])
        ok = r >= 3
        fails += not ok
        row.append(f"{g} {r:.2f}{'' if ok else ' FAIL'}")
    # A white check on the accent disc.
    r = ratio("FFFFFF", tokens["brand"][mode])
    ok = r >= 3
    fails += not ok
    row.append(f"white check {r:.2f}{'' if ok else ' FAIL'}")
    print(f"  {mode:5} " + " | ".join(row))
# White type on a fill: an unread count (brandFill), a destructive commit or badge, the white
# square on the voice note's Stop circle (destructiveFill), and a photo's After pill (successFill).
# The commit is ink: `onInk` on `foreground` above.
for fill in ["brandFill", "destructiveFill", "successFill"]:
    print(f"== white on {fill}")
    for mode in ["light", "dark"]:
        r = ratio("FFFFFF", tokens[fill][mode])
        ok = r >= 4.5
        fails += not ok
        print(f"  {mode:5} {r:.2f}{'' if ok else ' FAIL'}")
# Disabled commits and controls (subtle on fill) plus BannerPill (foreground on card)
# must stay at WCAG AA 4.5:1 instead of fading via low opacity.
print("== disabled controls & banner pills, text 4.5:1")
for mode in ["light", "dark", "highLight", "highDark"]:
    r_dis = ratio(tokens["subtle"][mode], tokens["fill"][mode])
    r_pill = ratio(tokens["foreground"][mode], tokens["card"][mode])
    fails += (r_dis < 4.5) + (r_pill < 4.5)
    print(f"  {mode:9} disabled(subtle/fill) {r_dis:.2f}{'' if r_dis >= 4.5 else ' FAIL'} | bannerPill(fg/card) {r_pill:.2f}{'' if r_pill >= 4.5 else ' FAIL'}")
# Sink: a field sits one step darker than the panel it is in, in both themes, and never at the
# panel's own tone.
print("== field sinks below the card")
for mode in ["light", "dark"]:
    ok = lum(tokens["card"][mode]) - lum(tokens["field"][mode]) > 0.003
    fails += not ok
    print(f"  {mode:5} field {tokens['field'][mode]} vs card {tokens['card'][mode]}{'' if ok else ' FAIL'}")
print("FAILURES:", fails)
sys.exit(1 if fails else 0)
