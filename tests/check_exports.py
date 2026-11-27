"""Independently parse generated CSV/legacy VTK and verify temporal/field agreement.

Uses only Python's standard library. Called by CTest when Python is available.
"""
import csv
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile


def check(condition, message):
    if not condition:
        raise AssertionError(message)


def read_vtk(path):
    lines = path.read_text().splitlines()
    check(lines[0] == "# vtk DataFile Version 3.0", "VTK version")
    check(lines[2:4] == ["ASCII", "DATASET POLYDATA"], "VTK dataset declaration")
    tokens = iter(" ".join(lines[4:]).split())

    def expect(word):
        check(next(tokens) == word, f"Expected VTK token {word}")

    expect("FIELD"); expect("FieldData"); expect("1")
    expect("TIME"); expect("1"); expect("1"); expect("double")
    time = float(next(tokens))
    expect("POINTS"); count = int(next(tokens)); expect("double")
    positions = [[float(next(tokens)) for _ in range(3)] for _ in range(count)]
    expect("VERTICES"); expect(str(count)); expect(str(count * 2))
    for i in range(count):
        expect("1"); expect(str(i))
    expect("POINT_DATA"); expect(str(count))
    arrays = {}
    while (kind := next(tokens, None)) is not None:
        name = next(tokens)
        expect("double")
        if kind == "VECTORS":
            arrays[name] = [[float(next(tokens)) for _ in range(3)] for _ in range(count)]
        elif kind == "SCALARS":
            expect("1"); expect("LOOKUP_TABLE"); expect("default")
            arrays[name] = [float(next(tokens)) for _ in range(count)]
        else:
            raise AssertionError(f"Unexpected VTK array: {kind}")
    return time, positions, arrays


with tempfile.TemporaryDirectory(prefix="impact-export-") as temporary:
    directory = Path(temporary) / "run"
    subprocess.run([sys.argv[1], "--particles", "100", "--until", "2.1",
                    "--snapshot-every", "2", "--out", str(directory)],
                   check=True, capture_output=True, text=True)
    series = json.loads((directory / "frames.vtk.series").read_text())
    check(series["file-series-version"] == "1.0", "Series version")
    previous = -1.0
    for frame in series["files"]:
        vtk = directory / frame["name"]
        time, positions, arrays = read_vtk(vtk)
        check(time == frame["time"] and time > previous, "Monotonic physical timestamps")
        previous = time
        with vtk.with_suffix(".csv").open() as stream:
            rows = list(csv.DictReader(stream))
        check(len(rows) == len(positions), "CSV/VTK particle counts")
        mappings = {"particle_id": "id", "body_id": "body", "material_id": "material",
                    "mass_kg": "mass_kg", "density_kg_m3": "density_kg_m3",
                    "pressure_Pa": "pressure_Pa", "internal_energy_J_kg": "u_J_kg",
                    "potential_J_kg": "potential_J_kg", "sound_speed_m_s": "sound_speed_m_s",
                    "smoothing_length_m": "h_m"}
        for i, row in enumerate(rows):
            check(float(row["time_s"]) == time, "CSV physical timestamp")
            check(positions[i] == [float(row[f"{axis}_m"]) for axis in "xyz"], "Positions")
            check(arrays["velocity_m_s"][i] == [float(row[f"v{axis}_m_s"]) for axis in "xyz"], "Velocities")
            check(arrays["acceleration_m_s2"][i] == [float(row[f"a{axis}_m_s2"]) for axis in "xyz"], "Accelerations")
            for vtk_name, csv_name in mappings.items():
                value = float(row[csv_name])
                check(math.isfinite(value) and arrays[vtk_name][i] == value, f"Scalar {vtk_name}")
    check(previous == 2.1, "Exact final-time clipping")
    with (directory / "diagnostics.csv").open() as stream:
        diagnostics = list(csv.DictReader(stream))
    check(float(diagnostics[-1]["time_s"]) == previous, "Final diagnostic timestamp")
    check(all(row["mass_kg"] == diagnostics[0]["mass_kg"] for row in diagnostics), "Exported mass conservation")
    print(f"Verified {len(series['files'])} CSV/VTK frames, all scalar/vector fields, and diagnostics.")
