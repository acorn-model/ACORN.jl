"""How New York's reactors have run: the table in docs/nuclear.md.

    python docs/figures/nuclear_history.py [folder]

Downloads the Nuclear Regulatory Commission's daily Power Reactor Status Reports for 2016 to 2025 (one file per year,
about 1 MB each, kept in `folder` if given) and prints, for each of New York's four operating reactors, its average
power, the share of days at zero power, and the share of its running days at 95% of full power or more.
"""
import collections
import datetime
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

URL = "https://www.nrc.gov/reading-rm/doc-collections/event-status/reactor-status/{y}/{y}PowerStatus.txt"
YEARS = range(2016, 2026)
REACTORS = ("FitzPatrick", "Ginna", "Nine Mile Point 1", "Nine Mile Point 2")
REFUELING_MONTHS = (3, 4, 5, 9, 10)


def read_power(folder):
    """{reactor: {date: percent of full power}}"""
    power = collections.defaultdict(dict)
    for year in YEARS:
        path = folder / f"{year}.txt"
        if not path.exists():
            urllib.request.urlretrieve(URL.format(y=year), path)
            time.sleep(2)
        for line in path.read_text(encoding="latin-1").splitlines()[1:]:
            if not line.strip():
                continue
            date, unit, percent = (x.strip() for x in line.split("|")[:3])
            if unit in REACTORS:
                month, day, y = map(int, date.split()[0].split("/"))
                power[unit][datetime.date(y, month, day)] = float(percent)
    return power


def row(name, values):
    running = [v for v in values if v > 0]
    return (f"| {name} | {sum(values) / len(values):.1f}% | {100 * (1 - len(running) / len(values)):.1f}% | "
            f"{100 * sum(v >= 95 for v in running) / len(running):.1f}% |")


def main(folder):
    power = read_power(folder)
    days = sum(1 for y in YEARS for _ in range(366 if y % 4 == 0 else 365))
    for name in REACTORS:
        assert len(power[name]) == days, f"{name}: {len(power[name])} days of {days}"
        print(row(name, list(power[name].values())))
    print(row("All four", [v for p in power.values() for v in p.values()]))
    off = [d for p in power.values() for d, v in p.items() if v == 0]
    share = sum(d.month in REFUELING_MONTHS for d in off) / len(off)
    print(f"days at zero power in March to May, September or October: {100 * share:.0f}%")


if __name__ == "__main__":
    if len(sys.argv) > 1:
        main(Path(sys.argv[1]))
    else:
        with tempfile.TemporaryDirectory() as tmp:
            main(Path(tmp))
