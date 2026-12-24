"""Write docs/figures/ny_outline.csv, New York State's outline, from the US Census Bureau's cartographic boundary file
of the states at 1:20,000,000 (cb_2018_us_state_20m, public domain):
https://www2.census.gov/geo/tiger/GENZ2018/shp/cb_2018_us_state_20m.zip

    uv run --no-project --with pyshp python docs/figures/make_outline.py <folder with the unzipped shapefile>

The CSV has one row per vertex: part (a polygon of the state: the mainland, Long Island, ...), lon and lat.
"""
import csv
import sys
from pathlib import Path

import shapefile

reader = shapefile.Reader(str(Path(sys.argv[1]) / "cb_2018_us_state_20m"))
fields = [f[0] for f in reader.fields[1:]]
out = Path(__file__).with_name("ny_outline.csv")
for record in reader.shapeRecords():
    if record.record[fields.index("STUSPS")] != "NY":
        continue
    points, starts = record.shape.points, list(record.shape.parts) + [len(record.shape.points)]
    with open(out, "w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(["part", "lon", "lat"])
        for part, (a, b) in enumerate(zip(starts[:-1], starts[1:])):
            for lon, lat in points[a:b]:
                writer.writerow([part, f"{lon:.4f}", f"{lat:.4f}"])
