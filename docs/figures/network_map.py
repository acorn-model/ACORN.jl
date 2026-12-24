"""Draw docs/assets/network_map.png: the buses and branches of the example run's network, by zone, with the neighbors.

    uv run --no-project --with matplotlib python docs/figures/network_map.py

Reads runs/test_run/config/grid (bus_config.csv, branch_config.csv, hvdc_config.csv and external_interconnects.csv)
and docs/figures/ny_outline.csv, the state's outline (make_outline.py). The zones' colors are Paul Tol's "muted"
palette with two grays added; each zone also has its own marker and its letter on the map, so that the zones can
be told apart without the colors.
"""
import csv
from collections import defaultdict
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib import patheffects
from matplotlib.lines import Line2D

ROOT = Path(__file__).resolve().parents[2]
GRID = ROOT / "runs" / "test_run" / "config" / "grid"

ZONES = "ABCDEFGHIJK"
COLORS = ["#332288", "#88CCEE", "#44AA99", "#117733", "#999933", "#DDCC77",
          "#CC6677", "#882255", "#AA4499", "#000000", "#666666"]
MARKERS = ["o", "s", "^", "D", "v", "P", "X", "<", ">", "h", "p"]
NEIGHBOR_COLOR = "#BBBBBB"
# Where each zone's letter goes (lon, lat)
LABELS = {"A": (-79.55, 42.55), "B": (-77.75, 43.55), "C": (-76.7, 42.75), "D": (-74.0, 44.95), "E": (-75.55, 43.75),
          "F": (-73.35, 43.0), "G": (-74.55, 41.5), "H": (-73.45, 41.38), "I": (-73.5, 41.08), "J": (-74.05, 40.75),
          "K": (-72.95, 40.6)}
# Where each neighbor's name goes (lon, lat), and the name
NEIGHBORS = [(-79.6, 43.75, "Ontario\n(IESO)"), (-75.75, 45.25, "Ontario\n(IESO)"),
             (-72.2, 42.05, "New England\n(ISO-NE)"), (-75.45, 40.3, "PJM East"), (-77.6, 41.25, "PJM Rest")]
# The buses of the two fixed-price ties to Québec, and where their labels go
QUEBEC = {48: (-73.2, 45.4, "Hydro-Québec\n(Châteauguay)"), 81: (-73.9, 39.95, "Hydro-Québec\n(CHPE)")}


def rows(path):
    with open(path, newline="") as f:
        return list(csv.DictReader(f))


buses = {int(r["busIdx"]): (float(r["xcoord"]), float(r["ycoord"]), r["zone"]) for r in rows(GRID / "bus_config.csv")}
outline = defaultdict(list)
for r in rows(Path(__file__).with_name("ny_outline.csv")):
    outline[r["part"]].append((float(r["lon"]), float(r["lat"])))

fig, ax = plt.subplots(figsize=(9, 6.6))
for part in outline.values():
    ax.fill(*zip(*part), facecolor="#F4F4F4", edgecolor="#AAAAAA", linewidth=0.8, zorder=0)

for r in rows(GRID / "branch_config.csv"):
    a, b = buses[int(r["from"])], buses[int(r["to"])]
    external = a[2] not in ZONES or b[2] not in ZONES
    between = a[2] != b[2]
    ax.plot([a[0], b[0]], [a[1], b[1]], color="#888888" if external else "#333333",
            linewidth=1.3 if between and not external else 0.7, linestyle=":" if external else "-", zorder=1)
for r in rows(GRID / "hvdc_config.csv"):
    a, b = buses[int(r["from_bus"])], buses[int(r["to_bus"])]
    ax.plot([a[0], b[0]], [a[1], b[1]], color="#D55E00", linewidth=1.6, linestyle="--", zorder=1)

for zone, color, marker in zip(ZONES, COLORS, MARKERS):
    pts = [(x, y) for x, y, z in buses.values() if z == zone]
    ax.scatter(*zip(*pts), s=70, marker=marker, color=color, edgecolor="#333333", linewidth=0.5, zorder=3)
    x, y = LABELS[zone]
    ax.text(x, y, zone, ha="center", va="center", fontsize=13, fontweight="bold", color="#222222", zorder=4,
            path_effects=[patheffects.withStroke(linewidth=3, foreground="white")])
ext = [(x, y) for x, y, z in buses.values() if z not in ZONES]
ax.scatter(*zip(*ext), s=60, marker="s", color=NEIGHBOR_COLOR, edgecolor="#555555", linewidth=0.8, zorder=3)
for x, y, name in NEIGHBORS:
    ax.text(x, y, name, ha="center", va="center", fontsize=10, color="#444444")
for bus, (x, y, name) in QUEBEC.items():
    bx, by, _ = buses[bus]
    ax.annotate(name, (bx, by), xytext=(x, y), ha="center", va="center", fontsize=10, color="#444444",
                arrowprops=dict(arrowstyle="<|-", color="#D55E00", linewidth=1.6, linestyle="--"), zorder=2)

handles = [Line2D([], [], marker=m, color=c, linestyle="", markersize=8, label=f"Zone {z}")
           for z, c, m in zip(ZONES, COLORS, MARKERS)]
handles += [Line2D([], [], marker="s", color=NEIGHBOR_COLOR, markeredgecolor="#555555", linestyle="", markersize=8,
                   label="Neighbor's bus"),
            Line2D([], [], color="#333333", linewidth=1.3, label="Line between zones"),
            Line2D([], [], color="#333333", linewidth=0.7, label="Line within a zone"),
            Line2D([], [], color="#888888", linewidth=0.9, linestyle=":", label="Line to or within a neighbor"),
            Line2D([], [], color="#D55E00", linewidth=1.6, linestyle="--", label="HVDC link or tie to Québec")]
ax.legend(handles=handles, loc="center left", bbox_to_anchor=(1.0, 0.5), frameon=False, fontsize=9)
ax.set_aspect(1.33)   # 1 / cos(41.5 degrees): equal distances east-west and north-south at New York's latitude
ax.set_xlim(-80.3, -71.5)
ax.set_ylim(39.7, 45.7)
ax.set_xlabel("Longitude (°E)")
ax.set_ylabel("Latitude (°N)")
for side in ("top", "right"):
    ax.spines[side].set_visible(False)
fig.savefig(ROOT / "docs" / "assets" / "network_map.png", dpi=150, bbox_inches="tight")
