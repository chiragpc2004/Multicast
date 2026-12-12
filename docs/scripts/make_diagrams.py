#!/usr/bin/env python3
"""Generate the README / ARCHITECTURE diagrams as light and dark SVGs.

    python3 docs/scripts/make_diagrams.py docs/images
"""
import sys
from pathlib import Path

FONT = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Segoe UI', Helvetica, Arial, sans-serif"
MONO = "ui-monospace, 'SF Mono', Menlo, Consolas, monospace"

THEMES = {
    "light": dict(bg="#ffffff", card="#f6f8fa", card2="#eef2ff", stroke="#d0d7de", text="#1f2328",
                  text2="#59636e", accent="#4f46e5", a1="#257de0", a2="#f47230", a3="#00a888",
                  rt="#fff7ed", rtstroke="#fdba74", ctl="#f0f9ff", ctlstroke="#7dd3fc"),
    "dark": dict(bg="#0d1117", card="#161b22", card2="#1e1b4b", stroke="#30363d", text="#e6edf3",
                 text2="#9198a1", accent="#818cf8", a1="#338ced", a2="#e76624", a3="#00a888",
                 rt="#2a1a0c", rtstroke="#9a4a10", ctl="#0c2233", ctlstroke="#1f6f99"),
}


def box(x, y, w, h, fill, stroke, rx=14, dash=None, sw=1.5):
    d = f' stroke-dasharray="{dash}"' if dash else ""
    return f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{rx}" fill="{fill}" stroke="{stroke}" stroke-width="{sw}"{d}/>'


def text(x, y, s, size, fill, weight=400, anchor="start", family=FONT):
    return (f'<text x="{x}" y="{y}" font-family="{family}" font-size="{size}" font-weight="{weight}" '
            f'fill="{fill}" text-anchor="{anchor}">{s}</text>')


def arrow(x1, y1, x2, y2, color, sw=2.5, curve=False, dash=None):
    d = f' stroke-dasharray="{dash}"' if dash else ""
    if curve:
        mx = (x1 + x2) / 2
        path = f"M{x1} {y1} C{mx} {y1} {mx} {y2} {x2} {y2}"
    else:
        path = f"M{x1} {y1} L{x2} {y2}"
    return (f'<path d="{path}" fill="none" stroke="{color}" stroke-width="{sw}" stroke-linecap="round"{d} '
            f'marker-end="url(#arrow-{color.strip("#")})"/>')


def markers(colors):
    out = []
    for c in set(colors):
        out.append(f'<marker id="arrow-{c.strip("#")}" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" '
                   f'markerHeight="7" orient="auto-start-reverse"><path d="M0 0 L10 5 L0 10 z" fill="{c}"/></marker>')
    return "<defs>" + "".join(out) + "</defs>"


def how_it_works(t):
    W, H = 1200, 420
    p = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}">',
         markers([t["text2"], t["a1"], t["a2"], t["a3"]]),
         f'<rect width="{W}" height="{H}" rx="18" fill="{t["bg"]}"/>']
    # 1. apps
    p += [box(30, 140, 220, 140, t["card"], t["stroke"]),
          text(140, 184, "Your Mac", 20, t["text"], 650, "middle"),
          text(140, 214, "Music · YouTube · Zoom", 14, t["text2"], 400, "middle"),
          text(140, 236, "games · anything", 14, t["text2"], 400, "middle"),
          text(140, 262, "plays sound normally", 13, t["text2"], 400, "middle")]
    p.append(arrow(254, 210, 316, 210, t["text2"]))
    # 2. MultiCast
    p += [box(320, 40, 560, 340, t["card2"], t["accent"], 18, sw=2),
          text(344, 76, "MultiCast", 22, t["text"], 700),
          text(344, 100, "captures the system mix and silences it at the source", 14, t["text2"])]
    p += [box(344, 160, 130, 100, t["bg"], t["stroke"], 12),
          text(409, 202, "Capture", 16, t["text"], 600, "middle"),
          text(409, 224, "one stream", 13, t["text2"], 400, "middle")]
    lanes = [("Living room", "+40 ms", "80%", t["a1"]), ("Kitchen", "0 ms", "100%", t["a2"]),
             ("Headphones", "−20 ms", "60%", t["a3"])]
    for i, (name, delay, vol, c) in enumerate(lanes):
        y = 128 + i * 82
        p.append(arrow(478, 210, 540, y + 30, c, curve=True))
        p += [box(544, y, 312, 62, t["bg"], c, 12, sw=1.8),
              text(562, y + 26, f"{name}", 15, t["text"], 600),
              text(562, y + 47, f"delay {delay} · volume {vol} · drift-corrected", 12.5, t["text2"])]
        p.append(arrow(860, y + 31, 940, y + 31, c))
    # 3. devices
    icons = ["speaker", "speaker", "headphones"]
    for i, (name, _, _, c) in enumerate(lanes):
        y = 128 + i * 82
        p += [box(944, y, 226, 62, t["card"], t["stroke"], 12)]
        cx, cy = 978, y + 31
        if icons[i] == "speaker":
            p += [f'<rect x="{cx-12}" y="{cy-17}" width="24" height="34" rx="6" fill="{c}"/>',
                  f'<circle cx="{cx}" cy="{cy+5}" r="6.5" fill="{t["card"]}"/>',
                  f'<circle cx="{cx}" cy="{cy-9}" r="3" fill="{t["card"]}"/>']
        else:
            p += [f'<path d="M{cx-14} {cy+2} v-4 a14 14 0 0 1 28 0 v4" fill="none" stroke="{c}" stroke-width="4"/>',
                  f'<rect x="{cx-18}" y="{cy-1}" width="9" height="15" rx="4" fill="{c}"/>',
                  f'<rect x="{cx+9}" y="{cy-1}" width="9" height="15" rx="4" fill="{c}"/>']
        p += [text(1004, y + 27, name, 15, t["text"], 600),
              text(1004, y + 47, "Bluetooth", 12.5, t["text2"])]
    p.append(text(1057, 392, "…all playing together, in sync", 14, t["text2"], 400, "middle"))
    p.append("</svg>")
    return "\n".join(p)


def architecture(t):
    W, H = 1200, 640
    c = [t["a1"], t["a2"]]
    p = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}">',
         markers([t["text2"], t["a1"], t["a2"], t["accent"]]),
         f'<rect width="{W}" height="{H}" rx="18" fill="{t["bg"]}"/>']
    # real-time zone
    p += [box(24, 24, 1152, 330, t["rt"], t["rtstroke"], 16, dash="6 5"),
          text(44, 54, "REAL-TIME THREADS", 13, t["text2"], 700),
          text(214, 54, "plain C · lock-free · no allocation · no Swift · no logging", 13, t["text2"])]
    p += [box(48, 140, 170, 110, t["bg"], t["stroke"], 12),
          text(133, 178, "Capture IOProc", 15, t["text"], 600, "middle"),
          text(133, 200, "process tap (muted)", 12.5, t["text2"], 400, "middle"),
          text(133, 220, "or SCK · test tone", 12.5, t["text2"], 400, "middle"),
          text(133, 240, "stamps host time", 12.5, t["text2"], 400, "middle")]
    p.append(arrow(222, 195, 268, 195, t["text2"]))
    p += [box(272, 140, 150, 110, t["bg"], t["stroke"], 12),
          text(347, 184, "mc_fanout", 15, t["text"], 600, "middle", MONO),
          text(347, 206, "RCU route table", 12.5, t["text2"], 400, "middle"),
          text(347, 226, "same frames → all", 12.5, t["text2"], 400, "middle")]
    stages = [("SPSC ring", "per device"), ("Resampler", "Catmull-Rom"), ("PI drift loop", "timestamp fill"),
              ("AUHAL", "HALOutput unit")]
    for row in range(2):
        y = 92 + row * 150
        col = c[row]
        p.append(arrow(426, 195, 470, y + 40, col, curve=True))
        x = 474
        for j, (a, b) in enumerate(stages):
            p += [box(x, y, 138, 80, t["bg"], col, 12, sw=1.8),
                  text(x + 69, y + 36, a, 14.5, t["text"], 600, "middle"),
                  text(x + 69, y + 58, b, 12, t["text2"], 400, "middle")]
            if j < len(stages) - 1:
                p.append(arrow(x + 140, y + 40, x + 156, y + 40, col, sw=2))
            x += 158
        p += [box(1100 - 6, y + 12, 70, 56, t["card"], t["stroke"], 10),
              text(1129, y + 46, "AB"[row], 18, col, 700, "middle")]
        p.append(arrow(x - 18, y + 40, 1090, y + 40, col, sw=2))
    p.append(text(860, 340, "one lane per device · add as many as macOS allows", 12.5, t["text2"], 400, "middle"))
    # atomics bridge
    p.append(arrow(600, 430, 600, 362, t["accent"], dash="5 5"))
    p.append(text(612, 404, "atomics only: gain · target latency · route swaps · stats (seqlock)", 13, t["accent"], 500))
    # control plane
    p += [box(24, 440, 1152, 176, t["ctl"], t["ctlstroke"], 16, dash="6 5"),
          text(44, 470, "MAIN ACTOR", 13, t["text2"], 700),
          text(146, 470, "Swift · SwiftUI · setup, monitoring, recovery", 13, t["text2"])]
    comps = [("AppModel", "start/stop · retries"), ("AudioDeviceService", "HAL listeners"),
             ("AudioEngine", "outputs · routes"), ("SyncController", "alignment · health"),
             ("CaptureService", "tap · SCK · tone"), ("Recovery", "restore output")]
    x = 44
    for a, b in comps:
        p += [box(x, 496, 176, 92, t["bg"], t["stroke"], 12),
              text(x + 88, 536, a, 14.5, t["text"], 600, "middle"),
              text(x + 88, 560, b, 12, t["text2"], 400, "middle")]
        x += 188
    p.append("</svg>")
    return "\n".join(p)


def main():
    out = Path(sys.argv[1] if len(sys.argv) > 1 else "docs/images")
    out.mkdir(parents=True, exist_ok=True)
    for mode, t in THEMES.items():
        (out / f"how-it-works-{mode}.svg").write_text(how_it_works(t))
        (out / f"architecture-{mode}.svg").write_text(architecture(t))


if __name__ == "__main__":
    main()
