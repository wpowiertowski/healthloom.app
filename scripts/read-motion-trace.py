#!/usr/bin/env python3
"""Turns a kite session's motion recording into tables.

    scripts/read-motion-trace.py folder-with-the-parts [folder-for-the-tables]

Reads every .hlmotion file in the folder: the parts of one session. Writes
motion.csv, pressure.csv, location.csv and altitude.csv, timed in seconds
since the workout started. The layout is in WorkoutCore's MotionTrace.swift.
"""
import bisect
import csv
import pathlib
import statistics
import struct
import sys

KINDS = {1: "motion", 2: "pressure", 3: "location", 4: "altitude", 5: "clocks", 6: "note"}


def chunks(data):
    at = 14
    while at + 5 <= len(data):
        kind, size = struct.unpack_from("<BI", data, at)
        body = data[at + 5 : at + 5 + size]
        at += 5 + size
        if len(body) == size:  # else cut short
            yield KINDS.get(kind), body


def on_wall_clock(rows, received, clocks):
    """Puts sensor times on the wall clock, by the clock they turn out to carry:
    the one that was closest to them when they arrived."""
    if not rows:
        return rows, "none"
    wall = [row[0] for row in clocks]

    def between(xs, ys, x):
        if len(xs) < 2:
            return ys[0] + x - xs[0]
        i = min(max(bisect.bisect(xs, x), 1), len(xs) - 1)
        return ys[i - 1] + (x - xs[i - 1]) * (ys[i] - ys[i - 1]) / ((xs[i] - xs[i - 1]) or 1)

    candidates = {"wall": (lambda t: t), "2001": (lambda t: t + 978307200)}
    if clocks:
        for name, column in (("awake", 1), ("since start-up", 2)):
            times = [row[column] for row in clocks]
            candidates[name] = lambda t, times=times: between(times, wall, t)
    lateness = {
        name: statistics.median(abs(arrived - convert(time)) for arrived, time in received)
        for name, convert in candidates.items()
    }
    best = min(lateness, key=lateness.get)
    return [(candidates[best](row[0]), *row[1:]) for row in rows], f"{best} clock, {lateness[best]:.2f} s to arrive"


def read(files):
    start, tables, received = None, {name: [] for name in KINDS.values()}, {name: [] for name in KINDS.values()}
    for file in files:
        data = file.read_bytes()
        magic, version, began = struct.unpack_from("<4sHd", data)
        if magic != b"HLMT" or version != 1:
            sys.exit(f"{file.name}: not a motion recording this script can read")
        if start not in (None, began):
            sys.exit(f"{file.name}: from another session")
        start = began
        for name, body in chunks(data):
            if name == "motion":
                arrived, first = struct.unpack_from("<dd", body)
                rows = [(first + row[0], *row[1:]) for row in struct.iter_unpack("<11f", body[16:])]
                tables[name] += rows
                received[name].append((arrived, rows[-1][0]))
            elif name in ("pressure", "altitude"):
                arrived, time, *values = struct.unpack("<dd2f" if name == "pressure" else "<dd3f", body)
                tables[name].append((time, *values))
                received[name].append((arrived, time))
            elif name == "location":
                tables[name].append(struct.unpack("<ddd8f", body))
            elif name == "clocks":
                tables[name].append(struct.unpack("<ddd", body))
            elif name == "note":
                tables[name].append((struct.unpack_from("<d", body)[0], body[8:].decode(errors="replace")))
    clocks = tables.pop("clocks")
    for time, text in tables.pop("note"):
        print(f"{time - start:7.1f} s  {text}")
    notes = {"location": "wall clock"}
    for name in ("motion", "pressure", "altitude"):
        tables[name], notes[name] = on_wall_clock(tables[name], received[name], clocks)
    return {name: [(row[0] - start, *row[1:]) for row in rows] for name, rows in tables.items()}, notes


def main():
    source = pathlib.Path(sys.argv[1])
    files = sorted(source.glob("*.hlmotion")) if source.is_dir() else [source]
    if not files:
        sys.exit("no .hlmotion files there")
    folder = pathlib.Path(sys.argv[2]) if len(sys.argv) > 2 else files[0].parent / "tables"
    folder.mkdir(parents=True, exist_ok=True)
    tables, notes = read(files)
    columns = {
        "motion": "qx qy qz qw ax_g ay_g az_g rx_rad_s ry_rad_s rz_rad_s",
        "pressure": "kpa relative_altitude_m",
        "location": "latitude longitude altitude_m ellipsoidal_altitude_m h_accuracy_m v_accuracy_m "
        "speed_accuracy_m_s course_accuracy speed_m_s course",
        "altitude": "altitude_m accuracy_m precision_m",
    }
    print(f"{len(files)} part(s)")
    for name, rows in tables.items():
        with open(folder / f"{name}.csv", "w", newline="") as file:
            writer = csv.writer(file)
            writer.writerow(["seconds", *columns[name].split()])
            writer.writerows(rows)
        if not rows:
            print(f"{name}: none")
            continue
        gap = max((b[0] - a[0] for a, b in zip(rows, rows[1:])), default=0)
        print(f"{name}: {len(rows)} rows, {rows[0][0]:.1f} to {rows[-1][0]:.1f} s, longest gap {gap:.2f} s ({notes[name]})")


if __name__ == "__main__":
    main()
