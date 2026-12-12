#!/usr/bin/env python3
"""Regenerate the README charts from the real two-clock simulation.

    make -C Tests/Core sim_two_clocks
    Tests/Core/sim_two_clocks /tmp/on  --csv /tmp/sim_on.csv
    Tests/Core/sim_two_clocks /tmp/off --no-drift --csv /tmp/sim_off.csv
    python3 docs/scripts/make_charts.py /tmp/sim_on.csv /tmp/sim_off.csv docs/images

Writes light and dark PNGs for each chart (the README picks one per GitHub theme).
"""
import csv
import sys
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib import font_manager

THEMES = {
    "light": dict(surface="#ffffff", text="#191919", text2="#666666", grid="#e6e6e6",
                  s1="#257de0", s2="#f47230"),
    "dark": dict(surface="#0d1117", text="#efefef", text2="#9c9c9c", grid="#2a2f36",
                 s1="#338ced", s2="#e76624"),
}

for name in ("Inter", "DejaVu Sans"):
    if any(name in f.name for f in font_manager.fontManager.ttflist):
        plt.rcParams["font.family"] = name
        break


def load(path):
    with open(path) as f:
        rows = list(csv.DictReader(f))
    return [{k: float(v) for k, v in r.items()} for r in rows]


def style(ax, fig, t):
    fig.patch.set_facecolor(t["surface"])
    ax.set_facecolor(t["surface"])
    for side in ("top", "right", "left"):
        ax.spines[side].set_visible(False)
    ax.spines["bottom"].set_color(t["grid"])
    ax.tick_params(colors=t["text2"], labelsize=10, length=0, pad=6)
    ax.yaxis.grid(True, color=t["grid"], linewidth=0.8)
    ax.set_axisbelow(True)


def title(fig, t, head, sub):
    fig.text(0.055, 0.93, head, fontsize=15, fontweight="semibold", color=t["text"], ha="left")
    fig.text(0.055, 0.865, sub, fontsize=10.5, color=t["text2"], ha="left")


def label_end(ax, x, y, text, color, t, dy=0):
    ax.plot([x], [y], marker="o", markersize=6, color=color,
            markeredgecolor=t["surface"], markeredgewidth=2, zorder=5)
    ax.annotate(text, (x, y), xytext=(8, dy), textcoords="offset points",
                va="center", fontsize=10.5, color=t["text"], fontweight="medium")


def chart_sync_gap(on, off, out, mode):
    t = THEMES[mode]
    fig, ax = plt.subplots(figsize=(8.8, 4.2), dpi=200)
    fig.subplots_adjust(left=0.08, right=0.78, top=0.78, bottom=0.14)
    style(ax, fig, t)
    window = [r for r in off if r["t_s"] <= 600]
    xo = [r["t_s"] / 60 for r in window]
    yo = [abs(r["latency_a_ms"] - r["latency_b_ms"]) for r in window]
    won = [r for r in on if r["t_s"] <= 600]
    xn = [r["t_s"] / 60 for r in won]
    yn = [abs(r["latency_a_ms"] - r["latency_b_ms"]) for r in won]
    ax.plot(xo, yo, color=t["s2"], linewidth=2, solid_capstyle="round")
    ax.plot(xn, yn, color=t["s1"], linewidth=2, solid_capstyle="round")
    peak = max(range(len(yo)), key=lambda i: yo[i])
    ax.annotate(f"{yo[peak]:.0f} ms apart — a buffer runs dry,\nyou hear a glitch, and it starts again",
                (xo[peak], yo[peak]), xytext=(0.25, yo[peak] * 0.98), textcoords="data",
                ha="left", va="top", fontsize=9.5, color=t["text2"],
                arrowprops=dict(arrowstyle="-", color=t["text2"], linewidth=0.8,
                                shrinkA=4, shrinkB=6, connectionstyle="arc3,rad=0"))
    label_end(ax, xo[-1], yo[-1], "Correction off", t["s2"], t)
    label_end(ax, xn[-1], yn[-1], "MultiCast", t["s1"], t, dy=-2)
    ax.set_xlim(0, 10)
    ax.set_ylim(0, max(yo) * 1.18)
    ax.set_xlabel("Minutes of playback", color=t["text2"], fontsize=10)
    ax.set_ylabel("Gap between devices (ms)", color=t["text2"], fontsize=10)
    title(fig, t, "Two Bluetooth clocks, kept in step",
          "Simulated: one device +100 ppm at 48 kHz, the other −150 ppm at 44.1 kHz")
    fig.savefig(out / f"chart-sync-gap-{mode}.png", facecolor=t["surface"])
    plt.close(fig)


def chart_drift_lock(on, out, mode):
    t = THEMES[mode]
    fig, ax = plt.subplots(figsize=(8.8, 4.2), dpi=200)
    fig.subplots_adjust(left=0.08, right=0.78, top=0.78, bottom=0.14)
    style(ax, fig, t)
    rows = [r for r in on if 1 <= r["t_s"] <= 150]
    x = [r["t_s"] for r in rows]
    a = [r["correction_a_ppm"] for r in rows]
    b = [r["correction_b_ppm"] for r in rows]
    true_a, true_b = -70.0, 180.0
    for v in (true_a, true_b):
        ax.axhline(v, color=t["text2"], linewidth=1, linestyle=(0, (3, 3)), alpha=0.7)
    ax.plot(x, a, color=t["s1"], linewidth=2)
    ax.plot(x, b, color=t["s2"], linewidth=2)
    label_end(ax, x[-1], a[-1], f"Speaker A → {a[-1]:+.0f} ppm", t["s1"], t)
    label_end(ax, x[-1], b[-1], f"Speaker B → {b[-1]:+.0f} ppm", t["s2"], t)
    ax.text(148, true_b + 45, "dashed: each device's true clock offset", fontsize=9,
            color=t["text2"], ha="right")
    ax.set_xlim(0, 150)
    ax.set_ylim(-300, 1100)
    ax.set_xlabel("Seconds after pressing Play", color=t["text2"], fontsize=10)
    ax.set_ylabel("Speed correction (ppm)", color=t["text2"], fontsize=10)
    title(fig, t, "Each device's clock is measured, then matched",
          "The controller settles on each device's true drift within about a minute — inaudibly")
    fig.savefig(out / f"chart-drift-lock-{mode}.png", facecolor=t["surface"])
    plt.close(fig)


def main():
    on, off, outdir = load(sys.argv[1]), load(sys.argv[2]), Path(sys.argv[3])
    outdir.mkdir(parents=True, exist_ok=True)
    for mode in THEMES:
        chart_sync_gap(on, off, outdir, mode)
        chart_drift_lock(on, outdir, mode)


if __name__ == "__main__":
    main()
